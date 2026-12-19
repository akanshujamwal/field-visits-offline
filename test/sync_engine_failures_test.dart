import 'package:field_visits/data/visit_repository.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/sync/sync_engine.dart';
import 'package:field_visits/sync/visit_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// What happens when things go wrong: storage faults, odd server errors and
/// a phone clock that jumps. In every case no visit may be lost or duplicated,
/// and syncOnce must not throw.
void main() {
  late FlakyRepository repo;
  late ScriptedApi api;
  late DateTime now;
  late SyncEngine engine;

  setUp(() {
    repo = FlakyRepository();
    api = ScriptedApi();
    now = DateTime(2026, 12, 18, 10);
    engine = SyncEngine(
      repository: repo,
      api: api,
      clock: () => now,
      random: FixedRandom(0),
    );
  });

  group('storage faults', () {
    test('a failed outbox read does not throw and loses nothing', () async {
      await repo.insert(makeVisit('a', now));
      repo.failReads = true;

      final result = await engine.syncOnce();

      expect(result.synced + result.failed, 0);
      expect(repo.byId('a').syncStatus, SyncStatus.pending);

      repo.failReads = false;
      await engine.syncOnce();
      expect(repo.byId('a').syncStatus, SyncStatus.synced);
    });

    test('if "synced" cannot be written, the next sync fixes it with no '
        'duplicate on the server', () async {
      await repo.insert(makeVisit('a', now));
      repo.failNextUpdateTo = SyncStatus.synced;

      await engine.syncOnce();
      expect(api.stored, hasLength(1), reason: 'server got it');
      expect(repo.byId('a').syncStatus, SyncStatus.syncing,
          reason: 'stranded by the failed write');

      await engine.syncOnce(); // requeues the stranded visit, sends again

      expect(repo.byId('a').syncStatus, SyncStatus.synced);
      expect(api.calls, ['a', 'a']);
      expect(api.stored, hasLength(1), reason: 'idempotent: no duplicate');
    });

    test('if one visit cannot be marked, the others still sync', () async {
      await repo.insert(makeVisit('a', now.subtract(const Duration(minutes: 1))));
      await repo.insert(makeVisit('b', now));
      repo.failNextUpdateTo = SyncStatus.syncing; // hits 'a' (oldest first)

      final result = await engine.syncOnce();

      expect(result.synced, 1);
      expect(repo.byId('a').syncStatus, SyncStatus.pending, reason: 'kept');
      expect(repo.byId('b').syncStatus, SyncStatus.synced);
    });

    test('if "failed" cannot be written, the visit is retried later',
        () async {
      await repo.insert(makeVisit('a', now));
      api.willFail();
      repo.failNextUpdateTo = SyncStatus.failed;

      await engine.syncOnce();
      await engine.syncOnce();

      expect(repo.byId('a').syncStatus, SyncStatus.synced);
    });
  });

  group('server errors', () {
    test('a permanent rejection waits the longest backoff but is kept',
        () async {
      await repo.insert(makeVisit('a', now));
      api.willThrow(const SyncException('Rejected', retryable: false));

      await engine.syncOnce();

      final v = repo.byId('a');
      expect(v.syncStatus, SyncStatus.failed);
      expect(v.nextAttemptAt, now.add(const Duration(minutes: 5)));
      expect(v.lastError, 'Rejected');
    });

    test('unknown errors are not shown raw to the agent', () async {
      await repo.insert(makeVisit('a', now));
      api.willThrow(StateError('token=abc123 at https://internal/api'));

      await engine.syncOnce();

      expect(repo.byId('a').lastError, 'Unexpected error');
    });

    test('long server messages are cut short', () {
      final msg = SyncEngine.describeError(SyncException('x' * 500));
      expect(msg.length, SyncEngine.maxErrorLength);
      expect(msg.endsWith('…'), isTrue);
    });
  });

  group('phone clock', () {
    test('a clock that jumped backwards cannot stall a retry', () async {
      await repo.insert(makeVisit('a', now));
      api.willFail();
      await engine.syncOnce(); // retry set for now + 2s

      // The clock is corrected back by a day: the retry time now looks
      // a day away, but must not stall the visit.
      now = now.subtract(const Duration(days: 1));
      api.willSucceed();
      await engine.syncOnce();

      expect(repo.byId('a').syncStatus, SyncStatus.synced);
    });
  });

  test('the in-memory store refuses a duplicate id instead of overwriting',
      () async {
    await repo.insert(makeVisit('a', now));
    expect(() => repo.insert(makeVisit('a', now)), throwsStateError);
    expect(repo.all, hasLength(1));
  });

  test('staleRetryHorizon is longer than any real backoff', () {
    const b = Backoff();
    expect(b.delayFor(99, 0.9999),
        lessThan(VisitRepository.staleRetryHorizon));
  });
}
