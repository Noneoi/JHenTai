import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_state.dart';
import 'package:jhentai/src/pages/local_tag_subscriptions/local_tag_subscriptions_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/search_resume_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';

const _locales = [Locale('en', 'US'), Locale('zh', 'CN'), Locale('zh', 'TW'), Locale('ko', 'KR'), Locale('pt', 'BR'), Locale('ru', 'RU')];

void main() {
  test('browsing position controls and outcomes are translated in all six locales', () {
    final translations = LocaleText().keys;
    expect(translations, hasLength(6));
    for (final dictionary in translations.values) {
      for (final key in [
        'saveSearchPosition',
        'savedSearchPositions',
        'noSavedSearchPositions',
        'noQuickSearches',
        'removeSearchPosition',
        'searchPositionSaved',
        'searchPositionChanged',
        'searchPositionFound',
        'searchPositionNearby',
        'searchPositionAtStart',
        'searchPositionNoVisibleResults',
        'searchPositionPaused',
        'searchPositionUnavailable',
        'openSearchFromStart',
      ]) {
        expect(dictionary[key], isNotEmpty, reason: key);
      }
      expect(dictionary['searchPositionSaved'], contains('@title'));
      expect(dictionary['searchPositionFound'], contains('@title'));
      expect(dictionary['searchPositionPaused'], contains('@time'));
    }
  });
  for (final mode in ListMode.values) {
    testWidgets('Home saves a visible ${mode.name} result and resumes it in the other layout after reopening SQLite', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
      addTearDown(site.close);
      final oldDownloads = galleryDownloadService;
      final oldQuick = quickSearchService;
      final oldProgress = readProgressService;
      final oldHistory = searchHistoryService;
      final oldStyle = styleSetting;
      final oldPrefs = preferenceSetting;
      final oldAdvanced = advancedSetting;
      final oldToast = FToast().context;
      addTearDown(() {
        tester.view.reset();
        galleryDownloadService = oldDownloads;
        quickSearchService = oldQuick;
        readProgressService = oldProgress;
        searchHistoryService = oldHistory;
        styleSetting = oldStyle;
        preferenceSetting = oldPrefs;
        advancedSetting = oldAdvanced;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });
      styleSetting = StyleSetting()..layout.value = LayoutMode.desktop;
      if (mode == ListMode.listWithoutTags) {
        styleSetting
          ..layout.value = LayoutMode.mobileV2
          ..layoutFollowOrientation.value = true
          ..landscapeLayout.value = LayoutMode.desktop;
      }
      preferenceSetting = PreferenceSetting();
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      final locale = _locales[mode.index % _locales.length];
      var wide = mode.index.isEven;
      final oldest = !wide;
      const tags = [TagData(namespace: 'artist', key: 'paper'), TagData(namespace: 'group', key: 'studio')];
      final fromSubscriptions = mode == ListMode.flat;
      final search = localTagSubscriptionService.buildSearch(tags);
      final config = search.config!
          .copyWith(pageAtLeast: fromSubscriptions ? null : 20, publishDateOrder: oldest ? PublishDateOrder.oldestFirst : PublishDateOrder.newestFirst);
      final filters = config.toQueryParameters().map((key, value) => MapEntry(key, '$value'));
      final requests = <(String, Map<String, String>)>[];
      final cursor = oldest ? 'prev' : 'next';
      final batch = {cursor: '700-2'};
      var missing = false;
      var nearby = false;
      var empty = false;
      var needsLogin = false;
      final atEnd = mode == ListMode.waterfallFlowMedium;
      var reopened = false;
      Completer<void>? hold;
      String page(int start, int length, {String? prev, String? next, String? last, String day = '2024-05-12'}) {
        final rows = [for (var i = 0; i < length; i++) (start + i, 'Field notes', 'Manga')];
        final html = favoritePageHtml(rows, prev: prev, next: next).replaceAll('/favorites.php?', '/?').replaceAll('2024-05-12', day);
        return last == null ? html : '$html<a id="ulast" href="/?prev=$last">Last</a>';
      }

      site
        ..ranklist = fixtureRanklistHtml(RanklistType.day, 0, 1, [(1, 'Daily notebook', 'english')])
        ..popular = page(10, 2)
        ..searchPage = (request) async {
          final params = request.uri.queryParameters;
          if (!params.containsKey('f_search')) {
            return page(50, 2);
          }
          requests.add((request.requestedUri.host, params));
          if (empty) {
            return page(0, 0);
          }
          if (needsLogin) {
            return '<form><input type="password"></form>';
          }
          if (params[cursor] == '700-2') {
            await hold?.future;
            if (nearby) {
              return page(5000, 36, prev: '600-3');
            }
            return missing ? page(4000, 2, day: '2023-10-02') : page(2000, 36, prev: '600-3', next: atEnd && !reopened ? null : '600-4');
          }
          if (params.containsKey('seek')) {
            return page(0, 0);
          }
          if (params['prev'] == '800-5') {
            return page(1000, 36, prev: '700-2', day: '2023-10-01');
          }
          if (atEnd && params['next'] == '600-4') {
            return page(6000, 8);
          }
          if (params['prev'] != null || params['next'] != null) {
            throw StateError('Unexpected cursor: $params');
          }
          return page(1000, 36, next: '700-2', last: '800-5', day: '2023-10-01');
        };
      Finder key(String id) => find.byKey(ValueKey(id), skipOffstage: false);
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      Future<void> click(Finder finder) async {
        await tester.tap(finder.hitTestable());
        await frames();
      }

      Future<void> mountHome() async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(wide ? 1240 : 380, 800);
        styleSetting.listMode.value = mode;
        galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
        Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
        Get.put<SuperResolutionService>(superResolutionService, permanent: true);
        readProgressService = Get.put(ReadProgressService(), permanent: true);
        quickSearchService = QuickSearchService();
        await pumpOperation(tester, quickSearchService.initBean());
        searchHistoryService = SearchHistoryService();
        await pumpOperation(tester, searchHistoryService.initBean());
        await tester.pumpWidget(GetMaterialApp(
          initialRoute: Routes.home,
          getPages: Routes.pages,
          navigatorObservers: [FullScreenPageObserver()],
          locale: locale,
          supportedLocales: [locale],
          translations: LocaleText(),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
        ));
        await frames();
        expect(find.byType(HomePage), findsOneWidget);
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
      }

      Future<void> homeQuick() async {
        if (wide) {
          expect(find.byIcon(Icons.filter_alt_outlined).hitTestable(), findsOneWidget);
          await click(key('home-quick-search'));
        } else {
          await click(find.descendant(of: find.byType(DashboardPage), matching: find.widgetWithIcon(IconButton, Icons.more_vert)));
        }
        expect(key('quick-search-positions').hitTestable(), findsOneWidget);
      }

      Future<void> searchMenu(bool save) async {
        await click(key(wide ? 'macos-search-more' : 'search-position-menu'));
        await click(find.text((save ? 'saveSearchPosition' : 'savedSearchPositions').tr).last);
      }

      SearchPageLogicMixin current() => wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
      Finder cards(Gallery row) => find.byWidgetPredicate(
            (widget) => widget is EHGalleryListCard && identical(widget.gallery, row) || widget is EHGalleryWaterFlowCard && identical(widget.gallery, row),
            skipOffstage: false,
          );
      try {
        await mountHome();
        await homeQuick();
        expect(find.text('noQuickSearches'.tr).hitTestable(), findsOneWidget);
        await click(key('quick-search-positions'));
        await pumpUntil(tester, () => find.text('noSavedSearchPositions'.tr).evaluate().isNotEmpty);
        await click(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
        expect(requests, isEmpty);
        await pumpOperation(tester, quickSearchService.addQuickSearch('Studio notes', config));
        if (fromSubscriptions) {
          for (final tag in tags) {
            await pumpOperation(tester, localTagSubscriptionService.add(tag));
          }
          await click(find.widgetWithIcon(IconButton, Icons.local_offer_outlined));
          expect(rightRouting.current, Routes.quickSearch);
          await pumpUntil(tester, () => find.byType(CheckboxListTile).hitTestable().evaluate().length == 2);
          expect(find.byType(LocalTagSubscriptionsPage), findsOneWidget);
          for (final tag in tags) {
            await click(find.widgetWithText(CheckboxListTile, '${tag.namespace}:${tag.key}'));
          }
          await click(find.text('localTagSearchSelected'.trParams({'count': '2'})));
        } else {
          await click(find.widgetWithText(ListTile, 'Studio notes'));
        }
        await pumpUntil(tester, () => current().state.galleries.length == 36);
        final normal = current();
        expect(normal.state.searchConfig.toQueryParameters(), config.toQueryParameters());
        if (wide && !fromSubscriptions) {
          expect(Get.find<DesktopSearchPageLogic>().currentTabLogic.workspaceFocus.hasFocus, isTrue);
          expect(leftRouting.current, Routes.desktopHome);
          expect(rightRouting.current, Routes.quickSearch);
        } else if (!wide) {
          expect(Get.currentRoute, Routes.mobileV2Search);
          expect(MobileLayoutPageV2State.scaffoldKey.currentState!.isEndDrawerOpen, isFalse);
        }
        final scroll = normal.state.scrollController;
        await pumpUntil(tester, () {
          if (normal.state.galleries.length == 72) {
            return true;
          }
          if (scroll.hasClients && scroll.position.hasContentDimensions && scroll.offset < scroll.position.maxScrollExtent) {
            scroll.jumpTo(scroll.position.maxScrollExtent);
          }
          return false;
        });
        scroll.jumpTo(scroll.position.maxScrollExtent * (atEnd ? 1 : .78));
        await frames();
        final onScreen = normal.state.galleryViewport.visibleGalleries;
        final target = atEnd ? normal.state.galleries.last : onScreen.firstWhere((row) => row.gid >= 2000 && cards(row).hitTestable().evaluate().isNotEmpty);
        expect(onScreen, contains(target));
        expect(onScreen.length, lessThan(36));
        expect(requests.map((row) => row.$2), [
          filters,
          if (oldest) {...filters, 'prev': '800-5'},
          {...filters, ...batch}
        ]);
        expect(await pumpOperation(tester, searchResumeService.listPositions()), isEmpty);
        await searchMenu(true);
        expect(find.descendant(of: find.byType(SimpleDialog), matching: find.byType(ListTile)), findsNWidgets(onScreen.length));
        expect(key('save-position-${normal.state.galleries.first.gid}-fixture001'), findsNothing);
        final choice = key('save-position-${target.gid}-${target.token}');
        await tester.ensureVisible(choice);
        await frames();
        await click(choice);
        await pumpUntil(tester, () => find.text('searchPositionSaved'.trParams({'title': target.title})).evaluate().isNotEmpty);
        final saved = (await pumpOperation(tester, searchResumeService.listPositions())).single;
        expect(saved.matchesGallery(target), isTrue);
        expect(saved.site, SearchResumeSite.eh);
        expect(saved.config.isSameQueryAs(config), isTrue);
        expect(oldest ? saved.request.prevGid : saved.request.nextGid, '700-2');
        SearchResumePosition? other;
        if (mode == ListMode.listWithoutTags) {
          other = SearchResumePosition.capture(config: config.copyWith(pageAtLeast: 21), site: SearchResumeSite.ex, target: target, request: saved.request);
          await pumpOperation(tester, searchResumeService.savePosition(other));
        }
        final history = searchHistoryService.toConfigString();
        final beforeQuick = requests.length;
        if (wide && !fromSubscriptions) {
          final tabs = Get.find<DesktopSearchPageLogic>();
          final opened = tabs.state.tabs.length;
          if (mode == ListMode.listWithoutTags) {
            toRoute(Routes.downloadSearch);
            await frames();
            expect(leftRouting.current, Routes.downloadSearch);
          }
          await click(find.widgetWithText(ListTile, 'Studio notes'));
          expect(leftRouting.current, Routes.desktopHome);
          expect(tabs.state.tabs.length, opened);
          expect(tabs.currentTabLogic, same(normal));
          expect(tabs.currentTabLogic.searchResumeResult.value, isNull);
          expect(requests.length, beforeQuick);
        }

        await tester.pumpWidget(const SizedBox.shrink());
        Get.reset();
        leftRouting = Routing();
        rightRouting = Routing();
        await pumpOperation(tester, appDb.close());
        appDb = AppDb();
        reopened = true;
        wide = !wide;
        ehSetting.site.value = 'EX';
        await mountHome();
        await homeQuick();
        final before = requests.length;
        await click(key('quick-search-positions'));
        await pumpUntil(tester, () => key('resume-position-${saved.id}').hitTestable().evaluate().isNotEmpty);
        expect(find.textContaining('E-Hentai ·'), findsOneWidget);
        if (other != null) {
          expect(key('resume-position-${other.id}').hitTestable(), findsOneWidget);
          expect(find.descendant(of: find.byType(AlertDialog), matching: find.text(config.computeFullKeywords())), findsNWidgets(2));
          expect(find.textContaining('ExHentai ·'), findsOneWidget);
        }
        await click(key('resume-position-${saved.id}'));
        await pumpUntil(tester, () => current().searchResumeResult.value?.outcome == SearchResumeOutcome.found);
        final resumed = current();
        if (wide) {
          expect(Get.find<DesktopSearchPageLogic>().state.tabs, hasLength(2));
        } else {
          expect(MobileLayoutPageV2State.scaffoldKey.currentState!.isEndDrawerOpen, isFalse);
        }
        final found = resumed.searchResumeResult.value!.gallery!;
        await pumpUntil(tester, () => cards(found).hitTestable().evaluate().isNotEmpty);
        expect(found.gid, target.gid);
        expect(found.token, target.token);
        expect(resumed.state.galleryViewport.visibleGalleries, contains(found));
        expect(key('search-position-gallery-${target.gid}-${target.token}'), findsOneWidget);
        expect(resumed.state.searchConfig.isSameQueryAs(config), isTrue);
        expect(requests.skip(before).map((r) => r.$1), ['e-hentai.org']);
        expect(requests.skip(before).map((r) => r.$2), [
          {...filters, ...batch}
        ]);
        expect(searchHistoryService.toConfigString(), history);
        if (atEnd) {
          // A new page appeared overnight. Locating the last card alone must not fetch it.
          await tester.sendEventToBinding(PointerScrollEvent(position: tester.getCenter(cards(found)), scrollDelta: const Offset(0, 240)));
          await pumpUntil(tester, () => resumed.state.galleries.last.gid == 6007);
          expect(requests.length, before + 2);
          expect(requests.last.$2, {...filters, 'next': '600-4'});
          expect((await pumpOperation(tester, searchResumeService.listPositions())).single.savedAt, saved.savedAt);
        }

        Future<void> resumeAgain() async {
          await searchMenu(false);
          await pumpUntil(tester, () => key('resume-position-${saved.id}').hitTestable().evaluate().isNotEmpty);
          await click(key('resume-position-${saved.id}'));
        }

        if (mode == ListMode.listWithTags) {
          needsLogin = true;
          final count = requests.length;
          await resumeAgain();
          await pumpUntil(tester, () => find.text('searchPositionUnavailable'.tr).hitTestable().evaluate().isNotEmpty);
          expect(requests.length, count + 1);
          needsLogin = false;
          await click(find.descendant(of: key('macos-search-results'), matching: find.byIcon(Icons.refresh)));
          await pumpUntil(tester, () => current().searchResumeResult.value?.outcome == SearchResumeOutcome.found);
          expect(current().searchResumeResult.value!.gallery!.gid, saved.gallery.gid);
          expect(requests.length, count + 2);

          hold = Completer<void>();
          await resumeAgain();
          await pumpUntil(tester, () => requests.length == count + 3);
          final focused = current();
          await click(key('macos-search-input'));
          expect(focused.state.searchFieldFocusNode.hasFocus, isTrue);
          hold.complete();
          hold = null;
          await pumpUntil(tester, () => focused.searchResumeResult.value?.outcome == SearchResumeOutcome.found);
          expect(focused.state.searchFieldFocusNode.hasFocus, isTrue);
          expect(requests.length, count + 3);
          focused.state.searchFieldFocusNode.unfocus();
          await pumpUntil(tester, () => cards(focused.searchResumeResult.value!.gallery!).hitTestable().evaluate().isNotEmpty);
        }
        if (atEnd) {
          empty = true;
          final count = requests.length;
          await resumeAgain();
          await pumpUntil(tester, () => find.text('searchPositionNoVisibleResults'.tr).hitTestable().evaluate().isNotEmpty);
          expect(current().searchResumeResult.value?.outcome, SearchResumeOutcome.noVisibleResults);
          expect(current().state.galleries, isEmpty);
          expect(current().canSaveSearchResumePosition, isFalse);
          expect(requests.length, count + 3);
        }

        if (mode == ListMode.listWithoutTags || mode == ListMode.waterfallFlowBig) {
          missing = true;
          final count = requests.length;
          await resumeAgain();
          await pumpUntil(tester, () => current().searchResumeResult.value?.outcome == SearchResumeOutcome.queryStart);
          expect(find.text('searchPositionAtStart'.tr).hitTestable(), findsOneWidget);
          expect(current().state.searchConfig.isSameQueryAs(config), isTrue);
          expect(requests.skip(count).length, oldest ? 4 : 3);
          expect(requests.skip(count).map((r) => r.$1), everyElement('e-hentai.org'));
          if (!wide) {
            await click(find.widgetWithIcon(IconButton, Icons.arrow_back));
            expect(current(), same(resumed));
          }
        }
        if (mode == ListMode.waterfallFlowSmall) {
          nearby = true;
          final count = requests.length;
          await resumeAgain();
          await pumpUntil(tester, () => find.text('searchPositionNearby'.tr).hitTestable().evaluate().isNotEmpty);
          expect(requests.length, count + 1);
          await click(find.widgetWithText(TextButton, 'openSearchFromStart'.tr));
          await pumpUntil(tester, () => current().state.galleries.firstOrNull?.gid == 1000);
          expect(requests.skip(count).map((r) => r.$1), ['e-hentai.org', 'e-hentai.org']);
          expect(requests.last.$2, filters);
        }
        if (mode == ListMode.flatWithoutTags || mode == ListMode.flat) {
          final count = requests.length;
          hold = Completer<void>();
          missing = true;
          await resumeAgain();
          await pumpUntil(tester, () => requests.length == count + 1);
          final pending = current();
          if (wide) {
            await click(find.widgetWithIcon(IconButton, Icons.home_outlined));
            expect(key('home-quick-search').hitTestable(), findsOneWidget);
            await click(find.widgetWithIcon(IconButton, Icons.search).hitTestable().first);
            expect(current(), same(pending));
            expect(pending.state.loadingState, LoadingState.idle);
          } else {
            final input = find.byType(TextField).hitTestable().first;
            await click(input);
            await tester.enterText(input, 'new draft');
            await tester.testTextInput.receiveAction(TextInputAction.search);
            await frames();
          }
          hold.complete();
          hold = null;
          if (wide) {
            await frames();
            expect(pending.searchResumeResult.value, isNull);
            expect(pending.state.galleries, isEmpty);
            expect(requests.length, count + 1);
          } else {
            await pumpUntil(tester, () => pending.state.galleries.firstOrNull?.gid == 1000);
            expect(pending.state.searchConfig.keyword, 'new draft');
            expect(pending.searchResumeResult.value, isNull);
            expect(requests.last.$1, 'exhentai.org');
            expect(requests.last.$2['f_search'], contains('new draft'));
            expect(requests.length, count + 2);
          }
        }
        final historyBeforeRemoval = searchHistoryService.toConfigString();
        await searchMenu(false);
        await pumpUntil(tester, () => key('resume-position-${saved.id}').hitTestable().evaluate().isNotEmpty);
        await click(find.descendant(of: key('resume-position-${saved.id}'), matching: find.byTooltip('removeSearchPosition'.tr)));
        if (other != null) {
          final otherRow = key('resume-position-${other.id}');
          await pumpUntil(tester, () => key('resume-position-${saved.id}').evaluate().isEmpty && otherRow.hitTestable().evaluate().isNotEmpty);
          expect((await pumpOperation(tester, searchResumeService.listPositions())).single.id, other.id);
          await click(find.byTooltip('removeSearchPosition'.tr));
        }
        await pumpUntil(tester, () => find.text('noSavedSearchPositions'.tr).evaluate().isNotEmpty);
        expect(await pumpOperation(tester, searchResumeService.listPositions()), isEmpty);
        expect(quickSearchService.quickSearchConfigs['Studio notes']!.isSameQueryAs(config), isTrue);
        expect(searchHistoryService.toConfigString(), historyBeforeRemoval);
        await click(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
        if (mode == ListMode.listWithoutTags) {
          await click(find.widgetWithIcon(IconButton, Icons.arrow_back));
          expect(Get.currentRoute, Routes.home);
          expect(MobileLayoutPageV2State.scaffoldKey.currentState!.isEndDrawerOpen, isFalse);
        } else if (mode == ListMode.listWithTags) {
          await click(find.descendant(of: find.byType(QuickSearchPage), matching: find.byType(BackButton)));
          expect(rightRouting.current, Routes.blank);
          expect(leftRouting.current, Routes.desktopHome);
        }
      } finally {
        hold?.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
