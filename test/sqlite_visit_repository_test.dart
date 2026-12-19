import 'dart:io';

import 'package:field_visits/data/sqlite_visit_repository.dart';
import 'package:field_visits/models/visit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late String dbPath;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('field_visits_test');
    dbPath = p.join(dir.path, 'visits.db');
  });

  tearDown(() => dir.delete(recursive: true));

  Future<SqliteVisitRepository> open() =>
      SqliteVisitRepository.open(factory: databaseFactoryFfi, path: dbPath);

  final today = DateTime(2026, 12, 18, 9, 30);

  Visit visit(String id, DateTime at,
          {SyncStatus status = SyncStatus.pending}) =>
      Visit(
        id: id,
        shopName: 'Shop $id',
        outcome: Outcome.followUp,
        note: 'note $id',
        createdAt: at,
        syncStatus: status,
      );

  test('visits are still there after the app restarts', () async {
    final first = await open();
    await first.insert(visit('a', today));
    await first.close(); // app killed

    final second = await open(); // app opened again
    final start = DateTime(2026, 12, 18);
    final visits =
        await second.visitsCreatedBetween(start, start.add(const Duration(days: 1)));
    expect(visits.single.id, 'a');
    expect(visits.single.note, 'note a');
    expect(visits.single.outcome, Outcome.followUp);
    await second.close();
  });

  test("today's list excludes other days and is newest first", () async {
    final repo = await open();
    await repo.insert(visit('yesterday', today.subtract(const Duration(days: 1))));
    await repo.insert(visit('early', today));
    await repo.insert(visit('late', today.add(const Duration(hours: 3))));

    final start = DateTime(2026, 12, 18);
    final visits =
        await repo.visitsCreatedBetween(start, start.add(const Duration(days: 1)));
    expect(visits.map((v) => v.id), ['late', 'early']);
    await repo.close();
  });

  test('dueForSync honours backoff and skips synced visits', () async {
    final repo = await open();
    final now = today.add(const Duration(hours: 1));
    await repo.insert(visit('pending', today));
    await repo.insert(visit('synced', today, status: SyncStatus.synced));
    await repo.insert(visit('ready', today, status: SyncStatus.failed)
        .copyWith(nextAttemptAt: now.subtract(const Duration(seconds: 1))));
    await repo.insert(visit('waiting', today, status: SyncStatus.failed)
        .copyWith(nextAttemptAt: now.add(const Duration(minutes: 1))));

    final due = await repo.dueForSync(now);
    expect(due.map((v) => v.id), unorderedEquals(['pending', 'ready']));
    expect(await repo.unsyncedCount(), 3);
    expect(await repo.nextRetryAt(), now.subtract(const Duration(seconds: 1)));
    await repo.close();
  });

  test('resetStuckSyncing recovers visits left mid-upload', () async {
    final repo = await open();
    await repo.insert(visit('a', today, status: SyncStatus.syncing));
    expect(await repo.resetStuckSyncing(), 1);
    final due = await repo.dueForSync(today);
    expect(due.single.syncStatus, SyncStatus.pending);
    await repo.close();
  });

  test('a damaged row is skipped, the rest still load, nothing is deleted',
      () async {
    final repo = await open();
    await repo.insert(visit('good', today));
    await repo.close();

    // Simulate a row written by a newer app version or damaged on disk.
    final raw = await databaseFactoryFfi.openDatabase(dbPath);
    await raw.insert('visits', {
      ...visit('bad', today).toRow(),
      'outcome': 'from_the_future',
    });
    await raw.close();

    final reopened = await open();
    final start = DateTime(2026, 12, 18);
    final visits = await reopened.visitsCreatedBetween(
        start, start.add(const Duration(days: 1)));
    expect(visits.map((v) => v.id), ['good']);
    expect(await reopened.unsyncedCount(), 2, reason: 'bad row kept on disk');
    await reopened.close();
  });

  test('unsynced visits from earlier days are found', () async {
    final repo = await open();
    final start = DateTime(2026, 12, 18);
    await repo.insert(visit('old-pending', start.subtract(const Duration(hours: 3))));
    await repo.insert(visit('old-synced', start.subtract(const Duration(hours: 2)),
        status: SyncStatus.synced));
    await repo.insert(visit('today', today));

    final earlier = await repo.unsyncedCreatedBefore(start);
    expect(earlier.map((v) => v.id), ['old-pending']);
    await repo.close();
  });

  test('a retry time far in the future (clock moved back) counts as due',
      () async {
    final repo = await open();
    final now = today;
    await repo.insert(visit('skewed', today, status: SyncStatus.failed)
        .copyWith(nextAttemptAt: now.add(const Duration(days: 1))));
    final due = await repo.dueForSync(now);
    expect(due.single.id, 'skewed');
    await repo.close();
  });

  test('SQL-looking text is stored and read back unchanged', () async {
    final repo = await open();
    const sneaky = "x'); DROP TABLE visits;--";
    await repo.insert(Visit(
      id: 'sql',
      shopName: sneaky,
      outcome: Outcome.orderPlaced,
      note: sneaky,
      createdAt: today,
    ));
    final start = DateTime(2026, 12, 18);
    final visits = await repo.visitsCreatedBetween(
        start, start.add(const Duration(days: 1)));
    expect(visits.single.shopName, sneaky);
    await repo.close();
  });

  test('inserting the same id twice fails instead of overwriting', () async {
    final repo = await open();
    await repo.insert(visit('a', today));
    await expectLater(repo.insert(visit('a', today)), throwsA(anything));
    await repo.close();
  });
}
