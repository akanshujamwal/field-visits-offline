import 'dart:async';
import 'dart:math';

import '../core/app_log.dart';
import '../data/visit_repository.dart';
import '../models/visit.dart';
import 'visit_api.dart';

typedef Clock = DateTime Function();

/// Outcome of one pass over the outbox.
class SyncResult {
  const SyncResult({required this.synced, required this.failed});
  final int synced;
  final int failed;

  static const empty = SyncResult(synced: 0, failed: 0);

  @override
  String toString() => 'SyncResult(synced: $synced, failed: $failed)';
}

/// Exponential backoff: 2s, 4s, 8s ... capped at [max], plus up to [jitter]
/// extra so many phones coming back online do not retry in lockstep.
class Backoff {
  const Backoff({
    this.base = const Duration(seconds: 2),
    this.max = const Duration(minutes: 5),
    this.jitter = 0.2,
  });

  final Duration base;
  final Duration max;
  final double jitter;

  /// Delay before the next try, after [attempts] failed tries (1 or more).
  /// [random01] is a number in [0, 1).
  Duration delayFor(int attempts, double random01) {
    final exp = min(attempts - 1, 30); // keep the shift from overflowing
    final raw = base.inMilliseconds * (1 << exp);
    final capped = min(raw, max.inMilliseconds);
    return Duration(milliseconds: (capped * (1 + jitter * random01)).round());
  }
}

/// Uploads visits from the local outbox to the server.
///
/// Plain Dart with every dependency passed in, so it is tested without
/// Flutter, a network, or real time. Rules it keeps:
///
/// * Data is never deleted; a failed visit stays and is retried forever.
/// * Only one pass runs at a time. A request during a pass queues one more
///   pass, so a visit saved mid-sync is not left waiting for the timer.
/// * Each visit is marked `syncing` before its upload and resolved after, so
///   a crash mid-upload is detectable and recovered by [recover].
class SyncEngine {
  SyncEngine({
    required VisitRepository repository,
    required VisitApi api,
    Clock? clock,
    Random? random,
    this.backoff = const Backoff(),
    this.uploadTimeout = const Duration(seconds: 20),
  })  : _repo = repository,
        _visitApi = api,
        _now = clock ?? DateTime.now,
        _random = random ?? Random();

  final VisitRepository _repo;
  final VisitApi _visitApi;
  final Clock _now;
  final Random _random;
  final Backoff backoff;
  final Duration uploadTimeout;

  Future<SyncResult>? _inFlight;
  bool _rerunRequested = false;
  bool _forceNext = false;

  bool get isSyncing => _inFlight != null;

  /// Longest error text kept on a visit. Server messages can be long or
  /// contain markup; the agent only needs a short reason.
  static const maxErrorLength = 120;

  /// Puts visits cut off mid-upload back in the queue. Safe at any time when
  /// no pass is running, because only this engine sets `syncing`.
  Future<int> recover() => _repo.resetStuckSyncing();

  /// Uploads everything that is due. Safe to call as often as you like, and
  /// never throws: every failure is recorded on the visit or logged.
  ///
  /// [force] also retries visits still inside their backoff window. Use it
  /// when there is fresh reason to expect success (signal came back, the
  /// agent pulled to refresh), not on timers.
  Future<SyncResult> syncOnce({bool force = false}) {
    _forceNext = _forceNext || force;
    final running = _inFlight;
    if (running != null) {
      _rerunRequested = true;
      return running;
    }
    final run = _drain();
    _inFlight = run;
    return run;
  }

  Future<SyncResult> _drain() async {
    var synced = 0;
    var failed = 0;
    try {
      // A row still `syncing` here was stranded by an earlier pass whose
      // storage write failed. No pass is running, so it is safe to requeue.
      await _tryStep('recover stranded visits', recover);
      do {
        _rerunRequested = false;
        final force = _forceNext;
        _forceNext = false;
        final r = await _pass(force: force);
        synced += r.synced;
        failed += r.failed;
      } while (_rerunRequested);
    } finally {
      _inFlight = null;
    }
    return SyncResult(synced: synced, failed: failed);
  }

  Future<SyncResult> _pass({required bool force}) async {
    final List<Visit> due;
    try {
      due = await _repo.dueForSync(_now(), ignoreBackoff: force);
    } catch (e, st) {
      AppLog.error('Sync could not read the outbox', e, st);
      return SyncResult.empty;
    }
    var synced = 0;
    var failed = 0;
    for (final visit in due) {
      final inProgress = visit.copyWith(syncStatus: SyncStatus.syncing);
      // If storage can't even mark the visit, skip it: it stays queued.
      final marked = await _tryStep(
          'mark ${visit.id} syncing', () => _repo.update(inProgress));
      if (!marked) continue;

      Object? uploadError;
      try {
        await _visitApi.upload(inProgress).timeout(uploadTimeout);
      } catch (e) {
        uploadError = e;
      }

      if (uploadError == null) {
        // The server has it. If this write fails the row stays `syncing`;
        // the next pass requeues and re-sends it, and the server's
        // idempotency on the id prevents a duplicate.
        await _tryStep(
          'mark ${visit.id} synced',
          () => _repo.update(inProgress.copyWith(
            syncStatus: SyncStatus.synced,
            syncedAt: _now(),
            clearError: true,
            clearNextAttempt: true,
          )),
        );
        synced++;
      } else {
        final attempts = inProgress.attempts + 1;
        final retryable =
            uploadError is! SyncException || uploadError.retryable;
        // A permanent rejection is not retried quickly, but never dropped:
        // it waits the longest backoff and stays visible to the agent.
        final wait = retryable
            ? backoff.delayFor(attempts, _random.nextDouble())
            : backoff.max;
        AppLog.warn('Upload failed for ${visit.id} (attempt $attempts)',
            uploadError);
        await _tryStep(
          'mark ${visit.id} failed',
          () => _repo.update(inProgress.copyWith(
            syncStatus: SyncStatus.failed,
            attempts: attempts,
            lastError: describeError(uploadError!),
            nextAttemptAt: _now().add(wait),
          )),
        );
        failed++;
      }
    }
    return SyncResult(synced: synced, failed: failed);
  }

  /// Runs a storage step. On error it logs and returns false instead of
  /// throwing, so one bad write can't stop the rest of the outbox.
  Future<bool> _tryStep(String what, Future<Object?> Function() step) async {
    try {
      await step();
      return true;
    } catch (e, st) {
      AppLog.error('Sync storage step failed: $what', e, st);
      return false;
    }
  }

  /// A short, safe reason for the agent. Unknown errors are not shown raw:
  /// they can hold stack traces, URLs or tokens. Details go to the log.
  static String describeError(Object e) {
    final text = switch (e) {
      SyncException(:final message) => message,
      TimeoutException() => 'Timed out',
      _ => 'Unexpected error',
    };
    return text.length <= maxErrorLength
        ? text
        : '${text.substring(0, maxErrorLength - 1)}…';
  }
}
