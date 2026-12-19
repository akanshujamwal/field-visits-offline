import 'package:field_visits/core/app_exceptions.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/sync/sync_engine.dart';
import 'package:field_visits/sync/sync_scheduler.dart';
import 'package:field_visits/sync/visit_api.dart';
import 'package:field_visits/visits_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late FlakyRepository repo;
  late VisitsController controller;
  late SyncScheduler scheduler;
  final now = DateTime(2026, 12, 18, 10);

  setUp(() {
    repo = FlakyRepository();
    final api = FakeVisitApi(
        failureRate: 0, minLatency: Duration.zero, maxLatency: Duration.zero);
    scheduler = SyncScheduler(
      engine: SyncEngine(repository: repo, api: api, clock: () => now),
      repository: repo,
      connectivity: FakeConnectivity(),
    );
    controller = VisitsController(
      repository: repo,
      scheduler: scheduler,
      fakeApi: api,
      clock: () => now,
    );
  });

  tearDown(() {
    controller.dispose();
    scheduler.dispose();
  });

  test('a failed load sets a message instead of throwing', () async {
    repo.failReads = true;
    await controller.reload();
    expect(controller.loaded, isFalse);
    expect(controller.loadError, isNotNull);

    repo.failReads = false;
    await controller.reload();
    expect(controller.loaded, isTrue);
    expect(controller.loadError, isNull);
  });

  test('a failed refresh keeps the visits already on screen', () async {
    await repo.insert(makeVisit('a', now));
    await controller.reload();
    repo.failReads = true;
    await controller.reload();
    expect(controller.todaysVisits.single.id, 'a');
    expect(controller.loadError, isNotNull);
  });

  test('invalid input is rejected and nothing is stored', () async {
    await expectLater(
      controller.logVisit(shopName: '  ', outcome: Outcome.followUp, note: ''),
      throwsA(isA<ValidationException>()),
    );
    expect(repo.all, isEmpty);
  });

  test('a storage failure on save gives a safe, friendly message', () async {
    repo.failInserts = true;
    await expectLater(
      controller.logVisit(
          shopName: 'Shop', outcome: Outcome.followUp, note: ''),
      throwsA(isA<StorageException>().having(
          (e) => e.userMessage, 'message', contains('low on storage'))),
    );
  });

  test('saved text is cleaned before it is stored', () async {
    await controller.logVisit(
        shopName: '  Shop\u0000  One ', outcome: Outcome.shopClosed, note: ' x ');
    final v = repo.all.single;
    expect(v.shopName, 'Shop One');
    expect(v.note, 'x');
    expect(v.id, matches(RegExp(r'^[0-9a-f-]{36}$')));
  });

  test('unsynced visits from yesterday are listed', () async {
    await repo.insert(makeVisit('old', now.subtract(const Duration(days: 1))));
    await controller.reload();
    expect(controller.todaysVisits, isEmpty);
    expect(controller.earlierUnsynced.single.id, 'old');
  });

  test('the scheduler survives a broken connectivity plugin', () async {
    final s = SyncScheduler(
      engine: SyncEngine(repository: repo, api: ScriptedApi()),
      repository: repo,
      connectivity: FakeConnectivity(failCheck: true),
    );
    TestWidgetsFlutterBinding.ensureInitialized();
    await s.start(); // must not throw
    expect(s.online.value, isTrue);
    s.dispose();
    await s.requestSync(); // after dispose: a no-op, not a crash
  });
}
