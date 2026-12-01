import 'dart:async';
import 'dart:collection';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Site site;
  late _History history;
  late LocalConfigService store;
  const manual = r'title:"Survey Notes" ~tag:"book binding$"';
  const artist = TagData(namespace: 'artist', key: 'river sketch');
  const raw = TagData(namespace: '', key: r'-group:"field notes$"');
  const originalQuery = r'title:"Survey Notes" ~tag:"book binding$" -artist:"river sketch$" -group:"field notes$" language:"english"';
  const unfilteredQuery = r'title:"Survey Notes" ~tag:"book binding$" -group:"field notes$"';

  setUp(() {
    final previousDb = appDb;
    final previousRequest = ehRequest;
    final previousSettings = ehSetting;
    final previousHistory = searchHistoryService;
    final previousLog = log;
    final previousPreferences = preferenceSetting;
    final previousStore = localConfigService;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    log = _QuietLog();
    site = ehRequest = _Site();
    ehSetting = EHSetting()..site.value = 'EX';
    history = searchHistoryService = _History();
    preferenceSetting = PreferenceSetting()..preloadGalleryCover.value = false;
    final db = appDb = AppDb.forTesting(NativeDatabase.memory());
    store = localConfigService = LocalConfigService(db);
    addTearDown(() async {
      await db.close();
      appDb = previousDb;
      ehRequest = previousRequest;
      ehSetting = previousSettings;
      searchHistoryService = previousHistory;
      log = previousLog;
      preferenceSetting = previousPreferences;
      localConfigService = previousStore;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
      debugDefaultTargetPlatformOverride = null;
    });
  });

  for (final desktop in [true, false]) {
    test('${desktop ? 'wide' : 'narrow'} search toggles on its committed source and discards late pages', () async {
      final saved = SearchConfig(
        keyword: manual,
        publishDateOrder: PublishDateOrder.oldestFirst,
        language: 'english',
        includeManga: false,
        pageAtLeast: 25,
        pageAtMost: 80,
        minimumRating: 4,
        onlyShowGalleriesWithTorrents: true,
        disableFilterForTags: true,
      )..setSearchTag(artist, SearchTagOperator.exclude);
      saved.tags!.add(raw);

      final SearchPageLogicMixin logic;
      if (desktop) {
        final tab = DesktopSearchPageTabLogic(NewSearchArgument(rewriteSearchConfig: saved), false, savedSearchName: 'Survey');
        tab.state.searchConfigInitCompleter.complete();
        await tab.initialQueryReady;
        logic = tab;
      } else {
        logic = SearchPageMobileV2Logic();
        logic.state.searchConfig = saved.copyWith();
        logic.state.searchConfigInitCompleter.complete();
      }
      addTearDown(logic.onDelete);

      final pending = Completer<GalleryPageInfo>();
      final requestedPage = Completer<void>();
      site.reply = (query) {
        if (query.prev == '81') {
          requestedPage.complete();
          return pending.future;
        }
        final id = query.params.containsKey('f_sh')
            ? 75
            : query.params.containsKey('f_spf')
                ? 80
                : 70;
        // In oldest-first display, the site's previous cursor leads forward.
        return GalleryPageInfo(galleries: [_gallery(id)], prevGid: id == 80 ? '81' : '71');
      };

      await logic.handleClearAndRefresh();
      expect(site.queries.single.params['f_search'], originalQuery);
      expect(logic.state.nextGid, '81');
      final draft = logic.state.searchConfig.copyWith()..setSearchTag(artist, SearchTagOperator.anyOf);
      expect(site.queries, hasLength(1));
      expect(logic.state.searchConfig.tags!.first.searchOperator, SearchTagOperator.exclude);
      expect(draft.tags!.first.searchOperator, SearchTagOperator.anyOf);

      final more = logic.loadMore();
      await requestedPage.future;
      ehSetting.site.value = 'EH';
      final suspend = logic.setSearchFiltersSuspended(true);
      final duplicate = logic is DesktopSearchPageTabLogic ? logic.submitDraft() : null;
      expect(logic.state.nextGid, isNull);
      expect(logic.state.prevGid, isNull);
      pending.complete(GalleryPageInfo(galleries: [_gallery(999)], prevGid: '998'));
      await Future.wait([more, suspend, if (duplicate != null) duplicate]);
      expect(logic.state.galleries.map((row) => row.gid), [70]);
      expect(logic.state.nextGid, '71');
      expect(logic.searchFiltersSuspended, isTrue);
      expect(logic.state.searchConfig.keyword, manual);
      expect(logic.state.searchConfig.publishDateOrder, PublishDateOrder.oldestFirst);
      if (logic is DesktopSearchPageTabLogic) {
        expect(logic.canReuseFor(saved), isFalse);
      }
      expect(site.queries.last.url, SearchResumeSite.ex.indexUrl);
      expect(site.queries.last.params, {'f_cats': 0, 'f_search': unfilteredQuery});

      await logic.setSearchExpungedOnly(true);
      expect(logic.searchExpungedOnly, isTrue);
      expect(logic.state.galleries.single.gid, 75);
      expect(site.queries.last.params, {'f_cats': 0, 'f_search': unfilteredQuery, 'f_sh': 'on'});
      final explicitSave = SearchConfig.fromJson(logic.state.searchConfig.toJson());
      expect(explicitSave.isSameQueryAs(logic.state.searchConfig), isTrue);
      expect(explicitSave.onlySearchExpungedGalleries, isTrue);

      await logic.restoreSearchFilters();
      expect(logic.hasTemporarySearchFilters, isFalse);
      expect(logic.state.searchConfig.isSameQueryAs(saved), isTrue);
      expect(logic.state.searchConfig.tags!.first.searchOperator, SearchTagOperator.exclude);
      expect(site.queries.map((query) => query.url), everyElement(SearchResumeSite.ex.indexUrl));
      expect(site.queries.map((query) => (query.prev, query.next, query.seek)), [
        (null, null, null),
        ('81', null, null),
        (null, null, null),
        (null, null, null),
        (null, null, null),
      ]);
      expect(site.queries.last.params, saved.toQueryParameters());
      expect(saved.computeFullKeywords(), contains('-artist'));
      expect(history.recorded, hasLength(1));
      expect(await store.read(configKey: ConfigEnum.searchConfig, subConfigKey: logic.searchConfigKey), isNull);

      final position = SearchResumePosition.capture(
        config: logic.state.searchConfig,
        site: SearchResumeSite.ex,
        target: logic.state.galleries.single,
        request: (prevGid: '81', nextGid: null, seek: null),
      );
      final reopened = SearchResumePosition.decode(
        position.encode(),
        id: position.id,
        timestamp: position.savedAt.microsecondsSinceEpoch.toString(),
      )!;
      expect(reopened.site, SearchResumeSite.ex);
      expect(reopened.request, position.request);
      expect(reopened.config.isSameQueryAs(saved), isTrue);
      expect(reopened.config.tags!.first.searchOperator, SearchTagOperator.exclude);
    });
  }

  test('a favorites query keeps its original site and folder while relaxing tag filters', () async {
    final saved = SearchConfig(searchType: SearchType.favorite, searchFavoriteCategoryIndex: 3, keyword: manual)
      ..setSearchTag(artist, SearchTagOperator.exclude);
    final logic = SearchPageMobileV2Logic();
    logic.state.searchConfig = saved.copyWith();
    logic.state.searchConfigInitCompleter.complete();
    addTearDown(logic.onDelete);
    site.reply = (_) => GalleryPageInfo(galleries: [_gallery(80)]);

    await logic.handleClearAndRefresh();
    final originalPath = site.queries.single.url;
    ehSetting.site.value = 'EH';
    expect(logic.canSearchExpungedOnly, isFalse);
    await logic.setSearchExpungedOnly(true);
    expect(site.queries, hasLength(1));

    await logic.setSearchFiltersSuspended(true);
    expect(logic.listedFavoriteFolder, 3);
    expect(site.queries.last.params, {'favcat': 3, 'f_search': manual});
    final confirmed = logic.state.searchConfig.copyWith()..setSearchTag(artist, SearchTagOperator.anyOf);
    await logic.applySearchFilters(confirmed);
    expect(logic.hasTemporarySearchFilters, isFalse);
    expect(site.queries.map((query) => query.url), everyElement(originalPath));
    expect(site.queries.last.params, {'favcat': 3, 'f_search': '$manual ${artist.withSearchOperator(SearchTagOperator.anyOf).toSearchKeyword()}'});
    expect(await store.read(configKey: ConfigEnum.searchConfig, subConfigKey: logic.searchConfigKey), isNull);
    expect(saved.tags!.first.searchOperator, SearchTagOperator.exclude);
  });
}

typedef _Query = ({String url, Map<String, dynamic> params, String? prev, String? next, DateTime? seek});

class _Site extends EHRequest {
  final queries = <_Query>[];
  late FutureOr<GalleryPageInfo> Function(_Query) reply;

  @override
  Future<T> requestGalleryPage<T>({
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    SearchConfig? searchConfig,
    required HtmlParser<T> parser,
  }) async {
    final config = searchConfig!;
    final query = (url: url ?? config.toPath(), params: config.toQueryParameters(), prev: prevGid, next: nextGid, seek: seek);
    queries.add(query);
    return await reply(query) as T;
  }
}

Gallery _gallery(int gid) => Gallery(
      galleryUrl: GalleryUrl(isEH: false, gid: gid, token: 'abcdef0123'),
      title: 'Survey $gid',
      category: 'Non-H',
      cover: GalleryImage(url: 'https://example.invalid/cover'),
      rating: 0,
      hasRated: false,
      publishTime: '2026-01-01 00:00',
      isExpunged: false,
      tags: LinkedHashMap(),
    );

class _History extends SearchHistoryService {
  final recorded = <String>[];

  @override
  Future<void> writeHistory(String searchHistory) async => recorded.add(searchHistory);
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
