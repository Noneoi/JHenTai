import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:sqlite3/sqlite3.dart';

const _index = 'idx_gh2_last_read_time';
const _legacy = GalleryHistoryData(gid: 1, jsonBody: 'legacy', lastReadTime: '2024-01-01');
const _current = GalleryHistoryV2Data(gid: 1, jsonBody: 'current', lastReadTime: '2026-01-01');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File file;
  _ObservedDb? active;

  Future<_ObservedDb> open({bool readOnly = false, bool full = false, SqliteException? failure}) async {
    await active?.close();
    final raw = sqlite3.open(file.path, mode: readOnly ? OpenMode.readOnly : OpenMode.readWriteCreate);
    final db = _ObservedDb(NativeDatabase.opened(raw), failure);
    appDb = active = db;
    if (full) {
      final pages = raw.select('PRAGMA page_count').single['page_count'];
      raw.execute('PRAGMA max_page_count = $pages');
    }
    return db;
  }

  Future<int> pragma(String name) async => (await appDb.customSelect('PRAGMA $name').getSingle()).read<int>(name);

  Future<List<String>> indexedColumns() async {
    final rows = await appDb.customSelect('PRAGMA index_info($_index)').get();
    return rows.map((row) => row.read<String>('name')).toList();
  }

  setUp(() async {
    final previous = appDb;
    final previousLog = log;
    final warning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    final root = await Directory.systemTemp.createTemp('jhentai-history-index-');
    addTearDown(() async {
      await active?.close();
      active = null;
      appDb = previous;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warning;
      await root.delete(recursive: true);
    });
    log = LogService()..beginStartup();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    file = File('${root.path}/db.sqlite');
    await open();
    await appDb.into(appDb.galleryHistory).insert(_legacy);
  });

  test('schema 20 creates the history table and its time index without moving pending legacy history', () async {
    await _restoreSchema20();
    expect(await indexedColumns(), isEmpty);
    final upgraded = await open();
    expect(await pragma('user_version'), 29);
    expect(await indexedColumns(), ['lastReadTime']);
    expect(upgraded.creations, 1);
    expect(await appDb.select(appDb.galleryHistory).get(), [_legacy]);
    expect(await GalleryHistoryDao.selectTotalCount(), 0);
    await GalleryHistoryDao.replaceHistory(_current);
    final reopened = await open();
    expect(await GalleryHistoryDao.selectAll(), [_current]);
    expect(await indexedColumns(), ['lastReadTime']);
    expect(reopened.creations, 0);
  });

  test('current libraries keep the fresh index and repair a missing one only once across restarts', () async {
    expect(await indexedColumns(), ['lastReadTime']);
    final fresh = await open();
    expect(await indexedColumns(), ['lastReadTime']);
    expect(fresh.creations, 0);
    await appDb.customStatement('DROP INDEX $_index');
    final rows = [
      for (var gid = 1; gid <= 203; gid++)
        GalleryHistoryV2Data(gid: gid, jsonBody: '{"id":$gid}', lastReadTime: gid.isOdd ? '2026-02-02' : '2026-02-01'),
    ];
    await GalleryHistoryDao.batchReplaceHistory(rows);
    final ordered = [...rows.reversed.where((r) => r.gid.isOdd), ...rows.reversed.where((r) => r.gid.isEven)];
    expect(await GalleryHistoryDao.selectAll(), ordered.reversed);
    final before = await pragma('schema_version');

    final repaired = await open();
    expect(await GalleryHistoryDao.selectByPageIndex(2, 100), ordered.skip(200));
    expect(await GalleryHistoryDao.selectByPageIndex(0, 100), ordered.take(100));
    expect(await GalleryHistoryDao.selectByPageIndex(1, 100), ordered.skip(100).take(100));
    expect(await appDb.select(appDb.galleryHistory).get(), [_legacy]);
    expect(await indexedColumns(), ['lastReadTime']);
    expect(repaired.creations, 1);
    expect(await pragma('schema_version'), before + 1);
    expect(await pragma('user_version'), 29);
    final plan = await appDb.customSelect('''
      EXPLAIN QUERY PLAN SELECT * FROM gallery_history_v2
      ORDER BY lastReadTime DESC, gid DESC LIMIT 100 OFFSET 100
    ''').get();
    final details = plan.map((r) => r.read<String>('detail')).join(' ');
    expect(details, contains(_index));
    expect(details, isNot(contains('TEMP B-TREE')));

    final reopened = await open();
    expect(await GalleryHistoryDao.selectAll(), ordered.reversed);
    expect(reopened.creations, 0);
    expect(await pragma('schema_version'), before + 1);
    expect(await GalleryHistoryDao.deleteHistory(ordered.removeAt(99).gid), 1);
    expect(await GalleryHistoryDao.selectByPageIndex(0, 100), ordered.take(100));
    expect(await GalleryHistoryDao.selectByPageIndex(1, 100), ordered.skip(100).take(100));
    expect(await GalleryHistoryDao.selectByPageIndex(2, 100), ordered.skip(200));
  });

  for (final (reason, code) in const [('read-only', SqlError.SQLITE_READONLY), ('full', SqlError.SQLITE_FULL), ('busy', SqlError.SQLITE_BUSY)]) {
    test('a $reason library stays readable and retries the missing history index on the next open', () async {
      await appDb.customStatement('DROP INDEX $_index');
      await GalleryHistoryDao.replaceHistory(_current);
      await appDb.customStatement('VACUUM');
      final writer = code == SqlError.SQLITE_BUSY ? sqlite3.open(file.path) : null;
      try {
        writer?.execute('BEGIN IMMEDIATE');
        final db = await open(readOnly: code == SqlError.SQLITE_READONLY, full: code == SqlError.SQLITE_FULL);
        expect(await GalleryHistoryDao.selectByPageIndex(0, 100), [_current]);
        expect(await appDb.select(appDb.galleryHistory).get(), [_legacy]);
        expect(await indexedColumns(), isEmpty);
        expect(db.errorCode, code);
      } finally {
        writer?.dispose();
      }
      await open();
      expect(await indexedColumns(), ['lastReadTime']);
      expect(await GalleryHistoryDao.selectAll(), [_current]);
      expect((await appDb.customSelect('PRAGMA integrity_check').getSingle()).data.values.single, 'ok');
    });
  }

  for (final (name, change) in const [
    ('absent', 'DROP TABLE gallery_history_v2'),
    ('missing the sort column', 'ALTER TABLE gallery_history_v2 DROP COLUMN lastReadTime'),
    ('missing the body', 'ALTER TABLE gallery_history_v2 DROP COLUMN jsonBody'),
    ('with an unknown column', 'ALTER TABLE gallery_history_v2 ADD COLUMN other TEXT'),
    ('using an occupied index name', 'CREATE INDEX $_index ON gallery_history (gid)'),
    ('from a newer database', 'PRAGMA user_version = 30'),
  ]) {
    test('history $name does not trigger index creation or prevent unrelated reads', () async {
      await appDb.customStatement('DROP INDEX $_index');
      await appDb.customStatement(change);
      final before = await pragma('schema_version');
      final db = await open();
      expect(await appDb.select(appDb.galleryHistory).get(), [_legacy]);
      expect(db.creations, 0);
      expect(await pragma('schema_version'), before);
    });
  }

  test('an unfamiliar history layout stays untouched even after reopening a newer database', () async {
    await appDb.customStatement('DROP INDEX $_index');
    await GalleryHistoryDao.replaceHistory(_current);
    await appDb.customStatement('ALTER TABLE gallery_history_v2 ADD COLUMN extra TEXT');
    await appDb.customStatement('PRAGMA user_version = 30');
    for (var i = 0; i < 2; i++) {
      final db = await open();
      expect(await GalleryHistoryDao.selectAll(), [_current]);
      expect(db.creations, 0);
      expect(await indexedColumns(), isEmpty);
    }
  });

  for (final code in [SqlError.SQLITE_AUTH, SqlError.SQLITE_PERM, SqlError.SQLITE_LOCKED, SqlError.SQLITE_CANTOPEN]) {
    test('an unavailable index write ($code) does not block history reads or a later repair', () async {
      await appDb.customStatement('DROP INDEX $_index');
      await GalleryHistoryDao.replaceHistory(_current);
      final db = await open(failure: SqliteException(code, 'synthetic index write failure'));
      expect(await GalleryHistoryDao.selectAll(), [_current]);
      expect(db.errorCode, code);
      expect(await indexedColumns(), isEmpty);
      await open();
      expect(await indexedColumns(), ['lastReadTime']);
    });
  }

  for (final code in [SqlError.SQLITE_ERROR, SqlError.SQLITE_CORRUPT, SqlExtendedError.SQLITE_IOERR_READ]) {
    test('unrelated SQLite error $code while creating the index still propagates', () async {
      await appDb.customStatement('DROP INDEX $_index');
      final failure = SqliteException(code, 'synthetic SQL error');
      await open(failure: failure);
      await expectLater(GalleryHistoryDao.selectTotalCount(), throwsA(same(failure)));
    });
  }
}

// Reverse only the changes since schema 20. Opening the file runs the real
// upgrade, including the pre-v21 createTable call and subsequent migrations.
Future<void> _restoreSchema20() async {
  for (final sql in [
    'ALTER TABLE image DROP COLUMN source_revision',
    'DROP TABLE gallery_download_batch_registration',
    'DROP TABLE gallery_download_batch_member',
    'DROP TRIGGER gallery_queue_download_run',
    'DROP TRIGGER gallery_queue_update',
    'DROP TRIGGER gallery_queue_insert',
    'DROP TRIGGER gallery_queue_delete',
    'DROP TABLE gallery_queue_identity',
    'ALTER TABLE image DROP COLUMN originalImageUrl',
    'ALTER TABLE archive_downloaded_v2 DROP COLUMN parse_source',
    'DROP TABLE local_config',
    'DROP TABLE gallery_history_v2',
    for (final (table, prefix) in [('archive_downloaded_v2', 'a'), ('gallery_downloaded_v2', 'g')]) ...[
      'DROP INDEX ${prefix}_idx_tag_refresh_time',
      'ALTER TABLE $table DROP COLUMN tag_refresh_time',
      'ALTER TABLE $table DROP COLUMN tags',
      'ALTER TABLE $table DROP COLUMN sanitized_title',
    ],
    'PRAGMA user_version = 20',
  ]) {
    await appDb.customStatement(sql);
  }
}

class _ObservedDb extends AppDb {
  _ObservedDb(QueryExecutor executor, this.failure) : super.forTesting(executor);

  final SqliteException? failure;
  int creations = 0;
  int? errorCode;

  @override
  Future<void> customStatement(String statement, [List<dynamic>? args]) async {
    if (statement.startsWith('CREATE INDEX') && statement.contains(_index)) {
      creations++;
      try {
        if (failure != null) {
          throw failure!;
        }
        await super.customStatement(statement, args);
      } on SqliteException catch (e) {
        errorCode = e.resultCode;
        rethrow;
      }
    } else {
      await super.customStatement(statement, args);
    }
  }
}
