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
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/search_resume_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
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

  test('leaving a tab ends its recovery and an explicit retry cannot replace a newer query', () async {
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
    firstResponse.complete(_html([]));
    await first;
    expect(tabs.currentTabLogic, same(normal));
    expect(normal.state.galleries.single.gid, 700);
    expect(normal.searchResumeResult.value, isNull);
    expect(resumed.searchResumeResult.value, isNull);
    expect(resumed.state.galleries, isEmpty);
    expect(requests.where((entry) => entry.$2['f_search']!.contains('atlas')), hasLength(1));

    tabs.handleTapTab(1);
    await resumed.retrySearchResume();
    expect(attempts, 1);
    final second = resumed.restoreSearchResumePosition(old);
    await startedAgain.future;
    final replacement = resumed.searchFromLink(config: SearchConfig(keyword: 'maps'));
    await Future<void>.delayed(Duration.zero);
    secondResponse.complete(_html([850]));
    await Future.wait([second, replacement]);
    expect(resumed.state.galleries.single.gid, 600);
    expect(resumed.searchResumeResult.value, isNull);
    expect(await searchResumeService.listPositions(), isEmpty);
  });

  const warning = 'You are opening pages too fast, thus placing a heavy load on the server.';
  const fatal = 'Page load has been aborted due to a fatal error';
  for (final (name, status, body) in [
    ('a login form', HttpStatus.ok, '<form name="ipb_login_form"><input type="password"></form>'),
    ('a wrapped request warning', HttpStatus.ok, '<html><p>$warning</p></html>'),
    ('a formatted request warning', HttpStatus.ok, '<p>You are opening <strong>pages</strong> too fast.<br>Try again in 40 seconds.</p>'),
    ('a wrapped ban', HttpStatus.ok, '<p>Your IP address has been temporarily banned.<br>Please try again in 40 seconds.</p>'),
    ('a fatal response', HttpStatus.ok, '<p>$fatal</p>'),
    ('an unknown error in an empty listing', HttpStatus.ok, '${_html([])}<p>The request could not be processed.</p>'),
    ('an unknown client error', HttpStatus.badRequest, '<p>Malformed request</p>'),
    ('an unrelated gone response', HttpStatus.gone, '<p>The service was shut down.</p>'),
    ('a gone response with a login form', HttpStatus.gone, '<form><input type="password"></form>'),
  ]) {
    test('a saved cursor stops after $name', () async {
      serve((request, query) {
        if (query['next'] == '850-1') {
          request.response.statusCode = status;
          return body;
        }
        return _html([850]);
      });
      final logic = await _narrow();
      await logic.restoreSearchResumePosition(_position());
      expect(logic.searchResumeResult.value?.outcome, SearchResumeOutcome.unavailable);
      expect(logic.state.galleries, isEmpty);
      expect(requests.map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null)]);
      if (name == 'a formatted request warning') {
        expect(logic.searchResumeRetryAfter, isNotNull);
      }
    });
  }

  test('an actual empty listing allows a date seek and warning text in gallery titles stays visible', () async {
    serve((_, query) => query['next'] != null
        ? '<div class="itg"><p>No hits found</p></div>'
        : _html([850, 849]).replaceFirst('Synthetic 850', warning).replaceFirst('Synthetic 849', fatal));
    final logic = await _narrow();
    await logic.restoreSearchResumePosition(_position());
    expect(logic.searchResumeResult.value, (outcome: SearchResumeOutcome.found, gallery: logic.state.galleries.first));
    expect(logic.state.galleries.map((row) => row.title), [warning, fatal]);
    expect(requests.map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12')]);
  });

  test('the search parser can recover from a cursor-expired notice returned on its worker isolate', () async {
    final worker = StatefulIsolate();
    addTearDown(worker.dispose);
    await worker.init();
    isolateService = _SearchParserIsolate(worker);
    serve((_, query) => query['next'] == '850-1' ? '<p>The search cursor has expired.</p>' : _html([850]));
    final logic = await _narrow();
    await logic.restoreSearchResumePosition(_position());
    expect(logic.searchResumeResult.value?.outcome, SearchResumeOutcome.found);
    expect(requests.map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12')]);
  });

  for (final status in [HttpStatus.tooManyRequests, HttpStatus.serviceUnavailable]) {
    test('HTTP $status at the date seek persists its deadline per site and retries the chosen action after reopening', () async {
      final position = _position();
      await searchResumeService.savePosition(position);
      final beforeClose = await _wide(SearchConfig());
      serve((request, query) {
        if (query['next'] == '850-1') {
          return _html([]);
        }
        expect(query['seek'], '2024-05-12');
        request.response.statusCode = status;
        request.response.headers.set(HttpHeaders.retryAfterHeader, HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 4))));
        return '<p>Service temporarily unavailable.</p>';
      });
      await beforeClose.restoreSearchResumePosition(position);
      final deadline = beforeClose.searchResumeRetryAfter!;
      expect(beforeClose.searchResumeResult.value?.outcome, SearchResumeOutcome.unavailable);
      expect(requests.map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12')]);
      expect((await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.searchResumeEhCooldown)).single.value,
          deadline.microsecondsSinceEpoch.toString());
      expect(await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.searchResumeExCooldown), isEmpty);
      await site.close();
      await appDb.close();
      appDb = AppDb();
      site = await FavoriteBrowseSite.start(allowEx: true);
      addTearDown(site.close);
      serve((_, query) => _html(query['next'] == '850-1' ? [850] : [900]));

      final logic = await _narrow();
      final reopened = (await searchResumeService.listPositions()).single;
      await logic.restoreSearchResumePosition(reopened);
      expect(logic.searchResumeRetryAfter, deadline);
      expect(logic.searchResumeResult.value?.outcome, SearchResumeOutcome.unavailable);
      await logic.returnToResumeQuery(); // This new explicit intent is also paused.
      await logic.retrySearchResume();
      expect(requests, hasLength(2));

      final otherSite = await _wide(SearchConfig());
      await otherSite.restoreSearchResumePosition(_position(site: SearchResumeSite.ex));
      expect(otherSite.state.galleries.single.gid, 850);
      expect(requests.last.$1, 'exhentai.org');
      expect(requests, hasLength(3));

      final remaining = deadline.difference(DateTime.now().toUtc());
      await Future<void>.delayed(remaining + const Duration(milliseconds: 50));
      expect(requests, hasLength(3));
      await logic.retrySearchResume();
      expect(logic.searchResumeResult.value, isNull);
      expect(logic.state.galleries.single.gid, 900);
      expect(requests.skip(2).map((entry) => (entry.$1, entry.$2['next'], entry.$2['seek'])), [
        ('exhentai.org', '850-1', null),
        ('e-hentai.org', null, null),
      ]);
      expect(await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.searchResumeEhCooldown), isEmpty);
    });
  }

  test('switching away and back while the oldest-first recovery reads the date anchor ends it before another GET', () async {
    final firstPage = Completer<String>();
    final atRoot = Completer<void>();
    serve((_, query) {
      if (query['next'] != null) {
        return _html([]);
      }
      if (!atRoot.isCompleted) {
        atRoot.complete();
        return firstPage.future;
      }
      return _html([849]);
    });
    final logic = await _wide(SearchConfig());
    final position = _position(config: _config().copyWith(publishDateOrder: PublishDateOrder.oldestFirst));
    final pending = logic.restoreSearchResumePosition(position);
    await atRoot.future;
    await ehSetting.saveSite('EX');
    await ehSetting.saveSite('EH');
    firstPage.complete(_html([900], day: '2023-01-01', next: '850-1', last: '42-17'));
    await pending;
    await logic.retrySearchResume();
    expect(logic.searchResumeResult.value, isNull);
    expect(logic.state.galleries, isEmpty);
    expect(logic.state.loadingState, LoadingState.idle);
    expect(requests.map((entry) => (entry.$2['prev'], entry.$2['next'], entry.$2['seek'])), [(null, '850-1', null), (null, null, null)]);
  });

  test('a new block rule moves a saved hit to a visible neighbor and reports when all checked pages are blocked', () async {
    final seekStarted = Completer<void>();
    final datePage = Completer<String>();
    addTearDown(() {
      if (!datePage.isCompleted) {
        datePage.complete(_html([]));
      }
    });
    var holdSeek = false;
    serve((_, query) {
      if (query['next'] == '850-1') {
        return _html([850]);
      }
      if (query['seek'] != null) {
        if (holdSeek) {
          seekStarted.complete();
          return datePage.future;
        }
        return _html([850, 849]);
      }
      return _html([900], day: '2024-05-14', next: '850-1');
    });
    final logic = await _wide(_config());
    await logic.handleClearAndRefresh();
    await logic.loadMore();
    final saved = (await logic.saveSearchResumePosition(logic.state.galleries.last))!;
    requests.clear();
    await logic.restoreSearchResumePosition(saved);
    expect(logic.searchResumeResult.value?.outcome, SearchResumeOutcome.found);
    expect(requests, hasLength(1));

    final oldRules = localBlockRuleService;
    localBlockRuleService = LocalBlockRuleService();
    addTearDown(() => localBlockRuleService = oldRules);
    await localBlockRuleService.doInitBean();
    Future<void> block(int gid) async {
      final result = await localBlockRuleService.upsertBlockRule(LocalBlockRule(
        groupId: 'synthetic-$gid',
        target: LocalBlockTargetEnum.gallery,
        attribute: LocalBlockAttributeEnum.gid,
        pattern: LocalBlockPatternEnum.equal,
        expression: '$gid',
      ));
      expect(result.success, isTrue);
    }

    await block(850);
    await logic.retrySearchResume();
    expect(logic.state.galleries.single.gid, 849);
    expect(logic.searchResumeResult.value, (outcome: SearchResumeOutcome.nearby, gallery: logic.state.galleries.single));
    expect(requests.skip(1).map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12')]);

    await block(900);
    holdSeek = true;
    final pending = logic.retrySearchResume();
    await seekStarted.future;
    await block(849);
    datePage.complete(_html([850, 849]));
    await pending;
    expect(logic.state.galleries, isEmpty);
    expect(logic.searchResumeResult.value, (outcome: SearchResumeOutcome.noVisibleResults, gallery: null));
    expect(requests.skip(3).map((entry) => (entry.$2['next'], entry.$2['seek'])), [('850-1', null), (null, '2024-05-12'), (null, null)]);
  });

  test('a global translated tag rule hides the target without hiding a different namespace on the same page', () async {
    final oldRules = localBlockRuleService;
    final oldTranslations = tagTranslationService;
    final oldEnabled = preferenceSetting.enableTagZHTranslation.value;
    addTearDown(() {
      localBlockRuleService = oldRules;
      tagTranslationService = oldTranslations;
      preferenceSetting.enableTagZHTranslation.value = oldEnabled;
    });
    localBlockRuleService = LocalBlockRuleService();
    await localBlockRuleService.doInitBean();
    localBlockRuleService.registerExtraBlockRuleProvider(_GalleryRules({
      'synthetic': [
        LocalBlockRule(
          target: LocalBlockTargetEnum.gallery,
          attribute: LocalBlockAttributeEnum.tag,
          pattern: LocalBlockPatternEnum.equal,
          expression: 'Artist:Hidden paper',
        ),
      ],
    }));
    preferenceSetting.enableTagZHTranslation.value = true;
    tagTranslationService = TagTranslationService()..timeStamp.value = 'synthetic';
    await appDb.into(appDb.tag).insert(const TagData(namespace: 'artist', key: 'paper', translatedNamespace: 'Artist', tagName: 'Hidden paper'));
    await appDb.into(appDb.tag).insert(const TagData(namespace: 'group', key: 'paper', translatedNamespace: 'Group', tagName: 'Visible paper'));
    serve((_, query) {
      expect(query['next'], '850-1');
      return _html([850, 849])
          .replaceFirst('Synthetic 850</div></a>', 'Synthetic 850</div></a><div class="gt" title="artist:paper"></div>')
          .replaceFirst('Synthetic 849</div></a>', 'Synthetic 849</div></a><div class="gt" title="group:paper"></div>');
    });
    final logic = await _narrow();
    await logic.restoreSearchResumePosition(_position());
    final visible = logic.state.galleries.single;
    expect(visible.gid, 849);
    expect(visible.tags['group']!.single.tagData.tagName, 'Visible paper');
    expect(logic.searchResumeResult.value, (outcome: SearchResumeOutcome.nearby, gallery: visible));
    expect(requests, hasLength(1));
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

class _SearchParserIsolate extends IsolateService {
  _SearchParserIsolate(this.worker);

  final StatefulIsolate worker;

  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) => worker.isolate(callback, message, debugLabel: debugLabel);
}

class _GalleryRules implements ExtraBlockRuleProvider {
  _GalleryRules(this.extraGroupedRules);

  @override
  LocalBlockTargetEnum get target => LocalBlockTargetEnum.gallery;

  @override
  final Map<String, List<LocalBlockRule>> extraGroupedRules;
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
