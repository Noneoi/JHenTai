import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final workers = _Workers();
  setUpAll(workers.worker.init);
  tearDownAll(workers.worker.dispose);
  late Directory root;
  late File backup;
  late File working;
  late _Log logger;
  AppDb? active;
  final handler = MigrateGalleryHistoryHandler();
  const key = ConfigEnum.migrateGalleryHistory;
  Future<String?> marker() => localConfigService.read(configKey: key);

  Future<void> open(File file) async {
    await active?.close();
    final db = active = appDb = AppDb.forTesting(NativeDatabase(file));
    localConfigService = LocalConfigService(db);
    expect((await db.customSelect('PRAGMA integrity_check').getSingle()).read<String>('integrity_check'), 'ok');
  }

  Future<List<GalleryHistoryData>> legacy() => appDb.select(appDb.galleryHistory).get();

  Future<void> restore(List<GalleryHistoryData> rows, {List<GalleryHistoryV2Data> current = const []}) async {
    await appDb.batch((batch) => batch.insertAll(appDb.galleryHistory, rows));
    await GalleryHistoryDao.batchReplaceHistory(current);
    await appDb.customStatement('VACUUM INTO ?', [backup.path]);
    await open(await backup.copy(working.path));
    expect(await legacy(), unorderedEquals(rows));
    expect(await GalleryHistoryDao.selectAll(), unorderedEquals(current));
  }

  setUp(() async {
    final (database, store, isolate, previousLog) = (appDb, localConfigService, isolateService, log);
    final warning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    root = await Directory.systemTemp.createTemp('jhentai-legacy-history-');
    addTearDown(() async {
      await active?.close();
      active = null;
      appDb = database;
      localConfigService = store;
      isolateService = isolate;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warning;
      await root.delete(recursive: true);
    });
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = logger = _Log();
    isolateService = workers;
    workers.pages.clear();
    workers.beforeConversion = null;
    backup = File('${root.path}/backup.sqlite');
    working = File('${root.path}/working.sqlite');
    await open(File('${root.path}/seed.sqlite'));
  });

  test('a synthetic two-table backup restores the original bytes after changes to a working copy', () async {
    await restore([_old(1)], current: [_new(2)]);
    await appDb.customStatement('DELETE FROM gallery_history');
    await GalleryHistoryDao.deleteAllHistory();
    await open(await backup.copy('${root.path}/recovered.sqlite'));
    expect(await legacy(), [_old(1)]);
    expect(await GalleryHistoryDao.selectAll(), [_new(2)]);
    expect(await marker(), isNull);
  });

  test('an old table alone does not authorize restoring records on a fresh or completed installation', () async {
    await restore([_old(1)]);
    expect(await handler.match(null, 13), isFalse);
    expect(await marker(), 'true');
    expect(await handler.match(11, 13), isFalse);
    expect(await handler.match(13, 13), isFalse);
    expect(await legacy(), [_old(1)]);
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
    expect(await handler.match(10, 13), isTrue);
    await localConfigService.delete(configKey: key);
    expect(await handler.match(13, 13), isTrue);
  });

  for (final count in [0, 1, 59, 60, 61, 120, 1201]) {
    test('$count equal-time rows move in bounded pages without per-page sleeps', () async {
      await restore([for (int gid = count; gid > 0; gid--) _old(gid)]);
      final waits = <Duration>[];
      await runZoned(handler.onReady, zoneSpecification: ZoneSpecification(createTimer: (self, parent, zone, duration, callback) {
        waits.add(duration);
        return parent.createTimer(zone, duration, callback);
      }));
      expect(waits.where((d) => d > Duration.zero), isEmpty);
      expect(workers.pages, [...List.filled(count ~/ 60, 60), if (count % 60 > 0) count % 60]);
      expect(await GalleryHistoryDao.selectAll(), [for (int gid = 1; gid <= count; gid++) _new(gid)]);
      expect(await legacy(), isEmpty);
      expect(await marker(), 'true');
      expect(logger.succeeded, isTrue);
    });
  }

  test('integer ratings, numeric cover dimensions and timestamps before 1970 keep their meaning', () async {
    const early = '1969-12-31 15:00:01.000';
    final old = _old(7, fields: {
      'rating': 4,
      'cover': {'url': 'cover', 'width': 160, 'height': 240, 'downloadStatus': 0},
    }).copyWith(lastReadTime: early);
    await restore([_old(1), old]);
    await handler.onReady();
    final rows = await GalleryHistoryDao.selectAll();
    expect(rows.first.lastReadTime, early);
    expect(rows.last, _new(1));
    final page = await historyService.getByPageIndex(0);
    expect(page.map((row) => row.galleryUrl.gid), [1, 7]);
    expect(page.last.rating, 4.0);
    expect(page.last.tags, ['artist:A:B, C']);
    expect(await marker(), 'true');
  });

  test('a broken row is retained without starving later equal-time records or reporting completion', () async {
    final broken = _old(1).copyWith(jsonBody: '{');
    await restore([broken, for (int gid = 2; gid <= 61; gid++) _old(gid)]);
    await expectLater(handler.onReady(), throwsStateError);
    expect(await legacy(), [broken]);
    expect(await GalleryHistoryDao.selectAll(), [for (int gid = 2; gid <= 61; gid++) _new(gid)]);
    expect(await marker(), isNull);
    expect(logger.succeeded, isFalse);
    expect(workers.pages, [60, 1]);
    await appDb.into(appDb.galleryHistory).insertOnConflictUpdate(_old(1));
    await handler.onReady();
    expect(await legacy(), isEmpty);
    expect(await GalleryHistoryDao.selectTotalCount(), 61);
    expect(await marker(), 'true');
  });

  test('a whole unreadable page, invalid identities and a damaged target cannot hide the next good record', () async {
    final rejected = [
      for (int gid = 1; gid <= 60; gid++) _old(gid).copyWith(jsonBody: 'null'),
      _old(61, fields: {'gid': 1}),
      _old(62, fields: {'galleryUrl': 'https://e-hentai.org/g/12/0123456789/'}),
      _old(63, fields: {'token': 'abcdefghij'}),
      _old(64, fields: {'publishTime': 'not a date'}),
      _old(65, fields: {'rating': '4.0'}),
      _old(66).copyWith(lastReadTime: ''),
      _old(67, fields: {
        'cover': {'url': 'cover', 'downloadStatus': 999}
      }),
      _old(68),
    ];
    final damaged = _new(68).copyWith(jsonBody: 'broken');
    await restore([...rejected, _old(69)], current: [damaged]);
    await expectLater(handler.onReady(), throwsStateError);
    expect(workers.pages, [60, 9]);
    expect(await legacy(), rejected);
    expect(await GalleryHistoryDao.selectAll(), [damaged, _new(69)]);
    expect(await marker(), isNull);
    expect(logger.succeeded, isFalse);
  });

  test('a newer user record survives the upgrade and is never replayed after deletion', () async {
    final newer = _new(1, title: 'User version').copyWith(lastReadTime: '2025-03-01 07:05:00.000');
    await restore([_old(1)], current: [newer]);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), [newer]);
    expect(await legacy(), isEmpty);
    expect(await marker(), 'true');
    await historyService.delete(1);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
  });

  test('a silently ignored source deletion rolls back the target insert and permits retry', () async {
    final original = [_old(1), _old(2)];
    await restore(original);
    await appDb.customStatement('''
      CREATE TEMP TRIGGER skip_delete BEFORE DELETE ON gallery_history WHEN OLD.gid = 2
      BEGIN SELECT RAISE(IGNORE); END
    ''');
    await expectLater(handler.onReady(), throwsStateError);
    expect(await marker(), isNull);
    expect(await legacy(), original);
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
    await appDb.customStatement('DROP TRIGGER skip_delete');
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), [_new(1), _new(2)]);
    expect(await legacy(), isEmpty);
    expect(await marker(), 'true');
  });

  for (final (failure, trigger) in [
    ('ignored insert', 'BEFORE INSERT ON gallery_history_v2 WHEN NEW.gid = 2 BEGIN SELECT RAISE(IGNORE); END'),
    ('changed destination', "AFTER DELETE ON gallery_history WHEN OLD.gid = 2 BEGIN UPDATE gallery_history_v2 SET jsonBody = 'broken' WHERE gid = 1; END"),
    ('deferred commit', 'AFTER DELETE ON gallery_history WHEN OLD.gid = 2 BEGIN INSERT INTO hold VALUES (OLD.gid); END'),
  ]) {
    test('$failure failure keeps both tables and the completion marker unchanged', () async {
      final originals = [_old(1), _old(2)];
      final existing = _new(1, title: 'Chosen version');
      await restore(originals, current: [existing]);
      await appDb.customStatement('PRAGMA foreign_keys = ON');
      await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES gallery_history(gid) DEFERRABLE INITIALLY DEFERRED)');
      await appDb.customStatement('CREATE TEMP TRIGGER stop_move $trigger');
      final error = failure == 'deferred commit' ? throwsA(predicate<Object>((e) => e.toString().contains('FOREIGN KEY'))) : throwsStateError;
      await expectLater(handler.onReady(), error);
      expect(await legacy(), originals);
      expect(await GalleryHistoryDao.selectAll(), [existing]);
      expect(await marker(), isNull);
      expect(logger.succeeded, isFalse);
      await appDb.customStatement('DROP TRIGGER stop_move');
      await handler.onReady();
      expect(await GalleryHistoryDao.selectAll(), [existing, _new(2)]);
      expect(await marker(), 'true');
    });
  }

  test('clearing after an interrupted upgrade also clears legacy rows that have not moved yet', () async {
    await restore([for (var gid = 1; gid <= 121; gid++) _old(gid)]);
    await appDb.customStatement("""
      CREATE TEMP TRIGGER stop_page BEFORE INSERT ON gallery_history_v2 WHEN NEW.gid = 61
      BEGIN SELECT RAISE(ABORT, 'stop second page'); END
    """);
    await expectLater(handler.onReady(), throwsA(predicate<Object>((e) => e.toString().contains('stop second page'))));
    expect(await legacy(), hasLength(61));
    expect(await GalleryHistoryDao.selectAll(), hasLength(60));
    expect(await historyService.deleteAll(), isTrue);
    await open(working);
    await MigrateGalleryHistoryHandler().onReady();
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
    expect(await legacy(), isEmpty);
    expect(await marker(), 'true');
  });

  test('a clear during conversion cannot republish old history from the in-flight page', () async {
    await restore([for (var gid = 1; gid <= 61; gid++) _old(gid)], current: [_new(100)]);
    workers.beforeConversion = () async => expect(await historyService.deleteAll(), isTrue);
    await handler.onReady();
    await open(working);
    await handler.onReady();
    expect(await legacy(), isEmpty);
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
  });

  test('a single history deletion and a failed clear are atomic across both schemas', () async {
    await restore([_old(1), _old(2)], current: [_new(1), _new(2)]);
    await appDb.customStatement("""
      CREATE TEMP TRIGGER skip_first BEFORE DELETE ON gallery_history WHEN OLD.gid=1
      BEGIN SELECT RAISE(IGNORE); END
    """);
    await expectLater(historyService.deleteAll(), throwsStateError);
    await expectLater(historyService.delete(1), throwsStateError);
    expect(await legacy(), [_old(1), _old(2)]);
    expect(await GalleryHistoryDao.selectAll(), [_new(1), _new(2)]);
    await appDb.customStatement('DROP TRIGGER skip_first');
    expect(await historyService.delete(1), isTrue);
    await open(working);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), [_new(2)]);
    expect(await legacy(), isEmpty);
  });

  test('an interrupted second batch resumes from the database without replaying a deleted first-batch item', () async {
    await restore([for (int gid = 1; gid <= 121; gid++) _old(gid)]);
    await appDb.customStatement('''
      CREATE TEMP TRIGGER stop_move BEFORE INSERT ON gallery_history_v2 WHEN NEW.gid = 65
      BEGIN SELECT RAISE(ABORT, 'second batch interrupted'); END
    ''');
    await expectLater(handler.onReady(), throwsA(predicate<Object>((e) => e.toString().contains('second batch interrupted'))));
    expect(await legacy(), [for (int gid = 61; gid <= 121; gid++) _old(gid)]);
    expect(await GalleryHistoryDao.selectAll(), [for (int gid = 1; gid <= 60; gid++) _new(gid)]);
    expect(await marker(), isNull);
    expect(logger.succeeded, isFalse);
    await historyService.delete(1);
    await open(working);
    final retry = MigrateGalleryHistoryHandler();
    expect(await retry.match(13, 13), isTrue);
    await retry.onReady();
    expect(await legacy(), isEmpty);
    expect(await GalleryHistoryDao.selectAll(), [for (int gid = 2; gid <= 121; gid++) _new(gid)]);
    expect(await retry.match(13, 13), isFalse);
  });

  test('a lost completion write is retried after reopening without replaying deleted history', () async {
    await restore([_old(1)]);
    await appDb.customStatement('''
      CREATE TEMP TRIGGER skip_marker BEFORE INSERT ON local_config WHEN NEW.config_key = 'migrateGalleryHistory'
      BEGIN SELECT RAISE(IGNORE); END
    ''');
    await expectLater(handler.onReady(), throwsStateError);
    expect(await marker(), isNull);
    expect(logger.succeeded, isFalse);
    expect(await legacy(), isEmpty);
    expect(await historyService.delete(1), isTrue);
    await open(working);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
    expect(await marker(), 'true');
  });

  test('a legacy replacement during conversion cannot be deleted using a stale snapshot', () async {
    await restore([_old(1)]);
    final replacement = _old(1, fields: {'title': 'Changed'});
    workers.beforeConversion = () async => appDb.into(appDb.galleryHistory).insertOnConflictUpdate(replacement);
    await expectLater(handler.onReady(), throwsStateError);
    expect(await legacy(), [replacement]);
    expect(await GalleryHistoryDao.selectAll(), isEmpty);
    expect(await marker(), isNull);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), [_new(1, title: 'Changed')]);
  });

  test('a user deletion during conversion is honored on the current and later pages after restart', () async {
    await restore([for (var gid = 1; gid <= 61; gid++) _old(gid)], current: [_new(1, title: 'Current'), _new(61)]);
    workers.beforeConversion = () async {
      await historyService.delete(1);
      await historyService.delete(61);
    };
    await handler.onReady();
    await open(working);
    await handler.onReady();
    expect(await legacy(), isEmpty);
    expect(await GalleryHistoryDao.selectAll(), [for (var gid = 2; gid <= 60; gid++) _new(gid)]);
    expect(await marker(), 'true');
  });

  test('a gallery recorded during conversion wins without interrupting the rest of the page', () async {
    final fresh = _new(2, title: 'Just opened');
    await restore([_old(1), _old(2)]);
    workers.beforeConversion = () async => GalleryHistoryDao.replaceHistory(fresh);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectAll(), [_new(1), fresh]);
    expect(await legacy(), isEmpty);
    expect(await marker(), 'true');
  });

  test('incoming legacy writes cannot extend a pass indefinitely or be marked complete without a move', () async {
    await restore([for (int gid = 1; gid <= 60; gid++) _old(gid)]);
    workers.beforeConversion = () async => appDb.into(appDb.galleryHistory).insert(_old(61));
    await expectLater(handler.onReady(), throwsStateError);
    expect(workers.pages, [60]);
    expect(await legacy(), [_old(61)]);
    expect(await marker(), isNull);
    await handler.onReady();
    expect(await GalleryHistoryDao.selectTotalCount(), 61);
    expect(await marker(), 'true');
  });
}

const _time = '2024-09-12 12:00:00.000';

GalleryHistoryData _old(int gid, {Map<String, Object?> fields = const {}}) => GalleryHistoryData(
      gid: gid,
      lastReadTime: _time,
      jsonBody: jsonEncode({
        'gid': gid,
        'token': '0123456789',
        'galleryUrl': 'https://e-hentai.org/g/$gid/0123456789/',
        'title': 'Book $gid',
        'category': 'Misc',
        'cover': {'url': 'cover', 'downloadStatus': 0},
        'pageCount': null,
        'rating': 4.5,
        'hasRated': false,
        'publishTime': '2024-01-12 10:00',
        'tags': {
          'artist': [
            {
              'tagData': {'namespace': 'artist', '_key': 'A:B, C'}
            }
          ],
        },
        ...fields,
      }),
    );

GalleryHistoryV2Data _new(int gid, {String? title}) => GalleryHistoryV2Data(
      gid: gid,
      lastReadTime: _time,
      jsonBody: jsonEncode({
        'galleryUrl': 'https://e-hentai.org/g/$gid/0123456789/',
        'title': title ?? 'Book $gid',
        'category': 'Misc',
        'coverUrl': 'cover',
        'pageCount': 0,
        'rating': 4.5,
        'language': '',
        'uploader': '',
        'publishTime': '2024-01-12 10:00',
        'isExpunged': false,
        'tags': ['artist:A:B, C'],
      }),
    );

class _Workers extends IsolateService {
  final worker = StatefulIsolate(autoInit: false);
  final pages = <int>[];
  Future<void> Function()? beforeConversion;

  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async {
    if (message is List<GalleryHistoryData>) {
      pages.add(message.length);
      final hook = beforeConversion;
      beforeConversion = null;
      await hook?.call();
    }
    return worker.isolate(callback, message);
  }
}

class _Log extends LogService {
  bool succeeded = false;

  @override
  void info(Object msg, [bool withStack = false]) {
    if (msg.toString().contains('Migrate gallery history success')) {
      succeeded = true;
    }
  }

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
