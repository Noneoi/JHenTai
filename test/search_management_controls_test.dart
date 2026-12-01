import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_state.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';

const _english = Locale('en', 'US');

Finder _key(String key) => find.byKey(ValueKey(key));
Finder _row(String name) => find.widgetWithText(ListTile, name);
Finder get _list => find.byType(ReorderableListView).hitTestable();
ScrollController _scroll(WidgetTester tester) => tester.widget<ReorderableListView>(_list).scrollController!;

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _click(WidgetTester tester, Finder which) async {
  await tester.tap(which.hitTestable());
  await _frames(tester);
}

Future<void> _jump(WidgetTester tester, double offset) async {
  final scroll = _scroll(tester);
  expect(scroll.positions, hasLength(1));
  scroll.jumpTo(offset.clamp(0.0, scroll.position.maxScrollExtent));
  await _frames(tester);
}

Future<void> _history(WidgetTester tester, Finder input) async {
  final history = searchHistoryService;
  List<String> records() => history.histories.map((row) => row.rawKeyword).toList();
  Future<void> click(Finder finder) => _click(tester, finder);
  Future<void> select() async {
    await click(find.byTooltip('edit'.tr));
    await click(find.byTooltip('selectSearchHistory'.tr));
    expect(find.byType(CheckboxListTile), findsNWidgets(records().length));
  }

  Finder check(String name) => find.widgetWithText(CheckboxListTile, name);
  Finder button(String key, int count) => find.widgetWithText(TextButton, key.trParams({'count': '$count'}));

  await pumpOperation(tester, history.importHistories('["Typo","Atlas","Paper","Unselected"]'));
  await click(input);
  const composing = TextEditingValue(text: 'かな', selection: TextSelection.collapsed(offset: 2), composing: TextRange(start: 0, end: 2));
  tester.testTextInput.updateEditingValue(composing);
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
  await tester.pump();
  expect(tester.widget<TextField>(input).controller!.value.composing, composing.composing);
  expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
  tester.testTextInput.updateEditingValue(const TextEditingValue(text: 'draft', selection: TextSelection.collapsed(offset: 5)));
  await _frames(tester);
  await click(find.byTooltip('edit'.tr));
  expect(find.text('deleteOneSearchHistory'.tr), findsOneWidget);
  Focus.of(tester.element(find.descendant(of: _key('macos-search-history-Typo'), matching: find.text('Typo')))).requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _frames(tester);
  await pumpUntil(tester, () => !records().contains('Typo'));
  expect(find.text('deleteOneSearchHistory'.tr), findsNothing);
  await click(_key('macos-search-history-Atlas'));
  final field = tester.widget<TextField>(input);
  expect(field.controller!.text, 'Atlas');
  expect(field.focusNode!.hasFocus, isTrue);
  expect(records(), ['Atlas', 'Paper', 'Unselected']);

  await select();
  expect(tester.widget<TextButton>(button('deleteSelectedSearchHistory', 0)).onPressed, isNull);
  Focus.of(tester.element(find.descendant(of: check('Atlas'), matching: find.text('Atlas')))).requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.space);
  await _frames(tester);
  expect(tester.widget<CheckboxListTile>(check('Atlas')).value, isTrue);
  await pumpOperation(tester, history.writeHistory('Atlas'));
  await _frames(tester);
  expect(tester.widget<CheckboxListTile>(check('Atlas')).value, isFalse);
  expect(tester.widget<TextButton>(button('deleteSelectedSearchHistory', 0)).onPressed, isNull);
  await click(check('Atlas'));
  await click(check('Paper'));
  await click(button('deleteSelectedSearchHistory', 2));
  final dialog = find.byType(AlertDialog);
  expect(find.descendant(of: dialog, matching: find.text('confirmDeleteSearchHistory'.trParams({'count': '2'}))), findsOneWidget);
  expect(find.descendant(of: dialog, matching: find.text('Unselected')), findsNothing);
  await click(find.widgetWithText(TextButton, 'cancel'.tr));
  expect(records(), ['Atlas', 'Paper', 'Unselected']);

  await select();
  await click(check('Atlas'));
  await click(check('Paper'));
  await click(button('deleteSelectedSearchHistory', 2));
  await pumpOperation(tester, history.writeHistory('Atlas'));
  await pumpOperation(tester, history.writeHistory('Later'));
  await click(find.widgetWithText(TextButton, 'delete'.tr));
  await pumpUntil(tester, () => !records().contains('Paper'));
  expect(records(), ['Later', 'Atlas', 'Unselected']);
  expect(find.text('searchHistoryDeleteResult'.trParams({'removed': '1', 'selected': '2'})), findsOneWidget);

  await select();
  await click(check('Atlas'));
  await click(button('deleteSelectedSearchHistory', 1));
  final otherDb = AppDb();
  try {
    final elsewhere = SearchHistoryService(LocalConfigService(otherDb));
    await pumpOperation(tester, elsewhere.importHistories('["Elsewhere","Atlas"]'));
    await click(find.widgetWithText(TextButton, 'delete'.tr));
    await pumpUntil(tester, () => records().first == 'Elsewhere');
    expect(records(), ['Elsewhere', 'Atlas']);
  } finally {
    await pumpOperation(tester, otherDb.close());
  }

  await click(find.byTooltip('edit'.tr));
  await click(find.byTooltip('deleteAll'.tr));
  expect(find.text('confirmClearSearchHistory'.tr), findsOneWidget);
  await click(find.widgetWithText(TextButton, 'cancel'.tr));
  expect(records(), ['Elsewhere', 'Atlas']);
  await click(find.byTooltip('edit'.tr));
  await click(find.byTooltip('deleteAll'.tr));
  await click(find.widgetWithText(TextButton, 'OK'.tr));
  await pumpUntil(tester, () => records().isEmpty);
  expect(await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.searchHistory)), isNull);
}

void main() {
  test('all six locales label group changes and distinguish selected history entries from the entire history', () {
    final locales = LocaleText().keys;
    expect(locales, hasLength(6));
    for (final translations in locales.values) {
      for (final key in [
        'quickSearchUngrouped',
        'quickSearchNewGroup',
        'quickSearchListChanged',
        'deleteOneSearchHistory',
        'selectSearchHistory',
        'confirmClearSearchHistory'
      ]) {
        expect(translations[key], isNotEmpty, reason: key);
      }
      expect(translations['quickSearchRemoveGroup'], contains('@name'));
      expect(translations['deleteSelectedSearchHistory'], contains('@count'));
      expect(translations['confirmDeleteSearchHistory'], contains('@count'));
      expect(translations['searchHistoryDeleteResult'], contains('@removed'));
      expect(translations['searchHistoryDeleteResult'], contains('@selected'));
    }
  });
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  for (final wide in [true, false]) {
    testWidgets('Home, ${wide ? "right pane" : "drawer"}, manager and history use independent positions and selections', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
      final oldQuickSearchService = quickSearchService;
      final oldSearchHistoryService = searchHistoryService;
      final oldGalleryDownloadService = galleryDownloadService;
      final oldReadProgressService = readProgressService;
      final oldStyleSetting = styleSetting;
      final oldPreferenceSetting = preferenceSetting;
      final oldAdvancedSetting = advancedSetting;
      final toastContext = FToast().context;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(wide ? 1240 : 380, 800);
      styleSetting = StyleSetting()..layout.value = LayoutMode.desktop;
      preferenceSetting = PreferenceSetting();
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      quickSearchService = QuickSearchService();
      searchHistoryService = SearchHistoryService();
      final searches = <String>[];
      final page = favoritePageHtml([(1, 'Notebook', 'Manga')]);
      site
        ..ranklist = fixtureRanklistHtml(RanklistType.day, 0, 1, [(1, 'Notebook', 'english')])
        ..popular = page
        ..search = (params) {
          if (params['f_search'] case final term?) {
            searches.add(term);
          }
          return page;
        };
      final legacy = jsonEncode({for (int i = 0; i < 100; i++) 'Preset $i': SearchConfig(keyword: 'query $i', pageAtLeast: 12)});
      Future<void> click(Finder finder) => _click(tester, finder);
      Future<void> menu() async {
        if (wide) {
          await click(_key('macos-search-more'));
          await click(_key('macos-search-manage'));
        } else {
          await click(find.byTooltip('quickSearch'.tr));
        }
      }

      Future<void> backManager() => click(find.descendant(of: find.byType(QuickSearchPage), matching: find.byType(BackButton)));
      try {
        await pumpOperation(tester, quickSearchService.initBean());
        await pumpOperation(tester, quickSearchService.applyQuickSearchSnapshot(legacy));
        await pumpOperation(tester, searchHistoryService.initBean());
        final initial = await pumpOperation(tester, localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch));
        final locale = wide ? _english : const Locale('pt', 'BR');
        await tester.pumpWidget(GetMaterialApp(
          initialRoute: Routes.home,
          getPages: Routes.pages,
          navigatorObservers: [FullScreenPageObserver()],
          locale: locale,
          supportedLocales: [locale],
          translations: LocaleText(),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
        ));
        await _frames(tester);
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
        if (wide) {
          await click(_key('home-quick-search'));
        } else {
          await click(find.descendant(of: find.byType(DashboardPage), matching: find.widgetWithIcon(IconButton, Icons.more_vert)));
        }
        final homeScroll = _scroll(tester);
        expect(homeScroll.offset, 0);
        await tester.sendEventToBinding(PointerScrollEvent(position: tester.getCenter(_list), scrollDelta: const Offset(0, 120)));
        await _frames(tester);
        expect(homeScroll.offset, greaterThan(0));
        final extent = tester.widget<ReorderableListView>(_list).itemExtent!;
        final saved = extent * 40 + 8;
        await _jump(tester, saved);
        expect(_row('Preset 41').hitTestable(), findsOneWidget);
        await click(_row('Preset 41'));
        await pumpUntil(tester, () => searches.contains('query 41'));
        final current = wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
        expect(current.state.searchConfig.pageAtLeast, 12);
        if (wide) {
          expect(rightRouting.current, Routes.quickSearch);
          await menu();
          expect(_scroll(tester), same(homeScroll));
          expect(homeScroll.offset, saved);
          await backManager();
          expect(rightRouting.current, Routes.blank);
        } else {
          expect(Get.currentRoute, Routes.mobileV2Search);
          expect(MobileLayoutPageV2State.scaffoldKey.currentState!.isEndDrawerOpen, isFalse);
          final scaffold = tester.widget<SearchPageMobileV2>(find.byType(SearchPageMobileV2)).scaffoldKey.currentState!;
          scaffold.openEndDrawer();
          await _frames(tester);
          expect(_scroll(tester), isNot(same(homeScroll)));
          expect(_scroll(tester).offset, 0);
          await _jump(tester, 410);
          // The drawer remains mounted underneath this real, independent route.
          toRoute(Routes.quickSearch);
          await _frames(tester);
          expect(_scroll(tester).offset, 0);
          await _jump(tester, saved);
          await backManager();
          expect(scaffold.isEndDrawerOpen, isTrue);
          expect(_scroll(tester).offset, 410);
          await tester.pumpAndSettle();
          await tester.tapAt(const Offset(20, 280));
          await tester.pumpAndSettle();
          expect(scaffold.isEndDrawerOpen, isFalse);
        }

        await menu();
        expect(_scroll(tester).offset, closeTo(saved, .01));
        expect(_row('Preset 40'), findsOneWidget);
        expect((await pumpOperation(tester, localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch))), initial);
        await backManager();
        final service = quickSearchService;
        final anchor = service.quickSearchEntries[40];
        await pumpOperation(tester, service.updateQuickSearch(anchor, name: 'Renamed', config: anchor.config));
        await pumpOperation(tester, service.reorderQuickSearches(service.quickSearchEntries, 40, 62));
        tester.view.physicalSize = Size(wide ? 1040 : 362, 720);
        await _frames(tester);
        await menu();
        expect(_scroll(tester).offset, closeTo(extent * 62 + 8, .01));
        expect(_row('Renamed'), findsOneWidget);
        await backManager();
        await pumpOperation(tester, service.removeQuickSearch(service.quickSearchEntries[62]));
        await menu();
        expect(_scroll(tester).offset, closeTo(extent * 62 + 8, .01));
        expect(_row('Preset 63'), findsOneWidget);
        await backManager();
        expect(searches, ['query 41']);
        await _history(tester, wide ? _key('macos-search-input') : find.byType(TextField));
        expect(searches, ['query 41']);
        if (!wide) {
          await click(find.widgetWithIcon(IconButton, Icons.arrow_back));
          await click(find.descendant(of: find.byType(DashboardPage), matching: find.widgetWithIcon(IconButton, Icons.more_vert)));
          expect(_scroll(tester).offset, closeTo(saved, .01));
          expect(_row('Preset 41'), findsOneWidget);
        } else {
          await menu();
        }
        final groupedName = wide ? 'Preset 63' : 'Preset 42';
        await click(find.descendant(of: _row(groupedName), matching: find.byTooltip('changeGroup'.tr)));
        await click(_row('quickSearchNewGroup'.tr));
        await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Studio');
        await click(find.widgetWithText(TextButton, 'OK'.tr));
        await pumpUntil(tester, () => service.quickSearchGroups.isNotEmpty);
        await _jump(tester, _scroll(tester).position.maxScrollExtent);
        await click(_row('Studio'));
        expect(_row(groupedName), findsNothing);
        await click(_row('Studio'));
        await tester.ensureVisible(_row(groupedName));
        await _frames(tester);
        await click(_row(groupedName));
        await pumpUntil(tester, () => searches.length == 2);
        expect(searches.last, wide ? 'query 63' : 'query 42');
        if (!wide) {
          await menu();
          await _jump(tester, 1500);
          tester.view.physicalSize = const Size(1240, 800);
          await _frames(tester);
          await _frames(tester);
          expect(rightRouting.current, Routes.quickSearch);
          final pane = _scroll(tester);
          final firstPaneOffset = pane.offset;
          await _jump(tester, 2880);
          // The same route can also cover a wide window while its right pane stays mounted.
          toRoute(Routes.quickSearch, id: fullScreen, preventDuplicates: false);
          await _frames(tester);
          final wideRootOffset = _scroll(tester).offset;
          await backManager();
          expect(_scroll(tester), same(pane));
          expect(pane.offset, 2880);
          tester.view.physicalSize = const Size(380, 800);
          await _frames(tester);
          await _frames(tester);
          expect(Get.currentRoute, Routes.quickSearch);
          await pumpUntil(tester, () => SearchPageMobileV2Logic.current?.state.galleries.isNotEmpty == true);
          expect(firstPaneOffset, 0);
          expect(wideRootOffset, 1500);
          expect(_scroll(tester).offset, 1500);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
        quickSearchService = oldQuickSearchService;
        searchHistoryService = oldSearchHistoryService;
        galleryDownloadService = oldGalleryDownloadService;
        readProgressService = oldReadProgressService;
        styleSetting = oldStyleSetting;
        preferenceSetting = oldPreferenceSetting;
        advancedSetting = oldAdvancedSetting;
        FToast().context = toastContext;
        leftRouting = Routing();
        rightRouting = Routing();
        tester.view.reset();
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }
  testWidgets('group edits, real drag handles and stale group choices in a centered manager', (tester) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    final oldQuick = quickSearchService;
    final secondDb = AppDb();
    final second = QuickSearchService(LocalConfigService(secondDb));
    final names = ['First', 'Notes', 'River', 'Coast', 'Dunes', 'Trail'];
    final initial = jsonEncode({
      for (final name in names) name: {...SearchConfig(keyword: 'keyword $name').toJson(), 'futureField': name},
    });
    final service = quickSearchService = QuickSearchService();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(880, 720);
    Future<void> mount([Locale locale = _english]) async {
      await tester.pumpWidget(GetMaterialApp(
        key: ValueKey(locale),
        locale: locale,
        supportedLocales: [locale],
        translations: LocaleText(),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const Center(child: SizedBox(width: 278, child: QuickSearchPage())),
      ));
      await _frames(tester);
    }

    Future<void> click(Finder finder) => _click(tester, finder);
    Future<void> move(String name) => click(find.descendant(of: _row(name), matching: find.byTooltip('changeGroup'.tr)));
    Future<void> setName(String value) async {
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), value);
      await click(find.widgetWithText(TextButton, 'OK'.tr));
    }

    Future<void> groupMenu(String name, String action) async {
      await click(find.descendant(of: _row(name), matching: find.byTooltip('group'.tr)));
      await click(find.text(action.tr));
    }

    QuickSearchEntry entry(String name) => service.quickSearchEntries.singleWhere((row) => row.name == name);
    List<String> members(String group) => [
          for (final row in service.quickSearchEntries)
            if (row.group?.name == group) row.name
        ];
    Future<int> writes() async => (await pumpOperation(tester, appDb.customSelect('SELECT total_changes() AS n').getSingle())).read<int>('n');

    try {
      await pumpOperation(tester, service.initBean());
      await pumpOperation(tester, service.applyQuickSearchSnapshot(initial));
      await mount();
      final before = await writes();
      expect(tester.widgetList<Text>(find.descendant(of: find.byType(ListTile), matching: find.byType(Text))).map((w) => w.data), names);
      await move('First');
      await click(_row('quickSearchNewGroup'.tr));
      await setName('Field studies');
      await pumpUntil(tester, () => members('Field studies').isNotEmpty);
      for (final name in ['River', 'Dunes']) {
        await move(name);
        await click(find.descendant(of: find.byType(AlertDialog), matching: _row('Field studies')));
        await pumpUntil(tester, () => entry(name).group != null);
      }
      expect(await writes(), before + 3);
      expect(members('Field studies'), ['First', 'River', 'Dunes']);
      final id = entry('First').id;
      final start = tester.getCenter(find.descendant(of: _row('First'), matching: find.byIcon(Icons.drag_handle)));
      final end = tester.getCenter(find.descendant(of: _row('Dunes'), matching: find.byIcon(Icons.drag_handle))) + const Offset(0, 52);
      final drag = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
      await drag.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 150));
      await drag.moveTo(end);
      await tester.pump(const Duration(milliseconds: 400));
      await drag.up();
      await _frames(tester);
      await pumpUntil(tester, () => members('Field studies').last == 'First');
      expect(service.quickSearchEntries.map((e) => e.name), ['River', 'Notes', 'Dunes', 'Coast', 'First', 'Trail']);
      await groupMenu('Field studies', 'renameGroup');
      await setName('Notebook');
      await pumpUntil(tester, () => members('Notebook').length == 3);
      await click(_row('Notebook'));
      expect(_row('First'), findsNothing);
      final folded = await writes();
      await tester.pumpWidget(const SizedBox.shrink());
      await mount();
      expect(_row('First'), findsNothing);
      await click(_row('Notebook'));
      expect(await writes(), folded);
      expect(_row('First').hitTestable(), findsOneWidget);
      await click(find.descendant(of: _row('First'), matching: find.byTooltip('edit'.tr)));
      await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == 'quickSearchName'.tr), 'Revised');
      await click(find.widgetWithIcon(IconButton, Icons.check));
      await pumpUntil(tester, () => service.quickSearchEntries.any((e) => e.name == 'Revised'));
      expect(entry('Revised').id, id);
      expect(entry('Revised').config.keyword, 'keyword First');
      await pumpOperation(tester, second.refreshBean());
      expect(second.quickSearchGroups.single.name, 'Notebook');
      expect(second.quickSearchEntries.map((e) => (e.name, e.group)), service.quickSearchEntries.map((e) => (e.name, e.group)));

      // The chooser keeps the ID it displayed even when another connection reuses that name.
      await move('Coast');
      final oldGroup = second.quickSearchGroups.single;
      await pumpOperation(tester, second.removeQuickSearchGroup(oldGroup));
      await pumpOperation(tester, second.moveQuickSearchToNewGroup(second.quickSearchEntries.last, oldGroup.name));
      await click(find.descendant(of: find.byType(AlertDialog), matching: _row('Notebook')));
      await pumpUntil(tester, () => service.quickSearchGroups.single.id != oldGroup.id);
      expect(members('Notebook'), ['Trail']);
      expect(entry('Coast').group, isNull);
      await move('Coast');
      await click(find.descendant(of: find.byType(AlertDialog), matching: _row('Notebook')));
      await pumpUntil(tester, () => entry('Coast').group != null);
      await move('Coast');
      await click(find.descendant(of: find.byType(AlertDialog), matching: _row('quickSearchUngrouped'.tr)));
      await pumpUntil(tester, () => entry('Coast').group == null);
      final stable = await writes();
      final locales = [
        const Locale('zh', 'CN'),
        const Locale('zh', 'TW'),
        const Locale('ko', 'KR'),
        const Locale('pt', 'BR'),
        const Locale('ru', 'RU'),
        _english
      ];
      tester.view.physicalSize = const Size(360, 680);
      for (final locale in locales) {
        await mount(locale);
        await move('Coast');
        expect(_row('quickSearchNewGroup'.tr).hitTestable(), findsOneWidget);
        await click(find.widgetWithText(TextButton, 'cancel'.tr));
        await click(find.descendant(of: _row('Coast'), matching: find.byTooltip('edit'.tr)));
        await click(find.widgetWithIcon(IconButton, Icons.check));
        expect(tester.takeException(), isNull);
      }
      expect(await writes(), stable);
      await groupMenu('Notebook', 'deleteGroup');
      expect(find.text('quickSearchRemoveGroup'.trParams({'name': 'Notebook'})), findsOneWidget);
      await click(find.widgetWithText(TextButton, 'cancel'.tr));
      expect(members('Notebook'), ['Trail']);
      await groupMenu('Notebook', 'deleteGroup');
      await click(find.widgetWithText(TextButton, 'OK'.tr));
      await pumpUntil(tester, () => service.quickSearchGroups.isEmpty);
      expect(service.quickSearchEntries.map((e) => e.name), ['River', 'Notes', 'Dunes', 'Coast', 'Revised', 'Trail']);
      final stored = jsonDecode((await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.quickSearch)))!);
      expect(stored['Revised']['futureField'], 'First');
      expect(stored['Coast']['futureField'], 'Coast');

      // Reopening after an entry was moved into a folded group lands at its heading.
      await pumpOperation(
          tester,
          service.applyQuickSearchSnapshot(jsonEncode({
            for (var i = 0; i < 120; i++)
              'Entry $i': {
                ...SearchConfig(keyword: 'query $i').toJson(),
                'quickSearchEntry': {
                  'id': 'row-$i',
                  'group': {'id': i < 60 ? 'a' : 'b', 'name': i < 60 ? 'Paper' : 'Maps'}
                },
              },
          })));
      await _frames(tester);
      final extent = tester.widget<ReorderableListView>(_list).itemExtent!;
      await _jump(tester, 61 * extent);
      await click(_row('Maps'));
      await _jump(tester, 31 * extent + 7);
      expect(_row('Entry 30'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, service.moveQuickSearch(entry('Entry 30'), groupId: 'b'));
      await mount();
      expect(_row('Maps').hitTestable(), findsOneWidget);
      expect(_row('Entry 30'), findsNothing);
      expect(_scroll(tester).offset, _scroll(tester).position.maxScrollExtent);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, service.applyQuickSearchSnapshot('{}'));
      await mount();
      expect(find.text('noQuickSearches'.tr), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, secondDb.close());
      await pumpOperation(tester, fixture.close());
      await tester.pump(const Duration(seconds: 6));
      quickSearchService = oldQuick;
      tester.view.reset();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('touch layouts keep long-press reorder on the saved search name', (tester) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    final previous = quickSearchService;
    final service = quickSearchService = QuickSearchService();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    try {
      await pumpOperation(tester, service.initBean());
      await pumpOperation(
          tester,
          service.applyQuickSearchSnapshot(jsonEncode({
            for (final name in ['A', 'B', 'C', 'D']) name: SearchConfig(keyword: name),
          })));
      await tester.pumpWidget(GetMaterialApp(locale: _english, translations: LocaleText(), home: const QuickSearchPage()));
      await _frames(tester);
      expect(find.byIcon(Icons.drag_handle), findsNothing);
      final start = tester.getCenter(find.text('A'));
      final drag = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(start + const Offset(0, 110));
      await tester.pump(const Duration(milliseconds: 300));
      await drag.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 150));
      await drag.up();
      await tester.pumpAndSettle();
      await pumpUntil(tester, () => service.quickSearchEntries.last.name == 'A');
      expect(service.quickSearchEntries.map((e) => e.name), ['B', 'C', 'D', 'A']);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
      tester.view.reset();
      quickSearchService = previous;
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android), skip: !Platform.isMacOS);
}
