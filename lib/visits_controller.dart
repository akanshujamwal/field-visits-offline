import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'core/app_exceptions.dart';
import 'core/app_log.dart';
import 'data/visit_repository.dart';
import 'models/visit.dart';
import 'models/visit_draft.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_scheduler.dart';
import 'sync/visit_api.dart';

/// The state the screens read, and the actions they call.
///
/// Error rules: reading the list never throws (it sets [loadError] and keeps
/// the last good data on screen). Saving throws only [AppException]s, whose
/// message is safe to show.
class VisitsController extends ChangeNotifier {
  VisitsController({
    required VisitRepository repository,
    required SyncScheduler scheduler,
    required this.fakeApi,
    Uuid uuid = const Uuid(), // v4 ids use a cryptographic random source
    Clock? clock,
  })  : _repo = repository,
        _syncScheduler = scheduler,
        _ids = uuid,
        _now = clock ?? DateTime.now {
    _sub = _repo.changes.listen((_) => reload());
    _scheduleMidnightReload();
  }

  final VisitRepository _repo;
  final SyncScheduler _syncScheduler;
  final Uuid _ids;
  final Clock _now;

  /// Exposed only for the developer panel that simulates bad networks.
  final FakeVisitApi fakeApi;

  late final StreamSubscription<void> _sub;
  Timer? _midnight;
  int _reloadSeq = 0;
  bool _disposed = false;

  List<Visit> todaysVisits = const [];

  /// Unsynced visits from earlier days, so they never drop out of sight.
  List<Visit> earlierUnsynced = const [];
  int unsyncedCount = 0;
  bool loaded = false;

  /// Set when the last reload failed; cleared by the next good one.
  String? loadError;

  ValueListenable<bool> get online => _syncScheduler.online;

  /// Reloads the list from storage. Never throws.
  Future<void> reload() async {
    // Writes fire many change events; only the newest reload may apply its
    // result, so an older slow read can't overwrite newer data.
    final seq = ++_reloadSeq;
    try {
      final now = _now();
      final start = DateTime(now.year, now.month, now.day);
      final end = start.add(const Duration(days: 1));
      final today = await _repo.visitsCreatedBetween(start, end);
      final earlier = await _repo.unsyncedCreatedBefore(start);
      final count = await _repo.unsyncedCount();
      if (_disposed || seq != _reloadSeq) return;
      todaysVisits = today;
      earlierUnsynced = earlier;
      unsyncedCount = count;
      loaded = true;
      loadError = null;
    } catch (e, st) {
      AppLog.error('Could not load visits', e, st);
      if (_disposed || seq != _reloadSeq) return;
      loadError = "Couldn't load your visits from this phone.";
    }
    notifyListeners();
  }

  /// Checks and saves a visit on the phone, then syncs in the background.
  /// Returns once the visit is safely stored; never waits on the network.
  ///
  /// Throws [ValidationException] for bad input, [StorageException] if the
  /// phone could not store it (the form keeps the text so nothing is lost).
  Future<void> logVisit({
    required String shopName,
    required Outcome? outcome,
    required String note,
  }) async {
    final draft = VisitDraft.create(
        shopName: shopName, outcome: outcome, note: note);
    final visit = Visit(
      id: _ids.v4(),
      shopName: draft.shopName,
      outcome: draft.outcome,
      note: draft.note,
      createdAt: _now(),
    );
    try {
      await _repo.insert(visit);
    } catch (e, st) {
      AppLog.error('Could not save visit ${visit.id}', e, st);
      throw StorageException(
        "Couldn't save on this phone. It may be low on storage. "
        'Your text is still here; free up space and try again.',
        e,
      );
    }
    AppLog.info('Saved visit ${visit.id}');
    unawaited(_syncScheduler.requestSync());
  }

  /// Pull-to-refresh: the agent is asking, so skip any backoff wait.
  Future<void> syncNow() async {
    await _syncScheduler.requestSync(force: true);
    await reload();
  }

  void setSimulateOffline(bool value) {
    fakeApi.offline = value;
    notifyListeners();
    if (!value) unawaited(syncNow());
  }

  void setFailureRate(double value) {
    fakeApi.failureRate = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  /// "Today" changes at midnight even if nothing is saved, so reload then.
  void _scheduleMidnightReload() {
    _midnight?.cancel();
    final now = _now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () {
      if (_disposed) return;
      reload();
      _scheduleMidnightReload();
    });
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub.cancel();
    _midnight?.cancel();
    super.dispose();
  }
}
