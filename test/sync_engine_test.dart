import 'dart:async';

import 'package:field_visits/data/visit_repository.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late InMemoryVisitRepository repo;
  late ScriptedApi api;
  late DateTime now;
  late SyncEngine engine;

  Visit newVisit(String id, {int minutesAgo = 0}) => Visit(
        id: id,
        shopName: 'Shop $id',
        outcome: Outcome.orderPlaced,
        note: '',
        createdAt: now.subtract(Duration(minutes: minutesAgo)),
      );

  setUp(() {
    repo = InMemoryVisitRepository();
    api = ScriptedApi();
    now = DateTime(2026, 12, 18, 10);
    engine = SyncEngine(
      repository: repo,
      api: api,
      clock: () => now,
      random: FixedRandom(0), // no jitter unless a test asks for it
    );
  });

  test('a successful upload marks the visit synced', () async {
    await repo.insert(newVisit('a'));
    api.willSucceed();

    final result = await engine.syncOnce();

    expect(result.synced, 1);
    final v = repo.byId('a');
    expect(v.syncStatus, SyncStatus.synced);
    expect(v.syncedAt, now);
    expect(api.stored.keys, ['a']);
  });

  test('a failed upload keeps the visit, counts the attempt, sets a backoff',
      () async {
    await repo.insert(newVisit('a'));
    api.willFail();

    final result = await engine.syncOnce();

    expect(result.failed, 1);
    final v = repo.byId('a');
    expect(v.syncStatus, SyncStatus.failed);
    expect(v.attempts, 1);
    expect(v.lastError, 'boom');
    expect(v.nextAttemptAt, now.add(const Duration(seconds: 2)));
    expect(repo.all, hasLength(1), reason: 'data is never dropped');
  });

  test('a failed visit waits for its backoff, then is retried and synced',
      () async {
    await repo.insert(newVisit('a'));
    api.willFail();
    await engine.syncOnce();

    // Before the backoff ends: no new upload.
    now = now.add(const Duration(seconds: 1));
    await engine.syncOnce();
    expect(api.calls, hasLength(1));

    // After the backoff ends: retried and synced.
    now = now.add(const Duration(seconds: 1));
    api.willSucceed();
    await engine.syncOnce();
    expect(api.calls, hasLength(2));
    expect(repo.byId('a').syncStatus, SyncStatus.synced);
  });

  test('force (signal back / pull to refresh) skips the backoff wait',
      () async {
    await repo.insert(newVisit('a'));
    api.willFail();
    await engine.syncOnce();
    expect(repo.byId('a').nextAttemptAt!.isAfter(now), isTrue);

    api.willSucceed();
    await engine.syncOnce(force: true);

    expect(repo.byId('a').syncStatus, SyncStatus.synced);
  });

  test('the backoff doubles each time', () async {
    await repo.insert(newVisit('a'));
    final waits = <Duration>[];
    for (var i = 0; i < 4; i++) {
      api.willFail();
      await engine.syncOnce();
      final v = repo.byId('a');
      waits.add(v.nextAttemptAt!.difference(now));
      now = v.nextAttemptAt!;
    }
    expect(waits.map((d) => d.inSeconds), [2, 4, 8, 16]);
    expect(repo.byId('a').attempts, 4);
  });

  test('the backoff is capped at 5 minutes, plus at most 20% jitter', () {
    const b = Backoff();
    expect(b.delayFor(50, 0), const Duration(minutes: 5));
    expect(b.delayFor(50, 0.999).inSeconds, lessThanOrEqualTo(360));
    expect(b.delayFor(1, 0.5), const Duration(milliseconds: 2200));
  });

  test('retrying after a lost response does not create a duplicate', () async {
    // The server stored the visit, but the reply never reached the phone.
    await repo.insert(newVisit('a'));
    final v = repo.byId('a');
    api.stored['a'] = v.toApiJson();
    await repo.update(v.copyWith(
        syncStatus: SyncStatus.failed, attempts: 1, nextAttemptAt: now));

    api.willSucceed();
    await engine.syncOnce();

    expect(api.stored, hasLength(1));
    expect(repo.byId('a').syncStatus, SyncStatus.synced);
  });

  test('one failure does not block the other visits', () async {
    await repo.insert(newVisit('old', minutesAgo: 10));
    await repo.insert(newVisit('new'));
    api
      ..willFail()
      ..willSucceed();

    await engine.syncOnce();

    expect(api.calls, ['old', 'new'], reason: 'oldest uploaded first');
    expect(repo.byId('old').syncStatus, SyncStatus.failed);
    expect(repo.byId('new').syncStatus, SyncStatus.synced);
  });

  test('overlapping sync calls upload each visit only once', () async {
    await repo.insert(newVisit('a'));
    api.gate = Completer<void>();

    final first = engine.syncOnce();
    final second = engine.syncOnce(); // e.g. timer fires while saving
    await Future<void>.delayed(Duration.zero);
    expect(repo.byId('a').syncStatus, SyncStatus.syncing);

    api.gate!.complete();
    await Future.wait([first, second]);

    expect(api.calls, ['a']);
    expect(repo.byId('a').syncStatus, SyncStatus.synced);
  });

  test('a visit saved during a sync is picked up by the same run', () async {
    await repo.insert(newVisit('a'));
    api.gate = Completer<void>();

    final run = engine.syncOnce();
    await Future<void>.delayed(Duration.zero);
    await repo.insert(newVisit('b')); // saved while 'a' is uploading
    unawaited(engine.syncOnce()); // the save asks for a sync

    api.gate!.complete();
    final result = await run;

    expect(result.synced, 2);
    expect(repo.byId('b').syncStatus, SyncStatus.synced);
  });

  test('a hung upload times out and is retried later', () async {
    engine = SyncEngine(
      repository: repo,
      api: api,
      clock: () => now,
      random: FixedRandom(0),
      uploadTimeout: const Duration(milliseconds: 10),
    );
    await repo.insert(newVisit('a'));
    api.gate = Completer<void>(); // never completes

    await engine.syncOnce();

    final v = repo.byId('a');
    expect(v.syncStatus, SyncStatus.failed);
    expect(v.lastError, 'Timed out');
  });

  test('after a crash mid-upload, recover() puts the visit back in the queue',
      () async {
    await repo.insert(newVisit('a').copyWith(syncStatus: SyncStatus.syncing));

    final reset = await engine.recover();
    expect(reset, 1);
    expect(repo.byId('a').syncStatus, SyncStatus.pending);

    api.willSucceed();
    await engine.syncOnce();
    expect(repo.byId('a').syncStatus, SyncStatus.synced);
  });
}
