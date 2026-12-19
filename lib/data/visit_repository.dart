import 'dart:async';

import '../core/app_log.dart';
import '../models/visit.dart';

/// Local, durable store of visits. This is the source of truth for the app:
/// the UI reads only from here, and the sync engine is the only thing that
/// talks to the network.
///
/// Reads never fail because of one damaged row: such rows are skipped and
/// logged by id, and stay in storage untouched for later repair.
abstract class VisitRepository {
  /// A retry time further ahead than this can only come from the phone's
  /// clock moving backwards (the longest real backoff is about 6 minutes).
  /// Such visits are treated as due, so a clock change cannot stall them.
  static const staleRetryHorizon = Duration(minutes: 10);

  /// Fires after any write, so the UI can reload.
  Stream<void> get changes;

  Future<void> insert(Visit visit);

  Future<void> update(Visit visit);

  /// Visits created in [start, end), newest first.
  Future<List<Visit>> visitsCreatedBetween(DateTime start, DateTime end);

  /// Not-yet-synced visits created before [before], newest first. Shown on
  /// the list so an unsynced visit from yesterday never disappears from view.
  Future<List<Visit>> unsyncedCreatedBefore(DateTime before);

  /// Visits that should be uploaded now: pending, or failed and past their
  /// backoff. Oldest first, so the server sees them in the order they happened.
  /// With [ignoreBackoff], every pending or failed visit is due.
  Future<List<Visit>> dueForSync(DateTime now, {bool ignoreBackoff = false});

  /// Earliest time a failed visit becomes due again, or null if none wait.
  Future<DateTime?> nextRetryAt();

  /// How many visits are not on the server yet.
  Future<int> unsyncedCount();

  /// A visit left in `syncing` means an upload was cut off (app killed,
  /// crash, or a storage write that failed after the upload). Put those back
  /// to `pending` so they are retried. Returns how many.
  Future<int> resetStuckSyncing();

  Future<void> close();
}

/// Turns rows into visits, skipping and logging any that are damaged.
List<Visit> parseVisitRows(Iterable<Map<String, Object?>> rows) {
  final visits = <Visit>[];
  for (final row in rows) {
    try {
      visits.add(Visit.fromRow(row));
    } catch (e) {
      // Log the id only: never shop names or notes.
      AppLog.warn('Skipped a damaged visit row (id: ${row['id']})', e);
    }
  }
  return visits;
}

/// In-memory implementation, used by tests and handy for prototyping.
class InMemoryVisitRepository implements VisitRepository {
  final Map<String, Visit> _byId = {};
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  List<Visit> get all => _byId.values.toList();

  Visit byId(String id) => _byId[id]!;

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Future<void> insert(Visit visit) async {
    if (_byId.containsKey(visit.id)) {
      throw StateError('Visit ${visit.id} already exists');
    }
    _byId[visit.id] = visit;
    _notify();
  }

  @override
  Future<void> update(Visit visit) async {
    _byId[visit.id] = visit;
    _notify();
  }

  @override
  Future<List<Visit>> visitsCreatedBetween(DateTime start, DateTime end) async {
    return _byId.values
        .where((v) => !v.createdAt.isBefore(start) && v.createdAt.isBefore(end))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<List<Visit>> unsyncedCreatedBefore(DateTime before) async {
    return _byId.values
        .where((v) =>
            v.syncStatus != SyncStatus.synced && v.createdAt.isBefore(before))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<List<Visit>> dueForSync(DateTime now,
      {bool ignoreBackoff = false}) async {
    final horizon = now.add(VisitRepository.staleRetryHorizon);
    bool backoffOver(Visit v) {
      final at = v.nextAttemptAt;
      return at == null || !at.isAfter(now) || at.isAfter(horizon);
    }

    return _byId.values
        .where((v) =>
            v.syncStatus == SyncStatus.pending ||
            (v.syncStatus == SyncStatus.failed &&
                (ignoreBackoff || backoffOver(v))))
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  @override
  Future<DateTime?> nextRetryAt() async {
    final times = _byId.values
        .where((v) => v.syncStatus == SyncStatus.failed)
        .map((v) => v.nextAttemptAt)
        .whereType<DateTime>()
        .toList()
      ..sort();
    return times.isEmpty ? null : times.first;
  }

  @override
  Future<int> unsyncedCount() async =>
      _byId.values.where((v) => v.syncStatus != SyncStatus.synced).length;

  @override
  Future<int> resetStuckSyncing() async {
    var n = 0;
    for (final v in _byId.values.toList()) {
      if (v.syncStatus == SyncStatus.syncing) {
        _byId[v.id] = v.copyWith(syncStatus: SyncStatus.pending);
        n++;
      }
    }
    if (n > 0) _notify();
    return n;
  }

  @override
  Future<void> close() => _changes.close();
}
