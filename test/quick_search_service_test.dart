import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/jh_spider_parser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File database;
  late LocalConfigService store;
  late QuickSearchService searches;
  late _Queries queries;

  Future<LocalConfigService> connect(File file, [_Queries? counts]) async {
    final executor = NativeDatabase(file);
    final db = AppDb.forTesting(counts == null ? executor : executor.interceptWith(counts));
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();
    return LocalConfigService(db);
  }

  setUp(() async {
    final previousStore = localConfigService;
    final previousSearches = quickSearchService;
    final previousLog = log;
    final previousIsolate = isolateService;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    log = _QuietLog();
    isolateService = _InlineIsolate();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    root = await Directory.systemTemp.createTemp('jhentai-saved-search-');
    addTearDown(() async {
      localConfigService = previousStore;
      quickSearchService = previousSearches;
      log = previousLog;
      isolateService = previousIsolate;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
      await root.delete(recursive: true);
    });
    database = File('${root.path}/db.sqlite');
    queries = _Queries();
    store = localConfigService = await connect(database, queries);
    searches = quickSearchService = QuickSearchService(store);
  });

  test('legacy searches reopen in order and group edits update just one SQLite row', () async {
    final legacy = SearchConfig(keyword: 'atlas', includeCosplay: false, pageAtLeast: 17).toJson()
      ..remove('publishDateOrder')
      ..['futureFilter'] = {'enabled': true};
    final original = jsonEncode({
      'Atlas': legacy,
      'Unsorted': SearchConfig(keyword: 'notes'),
      'Volume': SearchConfig(
        keyword: 'volume',
        publishDateOrder: PublishDateOrder.oldestFirst,
        language: 'chinese',
        tags: [const TagData(namespace: 'artist', key: 'sample')],
      ),
      'Later': SearchConfig(keyword: 'later', searchType: SearchType.favorite, searchFavoriteCategoryIndex: 3),
    });
    await store.write(configKey: ConfigEnum.quickSearch, value: original);

    final reopened = QuickSearchService(await connect(database));
    await reopened.refreshBean();
    expect(reopened.quickSearchEntries.map((entry) => entry.name), ['Atlas', 'Unsorted', 'Volume', 'Later']);
    expect(reopened.quickSearchEntries.every((entry) => entry.group == null), isTrue);
    expect(reopened.quickSearchEntries.first.config.publishDateOrder, PublishDateOrder.newestFirst);

    queries.reset();
    await searches.refreshBean();
    expect(queries.counts, (1, 0));
    queries.reset();
    await searches.applyQuickSearchSnapshot(jsonEncode({'Old copy': SearchConfig(keyword: 'ignored')}), onlyIfMissing: true);
    expect(queries.counts, (1, 0));
    expect(await store.read(configKey: ConfigEnum.quickSearch), original);
    final atlas = searches.quickSearchEntries.first;
    await checkEdit(queries, searches.moveQuickSearchToNewGroup(atlas, '  Reference  '));
    final group = searches.quickSearchGroups.single;
    expect(group.name, 'Reference');
    expect(searches.quickSearchEntries.first.id, atlas.id);
    await checkEdit(queries, searches.moveQuickSearch(searches.quickSearchEntries[2], groupId: group.id));

    final members = searches.quickSearchEntries.where((entry) => entry.group == group).toList();
    await checkEdit(queries, searches.reorderQuickSearches(members, 1, 0));
    expect(searches.quickSearchConfigs.keys, ['Volume', 'Unsorted', 'Atlas', 'Later']);
    expect(searches.quickSearchEntries[2].id, atlas.id);
    await checkEdit(queries, searches.renameQuickSearchGroup(group, 'Archive'));
    final renamedGroup = searches.quickSearchGroups.single;
    expect(renamedGroup, (id: group.id, name: 'Archive'));
    await checkEdit(queries, searches.updateQuickSearch(atlas, name: 'Atlas notes', config: atlas.config));
    expect(searches.quickSearchEntries[2].group, renamedGroup);

    final persisted = (await store.read(configKey: ConfigEnum.quickSearch))!;
    final decoded = jsonDecode(persisted) as Map<String, dynamic>;
    expect(decoded.keys, ['Volume', 'Unsorted', 'Atlas notes', 'Later']);
    expect(Map<String, dynamic>.of(decoded['Atlas notes'])..remove('quickSearchEntry'), legacy);
    expect(_readAsLegacy(persisted).values.map((config) => config.toJson()), searches.quickSearchConfigs.values.map((config) => config.toJson()));
    expect(_readAsLegacy(persisted)['Later']!.searchFavoriteCategoryIndex, 3);

    await reopened.refreshBean();
    expect(reopened.quickSearchEntries[2].id, atlas.id);
    expect(reopened.quickSearchGroups.single, renamedGroup);
    await checkEdit(queries, searches.removeQuickSearchGroup(renamedGroup));
    await reopened.refreshBean();
    expect(reopened.quickSearchGroups, isEmpty);
    expect(reopened.quickSearchConfigs.keys, ['Volume', 'Unsorted', 'Atlas notes', 'Later']);
    expect(reopened.quickSearchEntries.every((entry) => entry.group == null), isTrue);
  });

  test('two SQLite connections reject a move from a stale read after a same-name replacement', () async {
    await searches.addQuickSearch('Atlas', SearchConfig(keyword: 'original'));
    await searches.addQuickSearch('Journal', SearchConfig(keyword: 'journal'));
    await searches.moveQuickSearchToNewGroup(searches.quickSearchEntries.last, 'Reference');
    final first = searches.quickSearchEntries.first;
    final oldGroup = searches.quickSearchGroups.single;
    final other = QuickSearchService(await connect(database));
    await other.refreshBean();
    expect(other.quickSearchEntries.first.id, first.id);

    queries.reset();
    final read = Completer<void>();
    final release = Completer<void>();
    queries.afterRead = () async {
      read.complete();
      await release.future;
    };
    final move = searches.moveQuickSearch(first, groupId: oldGroup.id);
    await read.future;
    try {
      expect(await other.removeQuickSearch(other.quickSearchEntries.first), QuickSearchChange.changed);
      await other.addQuickSearch('Atlas', SearchConfig(keyword: 'replacement'));
    } finally {
      release.complete();
    }
    expect(await move, QuickSearchChange.stale);
    expect(queries.counts, (2, 1)); // The guarded UPDATE matched zero rows.
    final replacement = searches.quickSearchEntries.last;
    expect(replacement.name, first.name);
    expect(replacement.id, isNot(first.id));
    expect(replacement.group, isNull);
    expect(replacement.config.keyword, 'replacement');
    expect(await searches.removeQuickSearch(first), QuickSearchChange.stale);
    expect(await searches.reorderQuickSearches([first, searches.quickSearchEntries.first], 0, 1, withinGroup: false), QuickSearchChange.stale);
    expect(await searches.updateQuickSearch(first, name: 'Renamed', config: first.config), QuickSearchChange.stale);

    final staleTarget = other.quickSearchGroups.single;
    final grouped = other.quickSearchEntries.first;
    await other.removeQuickSearchGroup(staleTarget);
    await other.moveQuickSearchToNewGroup(other.quickSearchEntries.first, staleTarget.name);
    expect(await searches.moveQuickSearch(replacement, groupId: staleTarget.id), QuickSearchChange.stale);
    expect(searches.quickSearchEntries.first.id, grouped.id);
    expect(searches.quickSearchGroups.single.id, isNot(staleTarget.id));
    expect(searches.quickSearchEntries.last.group, isNull);
  });

  test('tag operators survive editing, export and import with the legacy query intact', () async {
    const manual = r'title:"Map Atlas" -group:"hand typed$"';
    const artist = TagData(namespace: 'artist', key: 'river sketch');
    const originalTag = TagData(namespace: 'a', key: 'river sketch', tagName: '河流素描');
    const rawTag = TagData(namespace: '', key: r'tag:"wood cut$"');
    final legacy = SearchConfig(
      keyword: manual,
      tags: const [originalTag, rawTag, artist],
      language: 'english',
      includeManga: false,
      pageAtLeast: 20,
    ).toJson()
      ..remove('publishDateOrder');
    final favorite = SearchConfig(searchType: SearchType.favorite, keyword: 'notes', searchFavoriteCategoryIndex: 3);
    await searches.applyQuickSearchSnapshot(jsonEncode({'Atlas': legacy, 'Folder': favorite}));
    final entry = searches.quickSearchEntries.first;
    expect(entry.config.toQueryParameters(), {
      'f_search': r'title:"Map Atlas" -group:"hand typed$" a:"river sketch$" tag:"wood cut$" artist:"river sketch$" language:"english"',
      'f_cats': 4,
      'f_spf': 20,
    });

    final draft = entry.config.copyWith(publishDateOrder: PublishDateOrder.oldestFirst);
    draft.setSearchTag(artist, SearchTagOperator.exclude);
    draft.setSearchTag(const TagData(namespace: 'group', key: 'paper makers'), SearchTagOperator.anyOf);
    draft.setSearchTag(const TagData(namespace: 'character', key: 'map reader'), SearchTagOperator.anyOf);
    expect(draft.tags!.map((tag) => tag.searchOperator), [
      SearchTagOperator.exclude,
      SearchTagOperator.include,
      SearchTagOperator.anyOf,
      SearchTagOperator.anyOf,
    ]);
    expect(draft.tags!.first.tagName, originalTag.tagName);
    expect(entry.config.tags, const [originalTag, rawTag, artist]);
    const wire = r'title:"Map Atlas" -group:"hand typed$" -a:"river sketch$" tag:"wood cut$" ~group:"paper makers$" ~character:"map reader$"';
    final params = {...entry.config.toQueryParameters(), 'f_search': '$wire language:"english"'};
    expect(draft.toQueryParameters(), params);
    expect(SearchConfig.fromJson(draft.toJson()).isSameQueryAs(draft), isTrue);
    final switched = draft.copyWith()..setSearchTag(artist, SearchTagOperator.include);
    expect(switched.tags!.first.searchOperator, SearchTagOperator.include);
    expect(switched.isSameQueryAs(draft), isFalse);
    expect(draft.tags!.first.searchOperator, SearchTagOperator.exclude);

    await checkEdit(queries, searches.updateQuickSearch(entry, name: entry.name, config: draft));
    final exported = (await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.quickSearch))!;
    final imported = quickSearchService = QuickSearchService(await connect(File('${root.path}/with-operators.sqlite')));
    await cloudConfigService.importFile(jsonEncode([exported]));
    final copy = imported.quickSearchEntries.first.config;
    expect(copy.toQueryParameters(), params);
    expect(copy.publishDateOrder, PublishDateOrder.oldestFirst);
    expect(copy.tags!.first.searchOperator, SearchTagOperator.exclude);
    final reopened = QuickSearchService(await connect(database));
    await reopened.refreshBean();
    expect(reopened.quickSearchEntries.first.config.toQueryParameters(), params);
    expect(imported.quickSearchEntries.last.config.toQueryParameters(), {'f_search': 'notes', 'favcat': 3});

    // Model what an older reader sends after decoding the original TagData fields.
    final flat = jsonDecode(exported.config)['Atlas'] as Map<String, dynamic>;
    final legacyTags = (flat['tags'] as List).map((json) => TagData.fromJson(json)).toList();
    final oldReader = draft.copyWith(tags: legacyTags);
    expect(oldReader.toQueryParameters(), params);
    expect(oldReader.tags!.first.namespace, isEmpty);
  });

  test('a legacy writer can replace an unstamped row with the same contents without reviving stale selections', () async {
    final raw = jsonEncode({'Atlas': SearchConfig(keyword: 'atlas')});
    await store.write(configKey: ConfigEnum.quickSearch, value: raw);
    await searches.refreshBean();
    final earlier = searches.quickSearchEntries.single;
    final otherStore = await connect(database);
    await otherStore.delete(configKey: ConfigEnum.quickSearch);
    await otherStore.write(configKey: ConfigEnum.quickSearch, value: raw);

    expect(await searches.moveQuickSearchToNewGroup(earlier, 'Reference'), QuickSearchChange.stale);
    expect(searches.quickSearchEntries.single.id, isNot(earlier.id));
    expect(searches.quickSearchEntries.single.group, isNull);
    expect(await store.read(configKey: ConfigEnum.quickSearch), raw);
  });

  test('saving edited legacy search text does not revive the old AI switch', () async {
    final original = SearchConfig(keyword: 'title:"Atlas notes')..setAiExclusion(true);
    final snapshot = original.toJson()
      ..['keyword'] = 'Revised atlas'
      ..['futureFilter'] = {'enabled': true};
    await searches.applyQuickSearchSnapshot(jsonEncode({'Atlas': snapshot}));
    final entry = searches.quickSearchEntries.single;
    expect(entry.config.computeFullKeywords(), 'Revised atlas');

    final manual = entry.config.copyWith(keyword: original.computeFullKeywords());
    await checkEdit(queries, searches.updateQuickSearch(entry, name: entry.name, config: manual));
    final stored = searches.quickSearchEntries.single.config;
    expect(stored.computeFullKeywords(), original.computeFullKeywords());
    expect(stored.hasStructuredAiExclusion, isFalse);
    expect(stored.hasHandwrittenAiExclusion, isTrue);
    final saved = (await store.read(configKey: ConfigEnum.quickSearch))!;
    expect(jsonDecode(saved)['Atlas']['futureFilter'], {'enabled': true});
  });

  test('applying file and cloud snapshots restores their complete order, membership and deletions', () async {
    await searches.addQuickSearch('Atlas', SearchConfig(keyword: 'atlas'));
    await searches.addQuickSearch('Notebook', SearchConfig(keyword: 'notebook'));
    await searches.addQuickSearch('Volume', SearchConfig(keyword: 'volume', publishDateOrder: PublishDateOrder.oldestFirst));
    await searches.moveQuickSearchToNewGroup(searches.quickSearchEntries.first, 'Reference');
    final sourceGroup = searches.quickSearchGroups.single;
    await searches.moveQuickSearch(searches.quickSearchEntries.last, groupId: sourceGroup.id);
    final export = (await cloudConfigService.getLocalConfig(CloudConfigTypeEnum.quickSearch))!;
    final backup = await File('${root.path}/config.json').writeAsString(jsonEncode([export]));
    final oldEnvelope = CloudConfig.fromJson((jsonDecode(await backup.readAsString()) as List).single);
    expect(oldEnvelope.version, '1.0.0');
    expect(oldEnvelope.type.code, 2);
    expect(_readAsLegacy(oldEnvelope.config).keys, ['Atlas', 'Notebook', 'Volume']);

    final cleanStore = await connect(File('${root.path}/restored.sqlite'));
    final clean = quickSearchService = QuickSearchService(cleanStore);
    await cloudConfigService.importFile(await backup.readAsString());
    expect(clean.quickSearchConfigs.keys, ['Atlas', 'Notebook', 'Volume']);
    expect(clean.quickSearchGroups.single, sourceGroup);
    expect(await cleanStore.read(configKey: ConfigEnum.quickSearch), export.config);

    quickSearchService = searches;
    final atlas = searches.quickSearchEntries.first;
    final changed = export.toJson()
      ..['config'] = jsonEncode({
        'Volume notes': _readAsLegacy(export.config)['Volume'],
        'Atlas': SearchConfig(keyword: 'new atlas'),
      });
    final legacy = CloudConfig.fromJson(changed);
    queries.reset();
    await cloudConfigService.importConfig(legacy);
    expect(queries.counts, (1, 1));
    expect(searches.quickSearchConfigs.keys, ['Volume notes', 'Atlas']);
    expect(searches.quickSearchEntries.every((entry) => entry.group == null), isTrue);
    expect(searches.quickSearchEntries.first.config.publishDateOrder, PublishDateOrder.oldestFirst);
    expect(searches.quickSearchEntries.last.config.keyword, 'new atlas');
    expect(searches.quickSearchEntries.last.id, isNot(atlas.id));
    expect(await searches.removeQuickSearch(atlas), QuickSearchChange.stale);
    queries.reset();
    await cloudConfigService.importConfig(legacy);
    expect(queries.counts, (1, 0));

    final empty = CloudConfig.fromJson(export.toJson()..['config'] = '{}');
    await cloudConfigService.importFile(jsonEncode([empty]));
    expect(searches.quickSearchEntries, isEmpty);
    expect(await store.read(configKey: ConfigEnum.quickSearch), '{}');
    await cloudConfigService.importConfig(export);
    expect(searches.quickSearchConfigs.keys, ['Atlas', 'Notebook', 'Volume']);
    expect(searches.quickSearchGroups.single, sourceGroup);
    expect(await store.read(configKey: ConfigEnum.quickSearch), export.config);

    for (final invalid in [
      '{"Invalid":null}',
      jsonEncode({
        'Invalid': {
          ...SearchConfig(keyword: 'bad').toJson(),
          'quickSearchEntry': {'id': ''}
        },
      }),
    ]) {
      queries.reset();
      final bad = CloudConfig.fromJson(export.toJson()..['config'] = invalid);
      await expectLater(cloudConfigService.importFile(jsonEncode([bad])), throwsFormatException);
      expect(queries.counts, (1, 0));
      expect(await store.read(configKey: ConfigEnum.quickSearch), export.config);
    }
  });

  test('selected cloud configuration is sent as a version 1 flat-map payload over loopback', () async {
    final previousRequest = jhRequest;
    final previousNetwork = networkSetting;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final transport = _Loopback(server.port);
    addTearDown(() async {
      jhRequest = previousRequest;
      networkSetting = previousNetwork;
      for (final client in transport.clients) {
        client.close(force: true);
      }
      await server.close(force: true);
    });
    final requests = <(String, String)>[];
    Map<String, dynamic>? uploaded;
    var accepted = true;
    server.listen((request) async {
      requests.add((request.method, request.uri.path));
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'POST' && request.uri.path == '/api/config/upload') {
        expect(request.headers.value(HttpHeaders.cookieHeader), isNull);
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
        uploaded = (jsonDecode(await utf8.decoder.bind(request).join()) as Map)['configs'].single;
        request.response.write(jsonEncode({'code': accepted ? 0 : 1, 'message': '', 'data': null}));
      } else if (request.method == 'GET' && request.uri.path == '/api/config/list') {
        request.response.write(jsonEncode({
          'code': 0,
          'message': '',
          'data': {
            'configs': [
              {'id': 12, 'shareCode': 'fixture', 'identificationCode': 'fixture', 'ctime': 0, ...uploaded!},
            ],
          },
        }));
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      networkSetting = NetworkSetting();
      jhRequest = JHRequest();
      await jhRequest.doInitBean();
      expect(await cloudConfigService.uploadLocalConfigs([CloudConfigTypeEnum.quickSearch]), isNull);
      expect(requests, isEmpty);

      await searches.addQuickSearch('Atlas', SearchConfig(keyword: 'atlas'));
      await searches.moveQuickSearchToNewGroup(searches.quickSearchEntries.single, 'Reference');
      expect(await cloudConfigService.uploadLocalConfigs([CloudConfigTypeEnum.quickSearch]), isTrue);
      expect(uploaded!['type'], 2);
      expect(uploaded!['version'], '1.0.0');
      expect(_readAsLegacy(uploaded!['config']).keys, ['Atlas']);
      final downloaded = await jhRequest.requestListConfig(parser: JHResponseParser.listConfigApi2Configs);
      final newStore = await connect(File('${root.path}/cloud-copy.sqlite'));
      quickSearchService = QuickSearchService(newStore);
      await cloudConfigService.importConfig(downloaded.single);
      expect(quickSearchService.quickSearchGroups.single, searches.quickSearchGroups.single);
      expect(quickSearchService.quickSearchEntries.single.config.keyword, 'atlas');

      accepted = false;
      expect(await cloudConfigService.uploadLocalConfigs([CloudConfigTypeEnum.quickSearch]), isFalse);
      expect(requests, [('POST', '/api/config/upload'), ('GET', '/api/config/list'), ('POST', '/api/config/upload')]);
    }, transport);
  });

  test('batch history removes a captured snapshot once and retains searches made during selection', () async {
    final history = SearchHistoryService(store);
    await history.importHistories('["first","repeated","retained"]');
    final selection = history.histories.take(2).toList();
    await history.writeHistory('new');
    await history.writeHistory('repeated');
    queries.reset();
    final removal = history.deleteHistories(selection);
    selection.clear();
    expect(await removal, 1);
    expect(queries.counts, (1, 1));
    expect(jsonDecode(history.toConfigString()), ['repeated', 'new', 'retained']);
    final reopened = SearchHistoryService(await connect(database));
    await reopened.refreshBean();
    expect(jsonDecode(reopened.toConfigString()), ['repeated', 'new', 'retained']);

    final stale = history.histories;
    await reopened.writeHistory('repeated');
    queries.reset();
    expect(await history.deleteHistories(stale), 0);
    expect(queries.counts, (1, 0));
    expect(jsonDecode(history.toConfigString()), ['repeated', 'new', 'retained']);
    await history.clearHistory();
    expect(await store.read(configKey: ConfigEnum.searchHistory), isNull);
    await history.importHistories('[ ]');
    expect(history.histories, isEmpty);
    expect(await store.read(configKey: ConfigEnum.searchHistory), '[ ]');
  });
}

Future<void> checkEdit(_Queries queries, Future<QuickSearchChange> edit) async {
  queries.reset();
  expect(await edit, QuickSearchChange.changed);
  expect(queries.counts, (1, 1));
}

Map<String, SearchConfig> _readAsLegacy(String value) => (jsonDecode(value) as Map<String, dynamic>).map(
      (name, config) => MapEntry(name, SearchConfig.fromJson(config)),
    );

class _Queries extends QueryInterceptor {
  int reads = 0;
  int writes = 0;
  Future<void> Function()? afterRead;

  (int, int) get counts => (reads, writes);

  void reset() {
    reads = 0;
    writes = 0;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final result = await executor.runSelect(statement, args);
    if (statement.contains('local_config')) {
      reads++;
      final pause = afterRead;
      afterRead = null;
      await pause?.call();
    }
    return result;
  }

  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('local_config')) {
      writes++;
    }
    return executor.runUpdate(statement, args);
  }
}

class _Loopback extends HttpOverrides {
  _Loopback(this.port);

  final int port;
  final clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final native = super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
    clients.add(native);
    return _LoopbackClient(native, port);
  }
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.native, this.port);

  final HttpClient native;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect(url.host, 'jhentai.top');
    return native.openUrl(method, Uri.http('127.0.0.1:$port', url.path, url.queryParameters));
  }

  @override
  Duration? get connectionTimeout => native.connectionTimeout;

  @override
  set connectionTimeout(Duration? timeout) => native.connectionTimeout = timeout;

  @override
  Duration get idleTimeout => native.idleTimeout;

  @override
  set idleTimeout(Duration timeout) => native.idleTimeout = timeout;

  @override
  void close({bool force = false}) => native.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
