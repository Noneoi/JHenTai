import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/simple/simple_dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';

void main() {
  test('both result page actions have labels in each supported language', () {
    for (final locale in LocaleText().keys.values) {
      expect(locale['previousSearchPage'], isNotEmpty);
      expect(locale['nextSearchPage'], isNotEmpty);
    }
  });
  for (final wide in [true, false]) {
    for (final oldest in [false, true]) {
      testWidgets('Home screen keys and adjacent search pages, wide=$wide oldest=$oldest', (t) async {
        final window = _Window(t, wide: wide, oldest: oldest);
        await window.mount();
        try {
          await window.exerciseHome();
          await window.search();
          await window.exerciseResults();
          await window.exerciseFocusAndDeparture();
        } finally {
          await window.close();
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }
  }
}

class _Window {
  _Window(this.t, {required this.wide, required this.oldest});
  final WidgetTester t;
  final bool wide;
  final bool oldest;
  late final GallerySelectionFixture fixture;
  late final FavoriteBrowseSite site;
  final requests = <Map<String, String>>[];
  Completer<void>? hold;
  bool failNext = false;
  bool failPrevious = false;
  late final config = SearchConfig(keyword: 'Paper', publishDateOrder: oldest ? PublishDateOrder.oldestFirst : PublishDateOrder.newestFirst);
  String get after => oldest ? 'prev' : 'next';
  String get before => oldest ? 'next' : 'prev';
  SearchPageLogicMixin get logic => wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
  Finder key(String name) => find.byKey(ValueKey(name), skipOffstage: false).hitTestable();
  Finder get input => find.byType(EditableText).hitTestable().first;
  Finder get menu => key(wide ? 'macos-search-more' : 'search-position-menu');
  ScrollController get scroll => logic.state.scrollController;

  String page(Iterable<int> ids, {String? previous, String? next, String? last}) {
    final rows = oldest ? ids.toList().reversed : ids;
    final raw = favoritePageHtml(
      [for (final gid in rows) (gid, 'Paper $gid', 'Manga')],
      prev: oldest ? next : previous,
      next: oldest ? previous : next,
    ).replaceAll('/favorites.php?', '/?');
    return last == null ? raw : '$raw<a id="ulast" href="/?prev=$last">Last</a>';
  }

  Iterable<int> range(int start, int count) => Iterable.generate(count, (i) => start + i);

  Future<void> mount() async {
    fixture = (await t.runAsync(GallerySelectionFixture.create))!;
    addTearDown(fixture.close);
    site = (await t.runAsync(FavoriteBrowseSite.start))!;
    addTearDown(site.close);
    final oldDownloads = galleryDownloadService, oldProgress = readProgressService, oldQuick = quickSearchService, oldHistory = searchHistoryService;
    final oldStyle = styleSetting, oldPrefs = preferenceSetting, oldAdvanced = advancedSetting, oldToast = FToast().context;
    addTearDown(() {
      t.view.reset();
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      quickSearchService = oldQuick;
      searchHistoryService = oldHistory;
      styleSetting = oldStyle;
      preferenceSetting = oldPrefs;
      advancedSetting = oldAdvanced;
      FToast().context = oldToast;
      leftRouting = Routing();
      rightRouting = Routing();
    });
    site
      ..ranklist = fixtureRanklistHtml(RanklistType.day, 0, 1, [(1, 'Daily paper', 'english')])
      ..popular = page(range(20, 2))
      ..detail = ((gallery) => detailPageHtml(gallery, pages: 20))
      ..searchPage = (request) async {
        final p = request.uri.queryParameters;
        if (p['f_search'] == null) {
          return page(range(3000, 72));
        }
        requests.add(p);
        if (p['f_search'] == 'Empty') {
          return page([]);
        }
        if (p['f_search'] == 'Gap') {
          return p[after] == '901' ? page([5000]) : page([], next: '901');
        }
        if (p['f_search'] != 'Paper') {
          return page(range(4000, 36));
        }
        if (p['seek'] != null) {
          return page(range(200, 36), previous: '111', next: '333');
        }
        if (p[before] == '111') {
          if (failPrevious) {
            failPrevious = false;
            request.response.statusCode = HttpStatus.serviceUnavailable;
            return '';
          }
          return page([...range(100, 36), 200], next: '222');
        }
        if (p[after] == '222') {
          await hold?.future;
          return page([135, ...range(200, 36)], previous: '111', next: '333');
        }
        if (p[after] == '333') {
          if (failNext) {
            failNext = false;
            if (oldest) {
              return '<form><input type="password"></form>';
            }
            request.response.statusCode = HttpStatus.serviceUnavailable;
            return '';
          }
          return page([235], previous: '222', next: '444');
        }
        if (p[after] == '444') {
          return page([900], previous: '333', next: '555');
        }
        if (p[after] == '555') {
          return page([], previous: '444');
        }
        if (p['prev'] == '999' || !oldest) {
          return page(range(100, 36), next: '222');
        }
        return page([999], previous: '222', last: '999');
      };
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(wide ? 1240 : 380, 800);
    styleSetting = StyleSetting()
      ..layout.value = LayoutMode.desktop
      ..listMode.value = ListMode.listWithoutTags;
    preferenceSetting = PreferenceSetting()..simpleDashboardMode.value = !wide && oldest;
    advancedSetting = AdvancedSetting()
      ..inNoImageMode.value = true
      ..enableCheckClipboard.value = false;
    galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
    Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    quickSearchService = QuickSearchService();
    searchHistoryService = SearchHistoryService();
    await pumpOperation(t, quickSearchService.initBean());
    await pumpOperation(t, searchHistoryService.initBean());
    await pumpOperation(t, quickSearchService.addQuickSearch('Paper', config));
    await t.pumpWidget(GetMaterialApp(
        initialRoute: Routes.home,
        getPages: Routes.pages,
        navigatorObservers: [FullScreenPageObserver()],
        translations: LocaleText(),
        locale: const Locale('en', 'US'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates));
    await frames();
    expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
  }

  Future<void> frames() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> click(Finder f) async {
    await t.tap(f);
    await frames();
  }

  Future<void> press(LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await frames();
  }

  Future<void> wheel(ScrollController c, double dy) async {
    final view = find.byWidgetPredicate((w) => w is CustomScrollView && w.controller == c);
    final rect = t.getRect(view);
    await t.sendEventToBinding(PointerScrollEvent(position: rect.topLeft + Offset(rect.width * .3, rect.height * .25), scrollDelta: Offset(0, dy)));
    await frames();
  }

  Future<void> screenKeys(ScrollController c, String where, {double fraction = 1}) async {
    final start = c.offset;
    final height = c.position.viewportDimension;
    final count = requests.length;
    await press(LogicalKeyboardKey.pageDown);
    expect(c.offset, closeTo(start + height * fraction, 1), reason: '$where down; focus ${FocusManager.instance.primaryFocus}');
    await press(LogicalKeyboardKey.pageUp);
    expect(c.offset, closeTo(start, 1), reason: '$where up');
    expect(requests, hasLength(count));
  }

  List<FocusNode> inside(ScrollController c) => FocusManager.instance.rootScope.traversalDescendants
      .where((node) => node.context != null && Scrollable.maybeOf(node.context!)?.position == c.position)
      .toList();

  Future<void> exerciseHome() async {
    final c = wide
        ? Get.find<GalleryPageLogic>().state.scrollController
        : oldest
            ? Get.find<SimpleDashboardPageLogic>().state.scrollController
            : Get.find<DashboardPageLogic>().state.scrollController;
    await pumpUntil(t, () => c.hasClients && c.position.maxScrollExtent > 2500);
    await frames();
    await screenKeys(c, 'home');
    await press(LogicalKeyboardKey.pageUp);
    expect(c.offset, 0);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(LogicalKeyboardKey.pageDown);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(c.offset, 0);
    await wheel(c, 100);
    expect(c.offset, greaterThan(0));
    await screenKeys(c, 'home after wheel');
    if (!wide && !oldest) {
      final child = inside(c).first;
      child.requestFocus();
      await frames();
      await screenKeys(c, 'focused dashboard child', fraction: .8);
      expect(child.hasPrimaryFocus, isTrue);
    }
  }

  Future<void> search() async {
    if (oldest) {
      styleSetting.crossAxisCountInWaterFallFlow.value = 2;
      styleSetting.listMode.value = ListMode.waterfallFlowSmall;
    }
    if (oldest) {
      await click(wide ? key('home-quick-search') : find.byTooltip('quickSearch'.tr).hitTestable().first);
      await click(find.widgetWithText(ListTile, 'Paper').hitTestable());
    } else {
      await click(find.byIcon(Icons.search).hitTestable().first);
      await t.enterText(input, 'Paper');
      await t.testTextInput.receiveAction(TextInputAction.search);
    }
    await pumpUntil(t, () => logic.state.galleries.length == 36);
    await frames();
    expect(requests, hasLength(oldest ? 2 : 1));
    expect(logic.state.galleries.first.gid, 100);
    await screenKeys(scroll, 'search after submit');
    await wheel(scroll, 100);
    await screenKeys(scroll, 'search after wheel');
    // Stay in the same layout and use the resized viewport on the next key press.
    t.view.physicalSize = Size(wide ? 1240 : 380, 670);
    await frames();
    await screenKeys(scroll, 'resized search');
    final selection = key('gallery-download-select');
    await click(selection);
    final row = logic.state.galleryViewport.visibleGalleries
        .map((g) => key('gallery-download-row-${logic.state.galleries.indexOf(g)}-${g.gid}'))
        .firstWhere((f) => f.evaluate().isNotEmpty);
    await click(row);
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    await screenKeys(scroll, 'selection');
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(selection, findsOneWidget);
  }

  Future<void> move(bool forward, {bool keyboard = false}) async {
    await click(menu);
    final item = key(forward ? 'search-next-page' : 'search-previous-page');
    expect(t.widget<PopupMenuItem<VoidCallback>>(item).enabled, isTrue);
    if (keyboard) {
      final node = FocusManager.instance.rootScope.traversalDescendants
          .firstWhere((node) => node.context?.findAncestorWidgetOfExactType<PopupMenuItem<VoidCallback>>()?.key == t.widget(item).key);
      node.requestFocus();
      await frames();
      await press(LogicalKeyboardKey.enter);
    } else {
      await click(item);
    }
  }

  Future<void> disabled(bool forward) async {
    await click(menu);
    expect(t.widget<PopupMenuItem<VoidCallback>>(key(forward ? 'search-next-page' : 'search-previous-page')).enabled, isFalse,
        reason: 'anchor=${logic.visiblePageAnchor?.gallery?.gid}, cursor=${logic.state.nextGid}');
    Navigator.of(t.element(key(forward ? 'search-next-page' : 'search-previous-page'))).pop();
    await frames();
  }

  Future<void> landed(int gid) async {
    await pumpUntil(t, () => logic.visiblePageAnchor?.gallery?.gid == gid);
    await frames();
    final row = logic.state.galleries.singleWhere((item) => item.gid == gid);
    final card = cards(row);
    final viewport = find.byWidgetPredicate((w) => w is CustomScrollView && w.controller == scroll);
    expect(t.getRect(card).overlaps(t.getRect(viewport)), isTrue, reason: 'gid $gid, card ${t.getRect(card)}, viewport ${t.getRect(viewport)}');
  }

  Finder cards(Gallery row) =>
      find.byWidgetPredicate((w) => (w is EHGalleryListCard && identical(w.gallery, row)) || (w is EHGalleryWaterFlowCard && identical(w.gallery, row)),
          skipOffstage: false);

  Future<void> exerciseResults() async {
    await disabled(false);
    final initial = requests.length;
    hold = Completer<void>();
    await move(true, keyboard: !wide);
    await pumpUntil(t, () => requests.length > initial);
    await disabled(true);
    expect(requests, hasLength(initial + 1));
    if (wide && !oldest) {
      await wheel(scroll, 60);
      final userOffset = scroll.offset;
      hold!.complete();
      hold = null;
      await pumpUntil(t, () => logic.state.galleries.length == 72);
      await frames();
      expect(scroll.offset, userOffset);
      await move(true);
    } else {
      hold!.complete();
      hold = null;
    }
    await landed(200);
    expect(requests.skip(initial).map((p) => p[after]), ['222']);
    expect(logic.state.galleries, hasLength(72));
    final second = scroll.offset;
    await move(false, keyboard: wide);
    await landed(100);
    expect(scroll.offset, lessThan(second));
    await move(true);
    await landed(200);
    expect(requests, hasLength(initial + 1));
    failNext = true;
    await move(true);
    await pumpUntil(t, () => logic.state.loadingState == LoadingState.error);
    expect(requests.last[after], '333');
    await move(true);
    await pumpUntil(t, () => logic.state.nextGid == '444');
    expect(requests, hasLength(initial + 3));
    expect(logic.state.galleries, hasLength(72));
    await move(true);
    await landed(900);
    await t.pump(const Duration(seconds: 5));
    await frames();
    expect(requests, hasLength(initial + 4));
    if (wide) {
      await move(true);
    } else {
      await wheel(scroll, 100);
    }
    await pumpUntil(t, () => logic.state.nextGid == null);
    await disabled(true);
    expect(requests.skip(initial).map((p) => p[after]), ['222', '333', '333', '444', '555']);
    expect(logic.state.galleries.length, 73);
    await move(false);
    await landed(200);
    final old = logic.visiblePageAnchor!;
    await pumpOperation(t, logic.jumpPage(DateTime(2024, 5, 12)));
    await frames();
    expect(requests.last['seek'], '2024-05-12');
    expect(logic.canMoveSearchPage(old, forward: true), isFalse);
    if (oldest) {
      failPrevious = true;
      final count = requests.length;
      await move(false);
      await pumpUntil(t, () => requests.length == count + 1 && logic.state.loadingState != LoadingState.loading);
      expect(logic.state.firstGalleryIndex, 0);
      expect(logic.state.prevGid, '111');
    }
    await move(false);
    await landed(100);
    expect(requests.last[before], '111');
    expect(logic.state.firstGalleryIndex, -36);
    await move(true);
    await landed(200);
    await move(false);
    await landed(100);
    await disabled(false);
  }

  Future<void> exerciseFocusAndDeparture() async {
    final source = logic;
    final start = scroll.offset;
    final count = requests.length;
    await click(input);
    const draft = TextEditingValue(text: 'Paper', selection: TextSelection.collapsed(offset: 5), composing: TextRange(start: 2, end: 5));
    t.testTextInput.updateEditingValue(draft);
    await frames();
    await press(LogicalKeyboardKey.pageDown);
    await press(LogicalKeyboardKey.pageUp);
    final edit = t.widget<EditableText>(input);
    expect(edit.focusNode.hasFocus, isTrue);
    expect(edit.controller.value.text, draft.text);
    expect(edit.controller.value.composing, draft.composing);
    if (wide) {
      expect(scroll.offset, start);
    }
    t.testTextInput.updateEditingValue(draft.copyWith(composing: TextRange.empty));
    await frames();
    if (wide) {
      await press(LogicalKeyboardKey.arrowDown);
      expect(edit.focusNode.hasFocus, isFalse);
      expect(key('macos-search-panel'), findsOneWidget);
      await press(LogicalKeyboardKey.pageDown);
      await press(LogicalKeyboardKey.pageUp);
      expect(scroll.offset, start);
      await press(LogicalKeyboardKey.escape);
    } else {
      final suggestion = find.byKey(const PageStorageKey('suggestionBody')).hitTestable();
      expect(suggestion, findsOneWidget);
      final suggestionOffset = scroll.offset;
      await press(LogicalKeyboardKey.pageDown);
      expect(scroll.offset, suggestionOffset);
      final suggestionFocus = inside(scroll).first;
      suggestionFocus.requestFocus();
      await frames();
      await press(LogicalKeyboardKey.pageDown);
      await press(LogicalKeyboardKey.pageUp);
      expect(suggestionFocus.hasPrimaryFocus, isTrue);
      expect(suggestion, findsOneWidget);
    }
    expect(requests, hasLength(count));
    await click(input);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(t, () => requests.length > count && source.state.galleries.firstOrNull?.gid == 100 && source.state.galleries.length == 36);
    await frames();
    if (wide) {
      final row = source.state.galleryViewport.visibleGalleries.firstWhere((row) => cards(row).hitTestable().evaluate().isNotEmpty);
      await click(cards(row).hitTestable());
      await pumpUntil(t, () => DetailsPageLogic.current?.state.galleryDetails != null);
      await frames();
      expect(rightRouting.current, Routes.details);
      final right = DetailsPageLogic.current!.state.scrollController;
      final leftBefore = scroll.offset;
      await press(LogicalKeyboardKey.pageDown);
      expect(scroll.offset, leftBefore);
      right.jumpTo(0);
      await frames();
      final rightFocus = inside(right).first;
      rightFocus.requestFocus();
      await frames();
      await screenKeys(right, 'focused details', fraction: .8);
      expect(scroll.offset, leftBefore);
      backRoute(currentRoute: Routes.details);
      await frames();
    }
    final old = source.visiblePageAnchor!;
    final initial = requests.length;
    hold = Completer<void>();
    await move(true);
    await pumpUntil(t, () => requests.length == initial + 1);
    if (!oldest) {
      await t.enterText(input, 'Ink');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await frames();
    } else if (wide) {
      await click(find.byIcon(Icons.home_outlined).hitTestable().first);
    } else {
      await click(find.widgetWithIcon(IconButton, Icons.arrow_back).hitTestable());
    }
    hold!.complete();
    hold = null;
    if (!oldest) {
      await pumpUntil(t, () => logic.state.galleries.firstOrNull?.gid == 4000);
      expect(logic.state.galleries[old.position].gid, isNot(old.gallery!.gid));
      expect(source.canMoveSearchPage(old, forward: true), isFalse);
      expect(requests.skip(initial).map((p) => p['f_search']), ['Paper', 'Ink']);
      expect(scroll.offset, 0);
      await t.enterText(input, 'Empty');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntil(t, () => logic.state.loadingState == LoadingState.noData);
      await frames();
      await disabled(false);
      await disabled(true);
      expect(requests.last['f_search'], 'Empty');
      final emptyStart = requests.length;
      await t.enterText(input, 'Gap');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntil(t, () => logic.state.nextGid == '901');
      await frames();
      await disabled(false);
      await move(true);
      await landed(5000);
      await disabled(true);
      expect(requests.skip(emptyStart).map((p) => p[after]), [null, '901']);
    } else {
      await pumpUntil(t, () => source.isClosed || source.state.loadingState != LoadingState.loading);
      expect(requests.skip(initial).map((p) => p[after]), ['222']);
      if (wide) {
        expect(source.state.scrollController.offset, 0);
      }
    }
    final end = requests.length;
    await t.pump(const Duration(seconds: 5));
    expect(requests, hasLength(end));
  }

  Future<void> close() async {
    if (hold?.isCompleted == false) {
      hold!.complete();
    }
    await t.pumpWidget(const SizedBox.shrink());
    await pumpOperation(t, site.close());
    await pumpOperation(t, fixture.close());
    await t.pump(const Duration(seconds: 6));
  }
}
