import 'package:field_visits/data/visit_repository.dart';
import 'package:field_visits/main.dart';
import 'package:field_visits/screens/log_visit_screen.dart';
import 'package:field_visits/sync/sync_engine.dart';
import 'package:field_visits/sync/sync_scheduler.dart';
import 'package:field_visits/sync/visit_api.dart';
import 'package:field_visits/visits_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('storage that fails to open shows a retry screen, and retry '
      'recovers', (tester) async {
    var attempts = 0;
    SyncScheduler? scheduler;
    VisitsController? controller;
    Future<AppServices> factory() async {
      attempts++;
      if (attempts == 1) throw Exception('disk I/O error');
      final repo = InMemoryVisitRepository();
      final api = FakeVisitApi();
      scheduler = SyncScheduler(
        engine: SyncEngine(repository: repo, api: api),
        repository: repo,
        connectivity: FakeConnectivity(),
      );
      controller = VisitsController(
          repository: repo, scheduler: scheduler!, fakeApi: api);
      await controller!.reload();
      return AppServices(controller!, scheduler!);
    }

    await tester.pumpWidget(AppRoot(servicesFactory: factory));
    await tester.pumpAndSettle();
    expect(find.text("Can't open your saved visits"), findsOneWidget);
    expect(find.textContaining('disk I/O'), findsNothing,
        reason: 'internal errors are never shown');

    await tester.tap(find.byKey(const Key('startup-retry')));
    await tester.pumpAndSettle();
    expect(find.text('No visits logged today'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    controller?.dispose();
    scheduler?.dispose();
  });

  testWidgets('leaving the form with typed text asks before discarding',
      (tester) async {
    final repo = InMemoryVisitRepository();
    final api = FakeVisitApi();
    final scheduler = SyncScheduler(
      engine: SyncEngine(repository: repo, api: api),
      repository: repo,
      connectivity: FakeConnectivity(),
    );
    final controller = VisitsController(
        repository: repo, scheduler: scheduler, fakeApi: api);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => LogVisitScreen(controller: controller))),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byKey(const Key('shop-name-field')), 'Half typed');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Discard this visit?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Half typed'), findsOneWidget, reason: 'text kept');

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-visit')));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget, reason: 'back on first screen');
    expect(repo.all, isEmpty);

    controller.dispose();
    scheduler.dispose();
  });
}
