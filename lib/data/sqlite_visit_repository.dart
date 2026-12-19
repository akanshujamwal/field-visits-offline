import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/visit.dart';
import 'visit_repository.dart';

/// SQLite-backed store. Survives app restarts, crashes and reboots.
///
/// Security: every query uses `?` placeholders, never string-built values, so
/// typed text can't inject SQL. The file sits in the app's private sandbox,
/// and Android backup of it is turned off (see AndroidManifest.xml).
class SqliteVisitRepository implements VisitRepository {
  SqliteVisitRepository._(this._db);

  static const _table = 'visits';
  static const _schemaVersion = 1;

  final Database _db;
  final StreamController<void> _changes = StreamController.broadcast();

  /// Opens (or creates) the database. Pass [factory] and [path] in tests to
  /// use an in-memory FFI database instead of the device's file system.
  static Future<SqliteVisitRepository> open({
    DatabaseFactory? factory,
    String? path,
  }) async {
    final dbFactory = factory ?? databaseFactory;
    final dbPath =
        path ?? p.join(await dbFactory.getDatabasesPath(), 'field_visits.db');
    final db = await dbFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: _schemaVersion,
        onCreate: (db, version) => _migrate(db, 0, version),
        onUpgrade: _migrate,
      ),
    );
    return SqliteVisitRepository._(db);
  }

  /// Versioned migrations: add a new `if (from < N)` block per schema change.
  static Future<void> _migrate(Database db, int from, int to) async {
    if (from < 1) {
      await db.execute('''
        CREATE TABLE $_table (
          id TEXT PRIMARY KEY,
          shop_name TEXT NOT NULL,
          outcome TEXT NOT NULL,
          note TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          sync_status TEXT NOT NULL,
          attempts INTEGER NOT NULL DEFAULT 0,
          last_error TEXT,
          next_attempt_at INTEGER,
          synced_at INTEGER
        )
      ''');
      await db.execute(
          'CREATE INDEX idx_visits_created_at ON $_table (created_at)');
      await db.execute(
          'CREATE INDEX idx_visits_sync_status ON $_table (sync_status)');
    }
  }

  @override
  Stream<void> get changes => _changes.stream;

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Future<void> insert(Visit visit) async {
    await _db.insert(_table, visit.toRow(),
        conflictAlgorithm: ConflictAlgorithm.abort);
    _notify();
  }

  @override
  Future<void> update(Visit visit) async {
    await _db.update(_table, visit.toRow(),
        where: 'id = ?', whereArgs: [visit.id]);
    _notify();
  }

  @override
  Future<List<Visit>> visitsCreatedBetween(DateTime start, DateTime end) async {
    final rows = await _db.query(
      _table,
      where: 'created_at >= ? AND created_at < ?',
      whereArgs: [start.millisecondsSinceEpoch, end.millisecondsSinceEpoch],
      orderBy: 'created_at DESC',
    );
    return parseVisitRows(rows);
  }

  @override
  Future<List<Visit>> unsyncedCreatedBefore(DateTime before) async {
    final rows = await _db.query(
      _table,
      where: "sync_status != 'synced' AND created_at < ?",
      whereArgs: [before.millisecondsSinceEpoch],
      orderBy: 'created_at DESC',
    );
    return parseVisitRows(rows);
  }

  @override
  Future<List<Visit>> dueForSync(DateTime now,
      {bool ignoreBackoff = false}) async {
    final horizon = now.add(VisitRepository.staleRetryHorizon);
    final rows = await _db.query(
      _table,
      where: ignoreBackoff
          ? "sync_status IN ('pending', 'failed')"
          : "sync_status = 'pending' OR "
              "(sync_status = 'failed' AND "
              '(next_attempt_at IS NULL OR next_attempt_at <= ? '
              ' OR next_attempt_at > ?))',
      whereArgs: ignoreBackoff
          ? null
          : [now.millisecondsSinceEpoch, horizon.millisecondsSinceEpoch],
      orderBy: 'created_at ASC',
    );
    return parseVisitRows(rows);
  }

  @override
  Future<DateTime?> nextRetryAt() async {
    final rows = await _db.rawQuery(
        "SELECT MIN(next_attempt_at) AS t FROM $_table "
        "WHERE sync_status = 'failed'");
    final t = rows.first['t'] as int?;
    return t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
  }

  @override
  Future<int> unsyncedCount() async {
    final rows = await _db.rawQuery(
        "SELECT COUNT(*) AS n FROM $_table WHERE sync_status != 'synced'");
    return rows.first['n'] as int;
  }

  @override
  Future<int> resetStuckSyncing() async {
    final n = await _db.update(
      _table,
      {'sync_status': SyncStatus.pending.name},
      where: 'sync_status = ?',
      whereArgs: [SyncStatus.syncing.name],
    );
    if (n > 0) _notify();
    return n;
  }

  @override
  Future<void> close() async {
    await _changes.close();
    await _db.close();
  }
}
