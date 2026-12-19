import 'dart:async';
import 'dart:math';

import '../models/visit.dart';

/// Thrown when an upload does not reach the server or the server rejects it.
///
/// [retryable] is false when trying again cannot help (for HTTP: 400, 401
/// after a refresh fails, 403, 422). Network drops, timeouts, 5xx and 429 are
/// retryable. Either way the visit is kept; only the retry pace differs.
class SyncException implements Exception {
  const SyncException(this.message, {this.retryable = true});
  final String message;
  final bool retryable;

  @override
  String toString() => message;
}

/// The one seam between the app and the backend. Swap [FakeVisitApi] for a
/// real HTTP implementation without touching the sync engine or the UI.
abstract class VisitApi {
  /// Uploads one visit. Must be idempotent on [Visit.id]: sending the same
  /// visit twice stores it once. Throws [SyncException] on failure.
  Future<void> upload(Visit visit);
}

/// A stand-in backend that lives in memory and misbehaves on purpose.
///
/// * [offline] makes every call fail at once, like losing signal.
/// * [failureRate] makes a share of calls fail at random, like a flaky network.
/// * Latency is random, so you can watch a visit sit in "Syncing".
/// * It keys stored visits by id, so a retried upload is not a duplicate.
class FakeVisitApi implements VisitApi {
  FakeVisitApi({
    this.failureRate = 0.3,
    this.minLatency = const Duration(milliseconds: 300),
    this.maxLatency = const Duration(milliseconds: 1200),
    Random? random,
  }) : _random = random ?? Random();

  double failureRate;
  bool offline = false;
  final Duration minLatency;
  final Duration maxLatency;
  final Random _random;

  final Map<String, Map<String, Object?>> _stored = {};

  /// What the "server" holds, keyed by visit id.
  Map<String, Map<String, Object?>> get stored => Map.unmodifiable(_stored);

  @override
  Future<void> upload(Visit visit) async {
    if (offline) {
      throw const SyncException('No connection');
    }
    final spread = maxLatency.inMilliseconds - minLatency.inMilliseconds;
    final latency = minLatency.inMilliseconds +
        (spread > 0 ? _random.nextInt(spread) : 0);
    await Future<void>.delayed(Duration(milliseconds: latency));

    if (_random.nextDouble() < failureRate) {
      throw const SyncException('Server error (simulated)');
    }
    // Upsert by id: the idempotency guarantee a real backend must also give.
    _stored[visit.id] = visit.toApiJson();
  }
}
