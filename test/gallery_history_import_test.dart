import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/date_util.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Writes writes;
  final isolates = _Isolates();
  setUpAll(isolates.worker.init);
  tearDownAll(isolates.worker.dispose);

  Future<void> connect(File file) async {
    writes = _Writes();
    final db = appDb = AppDb.forTesting(NativeDatabase(file).interceptWith(writes));
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();
  }

  Future<File> restoreCopy() async {
    final backup = File('${root.path}/backup.sqlite');
    await appDb.customStatement('VACUUM INTO ?', [backup.path]);
    await connect(await backup.copy('${root.path}/restored.sqlite'));
    expect((await appDb.customSelect('PRAGMA integrity_check').getSingle()).read<String>('integrity_check'), 'ok');
    return backup;
  }

  setUp(() async {
    final previousDb = appDb;
    final previousLog = log;
    final previousIsolates = isolateService;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    root = await Directory.systemTemp.createTemp('jhentai-history-');
    addTearDown(() async {
      appDb = previousDb;
      log = previousLog;
      isolateService = previousIsolates;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
      await root.delete(recursive: true);
    });
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    isolateService = isolates;
    await connect(File('${root.path}/seed.sqlite'));
  });

  for (final (count, sizes) in [
    (0, <int>[]),
    (1, [1]),
    (2000, [2000]),
    (2001, [2000, 1]),
    (10001, [2000, 2000, 2000, 2000, 2000, 1]),
  ]) {
    test('imports $count histories in bounded batches and keeps page and export order', () async {
      final rows = List.generate(count, (i) => _row(i + 1));
      await cloudConfigService.importConfig(_config(rows));
      expect(writes.sizes, sizes);
      expect(await GalleryHistoryDao.selectTotalCount(), count);
      expect(await historyService.getPageCount(), (count / HistoryService.pageSize).ceil());
      final page = await historyService.getByPageIndex(0);
      expect(page.map((model) => model.galleryUrl.gid), rows.reversed.take(HistoryService.pageSize).map((row) => row.gid));
      expect(await historyService.getLatest10000RawHistory(), rows.reversed.take(10000));
    });
  }

  test('a second batch failure on a restored database rolls back updates and inserts, then retries cleanly', () async {
    final existing = _row(1, read: '2026-01-01 00:00:00', fields: {'title': 'Local copy'});
    final unrelated = _row(5000);
    await GalleryHistoryDao.batchReplaceHistory([existing, unrelated]);
    final original = await GalleryHistoryDao.selectAll();
    final backup = await restoreCopy();
    expect(await GalleryHistoryDao.selectAll(), original);

    await appDb.customStatement('''
      CREATE TEMP TRIGGER fail_second BEFORE INSERT ON gallery_history_v2
      WHEN NEW.gid = 2001 AND EXISTS (SELECT 1 FROM gallery_history_v2 WHERE gid = 2000)
      BEGIN SELECT RAISE(ABORT, 'injected second batch failure'); END
    ''');
    final rows = List.generate(2001, (i) => _row(i + 1));
    final file = jsonEncode([_config(rows)]);
    await expectLater(cloudConfigService.importFile(file), throwsA(predicate<Object>((e) => e.toString().contains('injected second batch failure'))));
    expect(writes.sizes, [2000, 1]);
    expect(await GalleryHistoryDao.selectAll(), original);

    await appDb.customStatement('DROP TRIGGER fail_second');
    await cloudConfigService.importFile(file);
    expect(await GalleryHistoryDao.selectAll(), [...rows, unrelated]);
    await connect(await backup.copy('${root.path}/recovered.sqlite'));
    expect(await GalleryHistoryDao.selectAll(), original);
  });

  for (final (effect, action) in [
    ('skips a new row', 'BEFORE INSERT ON gallery_history_v2 WHEN NEW.gid = 1501 BEGIN SELECT RAISE(IGNORE); END'),
    ('ignores the update', 'BEFORE INSERT ON gallery_history_v2 WHEN NEW.gid = 2001 BEGIN SELECT RAISE(IGNORE); END'),
    (
      'rewrites an earlier batch',
      '''
      AFTER UPDATE ON gallery_history_v2 WHEN NEW.gid = 2001
      BEGIN UPDATE gallery_history_v2 SET lastReadTime = '2020-01-01 00:00:00' WHERE gid = 1; END
    '''
    ),
  ]) {
    test('the whole import rolls back if SQLite silently $effect', () async {
      final original = _row(2001, fields: {'title': 'Existing'});
      await GalleryHistoryDao.replaceHistory(original);
      await restoreCopy();
      await appDb.customStatement('CREATE TEMP TRIGGER change_history $action');
      final rows = List.generate(2001, (i) => _row(i + 1));
      await expectLater(cloudConfigService.importConfig(_config(rows)), throwsStateError);
      expect(await GalleryHistoryDao.selectAll(), [original]);
      await appDb.customStatement('DROP TRIGGER change_history');
      await cloudConfigService.importConfig(_config(rows));
      expect(await GalleryHistoryDao.selectAll(), rows);
    });
  }

  test('a locally recorded gallery keeps its v1 fields and original read time on restore', () async {
    final body = _row(12).jsonBody;
    await historyService.record(GalleryHistoryModel.fromJson(jsonDecode(body)));
    final original = (await GalleryHistoryDao.selectAll()).single;
    expect(original.jsonBody, body);
    final config = (await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.history))!;
    await connect(File('${root.path}/clean.sqlite'));
    await cloudConfigService.importConfig(config);
    expect(await GalleryHistoryDao.selectAll(), [original]);
  });

  test('legacy dates, integer ratings and tag spelling survive export, restore and a fresh SQLite connection', () async {
    const times = ['2024-08-12 17:00', '2024-08-12 17:00:00', '2024-08-12 17:00:00.000Z', '2024-08-12 17:00:00.123456Z', '2024-08-12T17:00:00Z'];
    const tags = ['temp:sample', 'artist:Alias, Team', 'group:Part:Two', 'group:Part:Two'];
    final rows = [
      for (final (index, time) in times.indexed)
        _row(index + 1, read: DateTime.utc(2024, 9).toIso8601String(), fields: {'publishTime': time, 'rating': index, 'tags': tags, 'unknown': 'preserved'}),
    ];
    await cloudConfigService.importConfig(_config([_row(1), ...rows]));
    final file = jsonEncode([await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.history)]);
    await connect(File('${root.path}/imported.sqlite'));
    await cloudConfigService.importFile(file);
    await connect(File('${root.path}/imported.sqlite'));
    expect(await GalleryHistoryDao.selectAll(), rows);
    final page = await historyService.getByPageIndex(0);
    expect(page.map((model) => model.publishTime), times.reversed.map((time) => time.replaceFirst('T', ' ')));
    expect(page.map((model) => model.rating), [4.0, 3.0, 2.0, 1.0, 0.0]);
    for (final model in page) {
      expect(model.tags, tags);
      expect(DateUtil.transformUtc2LocalTimeString(model.publishTime), DateUtil.transformUtc2LocalTimeString(times.first));
    }
  });

  test('the last imported gid wins across batches even with an older timestamp and retains the exact v1 JSON', () async {
    final rows = List.generate(2000, (i) => _row(i + 1));
    final last = _row(2000, read: '2020-03-01 00:00:00.000', fields: {
      'galleryUrl': 'https://exhentai.org/g/2000/abcdefghij/?p=1#top',
      'title': 'Earlier copy',
      'pageCount': 0,
      'rating': 4,
      'tags': ['artist:A:B, C'],
      'extra': true,
    });
    await cloudConfigService.importConfig(_config([...rows, last]));
    await cloudConfigService.importConfig(_config([]));
    final page = await historyService.getByPageIndex(19);
    expect(page.last.galleryUrl.isEH, isFalse);
    expect(page.last.title, 'Earlier copy');
    expect(page.last.rating, 4.0);
    expect(page.last.tags, ['artist:A:B, C']);
    final exported = (await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.history))!;
    expect(exported.version, '1.0.0');
    expect(exported.type.code, 5);
    final payload = jsonDecode(exported.config) as List;
    expect(payload, hasLength(2000));
    expect(payload.first, rows[1998].toJson());
    expect(payload.last, last.toJson());
  });

  test('invalid envelopes, fields and identities reject the entire import without overwriting local history', () async {
    final local = _row(1, fields: {'title': 'Keep me'});
    await GalleryHistoryDao.replaceHistory(local);
    final valid = _row(1);
    final wire = valid.toJson();
    for (final invalid in [
      null,
      1,
      {...wire, 'gid': '1'},
      {...wire, 'lastReadTime': 1},
      {...wire, 'jsonBody': {}},
      valid.copyWith(lastReadTime: 'not a date'),
      valid.copyWith(lastReadTime: '2024-02-30 19:30:00'),
      valid.copyWith(jsonBody: '{'),
      valid.copyWith(jsonBody: '[]'),
      valid.copyWith(jsonBody: '{}'),
      valid.copyWith(jsonBody: valid.jsonBody.replaceFirst('3.5', '1e999')),
      _row(0),
      _row(2).copyWith(gid: 1),
      _row(1, fields: {'galleryUrl': 'see https://e-hentai.org/g/1/abcdefghij/'}),
      _row(1, fields: {'galleryUrl': 'https://e-hentai.org/g/1/abcdefghij/extra'}),
      _row(1, fields: {'galleryUrl': null}),
      _row(1, fields: {'title': false}),
      _row(1, fields: {'pageCount': -1}),
      _row(1, fields: {'pageCount': '3'}),
      _row(1, fields: {'isExpunged': 0}),
      _row(1, fields: {'publishTime': 'unknown'}),
      _row(1, fields: {'publishTime': '2024-08-12 17:00 broken'}),
      _row(1, fields: {'publishTime': '2024-08-12 17:67'}),
      _row(1, fields: {'rating': '4.0'}),
      _row(1, fields: {'tags': 'artist:A'}),
      _row(1, fields: {
        'tags': ['artist:A', null]
      }),
      _row(1, fields: {
        'tags': ['no separator']
      }),
      _row(1, fields: {
        'tags': ['artist: ']
      }),
    ]) {
      await expectLater(cloudConfigService.importConfig(_config([_row(3), invalid])), throwsFormatException);
    }
    await expectLater(cloudConfigService.importConfig(_config({'history': []})), throwsFormatException);
    await expectLater(historyService.batchRecord([_row(2), valid.copyWith(jsonBody: 'null')]), throwsFormatException);
    expect(writes.sizes, isEmpty);
    expect(await GalleryHistoryDao.selectAll(), [local]);
  });

  test('the submitted rows are not changed by later edits to the caller list', () async {
    final rows = [_row(1)];
    final pending = historyService.batchRecord(rows);
    rows[0] = _row(2).copyWith(gid: 1);
    await pending;
    expect(await GalleryHistoryDao.selectAll(), [_row(1)]);
  });

  test('a damaged stored row cannot break its neighbors or silently rewrite the original data', () async {
    final rows = [
      _row(1),
      _row(2).copyWith(jsonBody: 'not JSON'),
      _row(3, fields: {'galleryUrl': 'invalid'}),
      _row(1).copyWith(gid: 4),
      _row(5, fields: {'rating': []}),
      _row(6, fields: {
        'tags': [false, 'bad', 'artist:ink']
      }),
      _row(7, fields: {'tags': null}),
      _row(8),
      _row(9, fields: {'publishTime': 'unknown'}),
    ];
    await GalleryHistoryDao.batchReplaceHistory(rows);
    final page = (await historyService.getByPageIndex(0)).map(galleryHistoryModel2Gallery).toList();
    expect(page.map((gallery) => gallery.gid), [8, 7, 6, 1]);
    expect(page[1].tags, isEmpty);
    expect(page[2].tags['artist']!.single.tagData.key, 'ink');
    expect(await GalleryHistoryDao.selectAll(), rows);
  });

  test('partition rejects sizes that cannot advance', () {
    expect(() => <int>[].partition(0), throwsRangeError);
    expect(() => [1].partition(-1), throwsRangeError);
    expect([1, 2, 3].partition(2), [
      [1, 2],
      [3]
    ]);
  });
}

GalleryHistoryV2Data _row(int gid, {String read = '2024-08-12 19:30:00.123456', Map<String, Object?> fields = const {}}) => GalleryHistoryV2Data(
      gid: gid,
      lastReadTime: read,
      jsonBody: jsonEncode({
        'galleryUrl': 'https://e-hentai.org/g/$gid/0123456789/',
        'title': 'Gallery $gid',
        'category': 'Misc',
        'coverUrl': '',
        'pageCount': 2,
        'rating': 3.5,
        'language': 'English',
        'uploader': '',
        'publishTime': '2024-08-12 17:00',
        'isExpunged': false,
        'tags': ['artist:ink'],
        ...fields,
      }),
    );

CloudConfig _config(Object data) => CloudConfig(
      id: 1,
      shareCode: 'sample',
      identificationCode: 'sample',
      type: CloudConfigTypeEnum.history,
      version: '1.0.0',
      config: jsonEncode(data),
      ctime: DateTime.utc(2024),
    );

class _Writes extends QueryInterceptor {
  final sizes = <int>[];

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) {
    sizes.add(statements.arguments.length);
    return executor.runBatched(statements);
  }
}

class _Isolates extends IsolateService {
  final worker = StatefulIsolate(autoInit: false);

  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) => worker.isolate(callback, message);
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void trace(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
