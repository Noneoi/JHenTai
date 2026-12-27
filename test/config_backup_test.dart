import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/block_rule_dao.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';

typedef _Type = CloudConfigTypeEnum;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File backup;
  late File saved;
  late String original;

  Future<void> connect(File file) async {
    final db = appDb = AppDb.forTesting(NativeDatabase(file));
    addTearDown(db.close);
    localConfigService = LocalConfigService(db);
    quickSearchService = QuickSearchService(localConfigService);
    searchHistoryService = SearchHistoryService(localConfigService);
    expect((await db.customSelect('PRAGMA integrity_check').getSingle()).read<String>('integrity_check'), 'ok');
  }

  Future<List<Object>> snapshot() async => [
        await appDb.select(appDb.localConfig).get(),
        await GalleryHistoryDao.selectAll(),
        await BlockRuleDao.selectBlockRules(),
      ];

  setUp(() async {
    final (database, store, searches, history, isolate, logger) = (appDb, localConfigService, quickSearchService, searchHistoryService, isolateService, log);
    final warning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    root = await Directory.systemTemp.createTemp('jhentai-backup-');
    addTearDown(() async {
      appDb = database;
      localConfigService = store;
      quickSearchService = searches;
      searchHistoryService = history;
      isolateService = isolate;
      log = logger;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warning;
      await root.delete(recursive: true);
    });
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _QuietLog();
    isolateService = _InlineIsolate();
    await connect(File('${root.path}/seed.sqlite'));
    await localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: 'fixture/path', value: '3');
    await localConfigService.write(configKey: ConfigEnum.quickSearch, value: jsonEncode({'Original': SearchConfig(keyword: 'ink')}));
    await localConfigService.write(configKey: ConfigEnum.searchHistory, value: '["one","two"]');
    await GalleryHistoryDao.replaceHistory(_history);
    await BlockRuleDao.insertBlockRule(BlockRuleCompanion.insert(groupId: 'keep', target: 0, attribute: 30, pattern: 0, expression: '2'));
    final seed = await snapshot();
    backup = File('${root.path}/backup.sqlite');
    await appDb.customStatement('VACUUM INTO ?', [backup.path]);
    await connect(await backup.copy('${root.path}/restored.sqlite'));
    expect(await snapshot(), seed);
    original = (await cloudConfigService.exportFile(_Type.values))!;
    saved = await File('${root.path}/original.json').writeAsString(original, flush: true);
    expect(await saved.readAsString(), original);
  });

  test('a restored SQLite copy exports all five v1 sections and imports them into a fresh database', () async {
    final sections = (jsonDecode(original) as List).map((item) => CloudConfig.fromJson(item)).toList();
    expect(sections.map((item) => item.type), _Type.values);
    expect(sections.map((item) => item.version), everyElement('1.0.0'));
    final before = await snapshot();
    await connect(File('${root.path}/fresh.sqlite'));
    await cloudConfigService.importFile(await saved.readAsString());
    expect(await GalleryHistoryDao.selectAll(), [_history]);
    expect(await BlockRuleDao.selectBlockRules(), before.last);
    expect(await localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: 'fixture/path'), '3');
    expect(quickSearchService.quickSearchConfigs['Original']!.keyword, 'ink');
    expect(searchHistoryService.toConfigString(), '["one","two"]');
    await connect(await backup.copy('${root.path}/reopened.sqlite'));
    expect(await snapshot(), before);
    expect(await saved.readAsString(), original);
  });

  test('a malformed section at the end cannot change any preceding category, cache or notification', () async {
    final before = await snapshot();
    await quickSearchService.refreshBean();
    await searchHistoryService.refreshBean();
    final changes = <Map<String, String?>>[];
    final listener = localConfigService.readIndexChanges.listen(changes.add);
    addTearDown(listener.cancel);
    final progress = LocalConfig(configKey: ConfigEnum.readIndexRecord, subConfigKey: 'fixture/path', value: '6', utime: 'legacy');
    final valid = [
      _config(_Type.readIndexRecord, [progress]),
      _config(_Type.quickSearch, {'Incoming': SearchConfig(keyword: 'new')}),
      _config(_Type.searchHistory, ['new']),
      _config(_Type.blockRules, [_rule('new', 'ink')]),
      _config(_Type.history, [_history.copyWith(lastReadTime: '2026-01-01 00:00:00')]),
    ];
    for (final bad in [
      _config(_Type.history, [_history, _history.copyWith(gid: 3)]),
      _config(_Type.history, [_history, _history.copyWith(jsonBody: '{')]),
      _config(_Type.blockRules, [_rule('new', 'valid'), _rule('new', '[', pattern: 70)]),
      _config(_Type.blockRules, [
        _rule('new', 'valid'),
        {..._rule('new', 'mixed'), 'target': 1, 'attribute': 100}
      ]),
      _config(_Type.quickSearch, {
        'Broken': {
          ...SearchConfig().toJson(),
          'quickSearchEntry': {'id': ''}
        }
      }),
      _config(_Type.searchHistory, ['valid', null]),
      _config(_Type.readIndexRecord, [
        progress,
        {...progress.toJson(), 'value': 'invalid'}
      ]),
      _config(_Type.readIndexRecord, [
        {...progress.toJson(), 'configKey': ConfigEnum.favoriteCooldown.key}
      ]),
    ]) {
      final file = jsonEncode([...valid.where((config) => config.type != bad.type), bad]);
      await expectLater(cloudConfigService.importFile(file), _invalid(bad.type));
      expect(await snapshot(), before);
      expect(quickSearchService.quickSearchConfigs.keys, ['Original']);
      expect(searchHistoryService.toConfigString(), '["one","two"]');
      expect(changes, isEmpty);
    }
  });

  test('empty or incomplete envelopes fail without publishing a partial configuration', () async {
    final before = await snapshot();
    final replace = _config(_Type.searchHistory, ['new']);
    for (final contents in [
      '{',
      '{}',
      'null',
      '[]',
      jsonEncode([replace, null]),
      jsonEncode([
        replace,
        {...replace.toJson(), 'ctime': 'not an integer'}
      ]),
      jsonEncode([
        replace,
        {...replace.toJson(), 'type': 900}
      ]),
      jsonEncode([
        replace,
        {...replace.toJson(), 'version': ''}
      ]),
    ]) {
      await expectLater(cloudConfigService.importFile(contents), throwsFormatException);
      expect(await snapshot(), before);
    }
  });

  test('missing values produce no file and explicitly empty history and rule lists restore as no-ops', () async {
    final before = await snapshot();
    await connect(File('${root.path}/empty.sqlite'));
    expect(await cloudConfigService.exportFile([]), isNull);
    expect(await cloudConfigService.exportFile([_Type.readIndexRecord, _Type.quickSearch, _Type.searchHistory]), isNull);
    expect(await cloudConfigService.exportFile(_Type.values), isNull);
    await localConfigService.write(configKey: ConfigEnum.searchHistory, value: '[]');
    final emptySearch = await cloudConfigService.exportFile(_Type.values);
    await connect(await backup.copy('${root.path}/again.sqlite'));
    await cloudConfigService.importFile(jsonEncode([_config(_Type.history, []), _config(_Type.blockRules, [])]));
    expect(await snapshot(), before);
    await cloudConfigService.importFile(emptySearch!);
    expect(await localConfigService.read(configKey: ConfigEnum.searchHistory), '[]');
  });

  for (final (section, key, value) in [
    (_Type.readIndexRecord, ConfigEnum.readIndexRecord, 'not an index'),
    (_Type.quickSearch, ConfigEnum.quickSearch, '{"invalid":null}'),
    (_Type.searchHistory, ConfigEnum.searchHistory, '["valid",null]'),
  ]) {
    test('an invalid ${section.name} snapshot blocks the combined export without modifying the stored value', () async {
      await localConfigService.write(configKey: key, subConfigKey: key == ConfigEnum.readIndexRecord ? 'fixture/path' : '', value: value);
      final before = await snapshot();
      await expectLater(cloudConfigService.exportFile(_Type.values), _invalid(section));
      expect(await snapshot(), before);
    });
  }

  test('an unreadable history row or a damaged tag cannot be silently omitted or exported', () async {
    final neighbor = _history.copyWith(gid: 3, jsonBody: _history.jsonBody.replaceFirst('/g/2/', '/g/3/'));
    await GalleryHistoryDao.replaceHistory(neighbor);
    for (final bad in [
      _history.copyWith(jsonBody: 'broken'),
      _history.copyWith(
          jsonBody: jsonEncode({
        ...jsonDecode(_history.jsonBody) as Map,
        'tags': ['artist:ink', null]
      })),
    ]) {
      await GalleryHistoryDao.replaceHistory(bad);
      final before = await snapshot();
      await expectLater(cloudConfigService.getLocalConfig(_Type.history), throwsFormatException);
      await expectLater(cloudConfigService.exportFile(_Type.values), _invalid(_Type.history));
      expect(await historyService.getLatest10000RawHistory(), [neighbor, bad]);
      expect(await snapshot(), before);
      expect(await saved.readAsString(), original);
    }
  });

  for (final (label, attribute, pattern, expression) in [('unreadable code', 999, 0, 'x'), ('invalid regular expression', 0, 70, '[')]) {
    test('backup rejects a block group with an $label and retains every original condition', () async {
      await BlockRuleDao.insertBlockRule(BlockRuleCompanion.insert(groupId: 'keep', target: 0, attribute: attribute, pattern: pattern, expression: expression));
      final before = await snapshot();
      await expectLater(cloudConfigService.getLocalConfig(_Type.blockRules), throwsFormatException);
      await expectLater(cloudConfigService.exportFile(_Type.values), _invalid(_Type.blockRules));
      expect(await snapshot(), before);
      expect(await saved.readAsString(), original);
    });
  }

  for (final (effect, trigger) in [
    ('ignored condition', "BEFORE INSERT ON block_rule WHEN NEW.expression = 'tail' BEGIN SELECT RAISE(IGNORE); END"),
    (
      'rewritten condition',
      "AFTER INSERT ON block_rule WHEN NEW.expression = 'tail' BEGIN UPDATE block_rule SET expression = 'changed' WHERE expression = 'head'; END"
    ),
    (
      'changed local group',
      "AFTER INSERT ON block_rule WHEN NEW.expression = 'tail' BEGIN UPDATE block_rule SET expression = 'changed' WHERE group_id = 'keep'; END"
    ),
  ]) {
    test('rule import detects a silently $effect, rolls back the group and allows retry', () async {
      final before = await snapshot();
      final file = jsonEncode([
        _config(_Type.blockRules, [_rule('keep', 'ignored'), _rule('new', 'head'), _rule('new', 'tail')])
      ]);
      await appDb.customStatement('CREATE TEMP TRIGGER change_rule $trigger');
      await expectLater(cloudConfigService.importFile(file), throwsStateError);
      expect(await snapshot(), before);
      await appDb.customStatement('DROP TRIGGER change_rule');
      await cloudConfigService.importFile(file);
      await cloudConfigService.importFile(file);
      final rows = await BlockRuleDao.selectBlockRules();
      expect(rows.map((row) => row.expression), ['2', 'head', 'tail']);
      expect(rows.map((row) => row.id).toSet(), hasLength(3));
    });
  }

  test('a later storage failure reports committed sections and stops before the next one', () async {
    await appDb.customStatement('''
      CREATE TEMP TRIGGER refuse_history BEFORE INSERT ON gallery_history_v2
      BEGIN SELECT RAISE(ABORT, 'history unavailable'); END
    ''');
    final file = jsonEncode([
      _config(_Type.searchHistory, ['new']),
      _config(_Type.history, [_history.copyWith(lastReadTime: '2026-01-01 00:00:00')]),
      _config(_Type.blockRules, [_rule('new', 'later')]),
    ]);
    await expectLater(
        cloudConfigService.importFile(file),
        throwsA(isA<PartialConfigImport>()
            .having((e) => e.completed, 'committed', [_Type.searchHistory])
            .having((e) => e.failed, 'failed', _Type.history)
            .having((e) => e.cause.toString(), 'cause', contains('history unavailable'))));
    expect(await localConfigService.read(configKey: ConfigEnum.searchHistory), '["new"]');
    expect(searchHistoryService.toConfigString(), '["new"]');
    expect(await GalleryHistoryDao.selectAll(), [_history]);
    expect((await BlockRuleDao.selectBlockRules()).map((row) => row.groupId), ['keep']);
  });
}

Matcher _invalid(_Type type) => throwsA(isA<InvalidBackupData>().having((e) => e.type, 'section', type));

CloudConfig _config(_Type type, Object value) => CloudConfig(
      id: -1,
      shareCode: 'local',
      identificationCode: 'local',
      type: type,
      version: '1.0.0',
      config: jsonEncode(value),
      ctime: DateTime.utc(2026),
    );

Map<String, Object> _rule(String group, String expression, {int pattern = 0}) =>
    {'id': 1, 'groupId': group, 'target': 0, 'attribute': 20, 'pattern': pattern, 'expression': expression};

final _history = GalleryHistoryV2Data(
  gid: 2,
  lastReadTime: '2024-09-12 12:00:00.000',
  jsonBody: jsonEncode({
    'galleryUrl': 'https://e-hentai.org/g/2/0123456789/',
    'title': '書架',
    'category': 'Misc',
    'coverUrl': '',
    'pageCount': 7,
    'rating': 3,
    'language': 'English',
    'uploader': '',
    'publishTime': '2024-08-12 17:00',
    'isExpunged': false,
    'tags': ['artist:A:B, C'],
    'legacy': true,
  }),
);

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
