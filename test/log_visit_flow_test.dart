import 'package:field_visits/data/visit_repository.dart';
import 'package:field_visits/main.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/sync/sync_engine.dart';
import 'package:field_visits/sync/sync_scheduler.dart';
import 'package:field_visits/sync/visit_api.dart';
import 'package:field_visits/visits_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('log a visit with no signal, then it syncs when signal returns',
      (tester) async {
    final repo = InMemoryVisitRepository();
    final api = FakeVisitApi(
      failureRate: 0,
      minLatency: Duration.zero,
      maxLatency: Duration.zero,
    )..offline = true;
    final scheduler = SyncScheduler(
      engine: SyncEngine(repository: repo, api: api),
      repository: repo,
      connectivity: FakeConnectivity(),
    );
    final controller = VisitsController(
        repository: repo, scheduler: scheduler, fakeApi: api);

    await tester.runAsync(() async {
      await controller.reload();
      await scheduler.start();
    });
    await tester.pumpWidget(FieldVisitsApp(controller: controller));
    expect(find.text('No visits logged today'), findsOneWidget);

    // Open the form and try to save it empty: validation stops it.
    await tester.tap(find.byKey(const Key('log-visit-fab')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-visit')));
    await tester.pump();
    expect(find.text('Enter the shop name'), findsOneWidget);
    expect(find.text('Choose an outcome'), findsOneWidget);

    // Fill it in and save.
    await tester.enterText(
        find.byKey(const Key('shop-name-field')), '  Sharma General Store ');
    await tester.tap(find.byKey(const Key('outcome-orderPlaced')));
    await tester.enterText(find.byKey(const Key('note-field')), 'Wants 2 cases');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('save-visit')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    // Back on the list: saved on the phone, not on the server.
    expect(find.text('Sharma General Store'), findsOneWidget);
    expect(find.text('Will retry'), findsOneWidget);
    expect(repo.all.single.syncStatus, SyncStatus.failed);
    expect(api.stored, isEmpty);

    // Signal comes back.
    await tester.runAsync(() async {
      api.offline = false;
      await controller.syncNow();
    });
    await tester.pumpAndSettle();

    expect(find.text('Synced'), findsOneWidget);
    expect(find.text('All visits synced'), findsOneWidget);
    expect(api.stored, hasLength(1));

    await tester.pumpWidget(const SizedBox());
    scheduler.dispose();
    controller.dispose();
  });
}
