import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:field_visits/data/visit_repository.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/sync/visit_api.dart';

/// A server whose answers the test scripts one call at a time.
class ScriptedApi implements VisitApi {
  final List<Object?> _script = []; // null = succeed, else the error to throw
  final List<String> calls = [];
  final Map<String, Map<String, Object?>> stored = {};
  Completer<void>? gate; // when set, uploads wait for it

  void willSucceed([int times = 1]) =>
      _script.addAll(List.filled(times, null));
  void willFail([int times = 1]) =>
      _script.addAll(List.filled(times, const SyncException('boom')));
  void willThrow(Object error) => _script.add(error);

  @override
  Future<void> upload(Visit visit) async {
    calls.add(visit.id);
    if (gate != null) await gate!.future;
    final outcome = _script.isEmpty ? null : _script.removeAt(0);
    if (outcome != null) throw outcome;
    stored[visit.id] = visit.toApiJson(); // upsert by id, like a real server
  }
}

/// Random that always returns the same double, so jitter is predictable.
class FixedRandom implements Random {
  FixedRandom(this.value);
  final double value;
  @override
  double nextDouble() => value;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}

/// An in-memory store whose reads and writes can be made to fail, to prove
/// the app survives a full disk, a locked database and similar faults.
class FlakyRepository extends InMemoryVisitRepository {
  bool failReads = false;
  bool failInserts = false;

  /// Fail the next [update] whose new status matches.
  SyncStatus? failNextUpdateTo;

  @override
  Future<void> insert(Visit visit) {
    if (failInserts) throw Exception('disk full');
    return super.insert(visit);
  }

  @override
  Future<void> update(Visit visit) {
    if (failNextUpdateTo == visit.syncStatus) {
      failNextUpdateTo = null;
      throw Exception('database is locked');
    }
    return super.update(visit);
  }

  @override
  Future<List<Visit>> dueForSync(DateTime now, {bool ignoreBackoff = false}) {
    if (failReads) throw Exception('database is locked');
    return super.dueForSync(now, ignoreBackoff: ignoreBackoff);
  }

  @override
  Future<List<Visit>> visitsCreatedBetween(DateTime start, DateTime end) {
    if (failReads) throw Exception('database is locked');
    return super.visitsCreatedBetween(start, end);
  }
}

class FakeConnectivity implements Connectivity {
  FakeConnectivity({this.failCheck = false});
  final bool failCheck;
  final changes = StreamController<List<ConnectivityResult>>.broadcast();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async {
    if (failCheck) throw Exception('plugin missing');
    return [ConnectivityResult.mobile];
  }

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes.stream;
}

Visit makeVisit(String id, DateTime createdAt,
        {SyncStatus status = SyncStatus.pending}) =>
    Visit(
      id: id,
      shopName: 'Shop $id',
      outcome: Outcome.orderPlaced,
      note: '',
      createdAt: createdAt,
      syncStatus: status,
    );
