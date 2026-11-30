import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show Headers;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/search_resume_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FavoriteBrowseSite site;
  late List<(String, Map<String, String>)> requests;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('jhentai-search-resume-');
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldPaths = pathService;
    final oldDb = appDb;
    final oldLog = log;
    final oldIsolate = isolateService;
    final oldHistory = searchHistoryService;
    final oldPreload = preferenceSetting.preloadGalleryCover.value;
    final oldDbWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    log = _QuietLog();
    isolateService = _InlineIsolate();
    searchHistoryService = _InMemoryHistory();
    preferenceSetting.preloadGalleryCover.value = false;
    addTearDown(() async {
      await appDb.close();
      appDb = oldDb;
      pathService = oldPaths;
      log = oldLog;
      isolateService = oldIsolate;
      searchHistoryService = oldHistory;
      preferenceSetting.preloadGalleryCover.value = oldPreload;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldDbWarning;
      debugDefaultTargetPlatformOverride = oldPlatform;
      await root.delete(recursive: true);
    });
    site = await FavoriteBrowseSite.start(allowEx: true);
    requests = [];
    addTearDown(site.close);
  });

  void serve(FutureOr<String> Function(HttpRequest request, Map<String, String> params) handler) {
    site.searchPage = (request) {
      final params = request.uri.queryParameters;
      requests.add((request.requestedUri.host, params));
      return handler(request, params);
    };
  }

  test('legacy quick searches and new SQLite positions are independent and reopen by query, site and order', () async {
    final config = _config();
    final legacy = config.toJson()..remove('publishDateOrder');
    final quickSearches = QuickSearchService()..applyBeanConfig(jsonEncode({'Atlas': legacy}));
    addTearDown(quickSearches.drawerScrollController.dispose);
    final savedSearch = quickSearches.quickSearchConfigs['Atlas']!;
    expect(savedSearch.publishDateOrder, PublishDateOrder.newestFirst);

    final first = _position(config: savedSearch);
    await searchResumeService.savePosition(first);
    final watch = StreamIterator(searchResumeService.watchPositions());
    addTearDown(watch.cancel);
    expect(await watch.moveNext(), isTrue);
    expect(watch.current.single.gallery.gid, 850);
    final updated = _position(config: config.copyWith(keyword: '  atlas'), gid: 849);
    await searchResumeService.savePosition(updated);
    expect(await watch.moveNext(), isTrue);
    expect(watch.current.single.gallery.gid, 849);
    await watch.cancel();

    final reverse = config.copyWith(publishDateOrder: PublishDateOrder.oldestFirst);
    final different = config.copyWith(pageAtMost: 81);
    await searchResumeService.savePosition(_position(config: reverse));
    await searchResumeService.savePosition(_position(config: config, site: SearchResumeSite.ex));
    await searchResumeService.savePosition(_position(config: different));
    final serialized = jsonEncode(quickSearches.quickSearchConfigs);
    const history = '["atlas"]';
    await localConfigService.write(configKey: ConfigEnum.quickSearch, value: serialized);
    await localConfigService.write(configKey: ConfigEnum.searchHistory, value: history);
    await localConfigService.write(configKey: ConfigEnum.searchResumePosition, subConfigKey: 'damaged', value: 'invalid json');

    await appDb.close();
    appDb = AppDb();
    final reopened = SearchResumeService(appDb);
    expect((await reopened.listPositions()).map((row) => row.id).toSet(), hasLength(4));
    final selected = (await reopened.positionFor(savedSearch))!;
    expect(selected.gallery.gid, 849);
    expect(await reopened.removePosition(first), isFalse);
    expect((await reopened.positionFor(savedSearch))!.gallery.gid, 849);
    expect((await reopened.positionFor(reverse))!.config.publishDateOrder, PublishDateOrder.oldestFirst);
    expect((await reopened.positionFor(different))!.config.pageAtMost, 81);
    expect((await reopened.positionFor(config, site: SearchResumeSite.ex))!.gallery.isEH, isFalse);
    expect(await reopened.positionFor(config.copyWith(keyword: 'atlas sequel')), isNull);
    expect(await reopened.removePosition(selected), isTrue);
    expect(await reopened.removePosition(selected), isFalse);
    expect(await reopened.positionFor(savedSearch), isNull);
    expect(await reopened.listPositions(), hasLength(3));
    expect(await localConfigService.read(configKey: ConfigEnum.quickSearch), serialized);
    expect(await localConfigService.read(configKey: ConfigEnum.searchHistory), history);
    expect(requests, isEmpty);
  });

  test('wide save and narrow restore replay the actual appended page with the submitted filters and site', () async {
    final config = _config();
    final params = config.toQueryParameters().map((key, value) => MapEntry(key, '$value'));
    serve((_, query) => switch ((query['prev'], query['next'])) {
          (null, null) => _html([900, 899], day: '2024-05-14', next: '850-1', last: '42-17'),
          (null, '850-1') => _html([850, 849], prev: '900-5', next: '800-2'),
          ('900-5', null) => _html([900, 899], day: '2024-05-14', next: '850-1'),
          (null, '800-2') => _html([800, 799], day: '2024-05-10', prev: '850-1'),
          _ => throw StateError('Unexpected search cursor'),
        });

    final wide = await _wide(config);
    final writesBeforeBrowsing = await _sqliteChanges();
    await wide.handleClearAndRefresh();
    await wide.loadMore();
    expect(await _sqliteChanges(), writesBeforeBrowsing);
    expect(wide.state.galleries.map((gallery) => gallery.gid), [900, 899, 850, 849]);
    expect(await searchResumeService.listPositions(), isEmpty);
    expect(requests.map((entry) => entry.$1), everyElement('e-hentai.org'));
    expect(requests.map((entry) => entry.$2), [
      params,
      {...params, 'next': '850-1'},
    ]);
    final gallery = wide.state.galleries.last;
    expect(await wide.saveSearchResumePosition(gallery.copyWith()), isNull);
    wide.setDraft('unsubmitted');
    ehSetting.site.value = 'EX';
    final saved = (await wide.saveSearchResumePosition(gallery))!;
    expect(saved.site, SearchResumeSite.eh);
    expect(saved.config.toQueryParameters(), config.toQueryParameters());
    expect(saved.gallery.token, gallery.token);
    expect(saved.request.nextGid, '850-1');

    final narrow = await _narrow();
    await narrow.restoreSearchResumePosition(saved);
    final result = narrow.searchResumeResult.value!;
    expect(result.outcome, SearchResumeOutcome.found);
    expect(result.gallery, same(narrow.state.galleries.last));
    expect(narrow.state.prevGid, '900-5');
    expect(narrow.state.nextGid, '800-2');

    narrow.state.searchConfig.keyword = 'unsubmitted narrow draft';
    await narrow.loadBefore();
    await narrow.loadMore();
    expect(narrow.state.firstGalleryIndex, -2);
    expect(narrow.state.galleries.map((gallery) => gallery.gid), [900, 899, 850, 849, 800, 799]);
    expect((await narrow.saveSearchResumePosition(narrow.state.galleries.first))!.request.prevGid, '900-5');
    expect((await narrow.saveSearchResumePosition(result.gallery!))!.request.nextGid, '850-1');
    expect((await searchResumeService.listPositions()).single.config.keyword, 'atlas');
    expect(requests.map((entry) => entry.$1), everyElement('e-hentai.org'));
    expect(requests.map((entry) => entry.$2), [
      params,
      {...params, 'next': '850-1'},
      {...params, 'next': '850-1'},
      {...params, 'prev': '900-5'},
      {...params, 'next': '800-2'},
    ]);
    final row = (await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.searchResumePosition)).single.value;
    expect(jsonDecode(row), containsPair('token', 'fixture001'));
    expect(jsonDecode(row), containsPair('next', '850-1'));
    for (final value in ['https://', 'ipb_pass_hash', 'synthetic-fixture-hash', 'Synthetic 849']) {
      expect(row, isNot(contains(value)));
    }
  });

  test('oldest-first restore keeps EX and reverses site pages without reopening the first page', () async {
    final config = _config().copyWith(publishDateOrder: PublishDateOrder.oldestFirst);
    ehSetting.site.value = 'EX';
    serve((_, params) => switch ((params['prev'], params['next'])) {
          (null, null) => _html([900, 899], next: '850-1', last: '42-17'),
          ('42-17', null) => _html([800, 799], prev: '810-2'),
          ('810-2', null) => _html([850, 849], prev: '860-3', next: '840-1'),
          (null, '840-1') => _html([800, 799], prev: '810-2'),
          _ => throw StateError('Unexpected search cursor'),
        });
    final narrow = await _narrow();
    narrow.state.searchConfig = config;
    final writesBeforeBrowsing = await _sqliteChanges();
    await narrow.handleClearAndRefresh();
    await narrow.loadMore();
    expect(await _sqliteChanges(), writesBeforeBrowsing);
    expect(narrow.state.galleries.map((gallery) => gallery.gid), [799, 800, 849, 850]);
    final saved = (await narrow.saveSearchResumePosition(narrow.state.galleries[2]))!;
    expect(saved.request.prevGid, '810-2');
    final last = (await narrow.saveSearchResumePosition(narrow.state.galleries.first))!;
    expect(last.request.prevGid, '42-17');

    ehSetting.site.value = 'EH';
    final wide = await _wide(SearchConfig());
    await wide.restoreSearchResumePosition(saved);
    expect(wide.state.galleries.map((gallery) => gallery.gid), [849, 850]);
    expect(wide.searchResumeResult.value!.gallery, same(wide.state.galleries.first));
    expect((wide.state.prevGid, wide.state.nextGid), ('840-1', '860-3'));
    await wide.loadBefore();
    expect(wide.state.galleries.map((gallery) => gallery.gid), [799, 800, 849, 850]);
    expect(requests.map((entry) => (entry.$1, entry.$2['prev'], entry.$2['next'])), [
      ('exhentai.org', null, null),
      ('exhentai.org', '42-17', null),
      ('exhentai.org', '810-2', null),
      ('exhentai.org', '810-2', null),
      ('exhentai.org', null, '840-1'),
    ]);
  });

  test('expired cursors use a bounded date seek, and a missing target keeps the original query', () async {
    final config = _config();
    final saved = _position(config: config);
    var available = true;
    serve((request, params) {
      if (params.containsKey('next')) {
        request.response.statusCode = HttpStatus.gone;
        return 'Expired cursor';
      }
      if (params.containsKey('seek')) {
        return available ? _html([851, 850, 849]) : _html([]);
      }
      return _html([900], day: '2024-05-14', next: '900-1');
    });

    final narrow = await _narrow();
    await narrow.restoreSearchResumePosition(saved);
    expect(narrow.searchResumeResult.value!.outcome, SearchResumeOutcome.found);
    expect(narrow.searchResumeResult.value!.gallery!.gid, 850);
    expect(requests.map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12')]);

    available = false;
    await narrow.retrySearchResume();
    expect(narrow.searchResumeResult.value, (outcome: SearchResumeOutcome.queryStart, gallery: null));
    expect(narrow.state.searchConfig.toQueryParameters(), config.toQueryParameters());
    expect(narrow.state.galleries.single.gid, 900);
    expect(requests.skip(2).map((entry) => (entry.$2['next'], entry.$2['seek'])), [
      ('850-1', null),
      (null, '2024-05-12'),
      (null, null),
    ]);
    expect(await searchResumeService.listPositions(), isEmpty);
  });

  test('oldest-first date fallback reuses the query start and keeps the restored order', () async {
    final saved = _position(config: _config().copyWith(publishDateOrder: PublishDateOrder.oldestFirst), site: SearchResumeSite.ex);
    serve((request, params) {
      if (params['next'] == '850-1') {
        request.response.statusCode = HttpStatus.gone;
        return 'Expired cursor';
      }
      if (params['seek'] != null) {
        expect(params['prev'], '42-17');
        return _html([]);
      }
      if (params['prev'] == '42-17') {
        return _html([800, 799], day: '2024-05-10', prev: '810-2');
      }
      return _html([900], day: '2024-05-14', next: '900-1', last: '42-17');
    });

    final narrow = await _narrow();
    await narrow.restoreSearchResumePosition(saved);
    expect(narrow.searchResumeResult.value, (outcome: SearchResumeOutcome.queryStart, gallery: null));
    expect(narrow.state.searchConfig.publishDateOrder, PublishDateOrder.oldestFirst);
    expect(narrow.state.galleries.map((gallery) => gallery.gid), [799, 800]);
    expect(requests.map((entry) => (entry.$1, entry.$2['prev'], entry.$2['next'], entry.$2['seek'])), [
      ('exhentai.org', null, '850-1', null),
      ('exhentai.org', null, null, null),
      ('exhentai.org', '42-17', null, '2024-05-12'),
      ('exhentai.org', '42-17', null, null),
    ]);
  });

  test('a different token is not a match, and an inaccessible saved site can be retried', () async {
    final saved = _position(site: SearchResumeSite.ex);
    var attemptNumber = 0;
    serve((request, params) {
      expect(params['next'], '850-1');
      switch (attemptNumber++) {
        case 0:
          return '<form name="ipb_login_form"><input type="password"></form>';
        case 1:
          request.response.statusCode = HttpStatus.serviceUnavailable;
          return 'Temporarily unavailable';
        default:
          return _html([850, 849], tokenFor: (gid) => gid == 850 ? 'changed001' : 'fixture001');
      }
    });

    final wide = await _wide(SearchConfig());
    await wide.restoreSearchResumePosition(saved);
    expect(wide.searchResumeResult.value, (outcome: SearchResumeOutcome.unavailable, gallery: null));
    expect(wide.state.loadingState, LoadingState.error);
    expect(wide.state.searchConfig.toQueryParameters(), saved.config.toQueryParameters());
    expect(wide.state.galleries, isEmpty);

    await wide.loadMore();
    expect(wide.searchResumeResult.value, (outcome: SearchResumeOutcome.unavailable, gallery: null));
    await wide.loadMore();
    expect(wide.searchResumeResult.value!.outcome, SearchResumeOutcome.nearby);
    expect(wide.searchResumeResult.value!.gallery!.gid, 849);
    expect(requests.map((entry) => entry.$1), ['exhentai.org', 'exhentai.org', 'exhentai.org']);
  });

  test('a late response belongs to its tab and cannot replace a newer query in that tab', () async {
    final old = _position();
    final started = Completer<void>();
    final firstResponse = Completer<String>();
    final startedAgain = Completer<void>();
    final secondResponse = Completer<String>();
    var attempts = 0;
    serve((_, params) {
      if (params['next'] != null) {
        if (attempts++ == 0) {
          started.complete();
          return firstResponse.future;
        }
        startedAgain.complete();
        return secondResponse.future;
      }
      return _html([params['f_search'] == 'paper' ? 700 : 600]);
    });

    final tabs = DesktopSearchPageLogic();
    addTearDown(tabs.onDelete);
    final normal = tabs.currentTabLogic;
    await normal.onInit();
    await normal.initialQueryReady;
    await normal.searchFromLink(config: SearchConfig(keyword: 'paper'));
    tabs.addNewTab(rewriteSearchConfig: old.config, loadImmediately: false);
    final resumed = tabs.currentTabLogic;
    await resumed.onInit();
    await resumed.initialQueryReady;

    final first = resumed.restoreSearchResumePosition(old);
    await started.future;
    tabs.handleTapTab(0);
    firstResponse.complete(_html([850]));
    await first;
    expect(tabs.currentTabLogic, same(normal));
    expect(normal.state.galleries.single.gid, 700);
    expect(normal.searchResumeResult.value, isNull);
    expect(resumed.searchResumeResult.value!.outcome, SearchResumeOutcome.found);

    tabs.handleTapTab(1);
    final second = resumed.retrySearchResume();
    await startedAgain.future;
    final replacement = resumed.searchFromLink(config: SearchConfig(keyword: 'maps'));
    await Future<void>.delayed(Duration.zero);
    secondResponse.complete(_html([850]));
    await Future.wait([second, replacement]);
    expect(resumed.state.galleries.single.gid, 600);
    expect(resumed.searchResumeResult.value, isNull);
    expect(await searchResumeService.listPositions(), isEmpty);
  });
}

Future<int> _sqliteChanges() async {
  final row = await appDb.customSelect('SELECT total_changes() AS changes').getSingle();
  return row.read<int>('changes');
}

SearchConfig _config() => SearchConfig(
      keyword: 'atlas',
      tags: [const TagData(namespace: 'artist', key: 'sample ink')],
      language: 'english',
      includeManga: false,
      onlyShowGalleriesWithTorrents: true,
      disableFilterForLanguage: true,
      pageAtLeast: 12,
      pageAtMost: 80,
      minimumRating: 4,
    );

SearchResumePosition _position({SearchConfig? config, SearchResumeSite site = SearchResumeSite.eh, int gid = 850}) {
  final gallery = EHSpiderParser.galleryPage2GalleryPageInfo(Headers(), _html([gid])).galleries.single;
  return SearchResumePosition.capture(
    config: config ?? _config(),
    site: site,
    target: gallery,
    request: (prevGid: null, nextGid: '850-1', seek: null),
  );
}

String _html(List<int> gids, {String day = '2024-05-12', String? prev, String? next, String? last, String Function(int)? tokenFor}) {
  final html = favoritePageHtml(
    [for (final gid in gids) (gid, 'Synthetic $gid', 'Non-H')],
    prev: prev,
    next: next,
    tokenAt: tokenFor == null ? null : (index) => tokenFor(gids[index]),
  ).replaceAll('/favorites.php?', '/?').replaceAll('2024-05-12', day);
  final links = next == null ? html : html.replaceFirst('?next=$next"', '?next=$next&amp;ipb_pass_hash=synthetic-fixture-hash"');
  final nav = last == null ? '' : '<a id="ulast" href="/?prev=$last&amp;ipb_pass_hash=synthetic-fixture-hash">Last</a>';
  return '$links$nav';
}

Future<DesktopSearchPageTabLogic> _wide(SearchConfig config) async {
  final logic = DesktopSearchPageTabLogic(NewSearchArgument(rewriteSearchConfig: config), false);
  addTearDown(logic.onDelete);
  await logic.onInit();
  await logic.initialQueryReady;
  return logic;
}

Future<SearchPageMobileV2Logic> _narrow() async {
  final logic = SearchPageMobileV2Logic();
  addTearDown(logic.onDelete);
  await logic.onInit();
  return logic;
}

class _InlineIsolate extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _InMemoryHistory extends SearchHistoryService {
  @override
  Future<void> writeHistory(String searchHistory) async {}
}

class _QuietLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
