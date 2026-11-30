import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

const _keyword = 'title:"山海"';
const _tag = 'tag:"ink"';
const _folder = {'favcat': '3', 'f_search': _tag};
const _search = {'favcat': '3', 'f_search': '$_keyword $_tag'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all supported languages describe the site query and the loaded range', () {
    final translations = LocaleText().keys;
    expect(translations, hasLength(6));
    for (final strings in translations.values) {
      for (final key in [
        'favoriteAllFolders',
        'favoriteSiteSearch',
        'favoriteSiteOrder',
        'favoriteAllCategories',
        'favoriteLoadedCategory',
        'favoriteTitleOrder',
        'favoriteRandomMatch',
        'favoriteMorePages',
        'favoriteQueryComplete',
        'favoriteNoLoadedMatches',
      ]) {
        expect(strings[key], isNotEmpty, reason: key);
      }
      expect(RegExp(r'@\w+').allMatches(strings['favoriteLoadedRange']!).map((match) => match[0]), unorderedEquals(['@loaded', '@pages', '@shown']));
    }
  });

  testWidgets('the mobile platform keeps its original favorite toolbar and end-of-list paging', (tester) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    addTearDown(fixture.close);
    final oldUsers = userSetting;
    final oldDownloads = galleryDownloadService;
    final oldProgress = readProgressService;
    final oldAdvanced = advancedSetting;
    userSetting = UserSetting()..ipbMemberId.value = 1;
    galleryDownloadService = fixture.service;
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
    final cursors = <String?>[];
    fixture.network.page = (_, next) {
      cursors.add(next);
      return next == null ? GalleryPageInfo(galleries: [selectionGallery(42)], nextGid: '42') : GalleryPageInfo(galleries: []);
    };
    try {
      await tester.pumpWidget(const GetMaterialApp(home: FavoritePage(showTitle: true, name: 'Favorites')));
      await pumpUntil(tester, () => cursors.length == 2 && Get.find<FavoritePageLogic>().state.loadingState == LoadingState.noMore);
      expect(cursors, [null, '42']);
      expect(find.text('Favorites'), findsOneWidget);
      for (final icon in [Icons.send, Icons.sort, Icons.filter_alt_outlined]) {
        expect(find.widgetWithIcon(IconButton, icon), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('favorite-query')), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
      userSetting = oldUsers;
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      advancedSetting = oldAdvanced;
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final width in [380.0, 1240.0]) {
    testWidgets('Home favorites use site cursors with local category and title order at ${width.toInt()}px', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
      addTearDown(site.close);
      var published = false;
      var rejectPage = true;
      final nextShelfPage = Completer<String>();
      String page(List<(int, String, String)> rows, {String? prev, String? next}) => favoritePageHtml(rows, prev: prev, next: next, published: published);
      site.reply = (query) {
        if (query.isEmpty) {
          return page([for (int i = 0; i < 48; i++) (1000 + i, 'Shelf volume $i', 'Manga')], next: '1048-1');
        }
        if (query['next'] == '1048-1') {
          return nextShelfPage.future;
        }
        if (query['next'] == '1124-2') {
          return page([(1124, 'Shelf continuation', 'Non-H')]);
        }
        if (query['inline_set'] == 'fs_p') {
          published = true;
          return page([]);
        }
        if (query.containsKey('seek')) {
          return page([(901, '山海 Vol 10', 'Non-H'), (902, '山海 Vol 2', 'Non-H')], prev: '920-7', next: '710-8');
        }
        if (query['prev'] == '920-7') {
          return page([(903, '山海 Vol 2', 'Non-H')], next: 'unused');
        }
        if (query['favcat'] == '6') {
          return page([(906, 'New folder', 'Manga')]);
        }
        if (query['f_search'] != _search['f_search']) {
          return page([(900, 'Shelf preview', 'Manga')]);
        }
        if (query['next'] == '770-4' && rejectPage) {
          rejectPage = false;
          return '<p>Unrecognized response</p>';
        }
        return switch (query['next']) {
          null => page([(801, '山海 Vol 10', 'Non-H'), (802, '山海 Vol 2', 'Manga'), (803, '山海 Vol 2', 'Manga')], next: '790-5'),
          '790-5' => page([(804, '山海別巻', 'Manga')], next: '770-4'),
          '770-4' => page([], next: '730-6'),
          '730-6' => page([(805, '山海 Vol 2', 'Non-H')]),
          '710-8' => page([]),
          _ => throw StateError('Unexpected cursor $query'),
        };
      };

      final oldDownloads = galleryDownloadService;
      final oldQuickSearch = quickSearchService;
      final oldProgress = readProgressService;
      final oldStyle = styleSetting;
      final oldPreferences = preferenceSetting;
      final oldAdvanced = advancedSetting;
      final oldFavorites = favoriteSetting;
      final oldToast = FToast().context;
      galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      quickSearchService = Get.put(QuickSearchService(), permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      styleSetting = StyleSetting()
        ..layout.value = LayoutMode.desktop
        ..listMode.value = ListMode.listWithoutTags;
      preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.history;
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      favoriteSetting = FavoriteSetting()..favoriteCounts[0] = 0;
      final wide = width > 600;
      final locale = wide ? const Locale('en', 'US') : const Locale('ru', 'RU');
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        galleryDownloadService = oldDownloads;
        quickSearchService = oldQuickSearch;
        readProgressService = oldProgress;
        styleSetting = oldStyle;
        preferenceSetting = oldPreferences;
        advancedSetting = oldAdvanced;
        favoriteSetting = oldFavorites;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });

      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      Future<void> tap(Finder target) async {
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pump();
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target, kind: PointerDeviceKind.mouse);
        await frames();
      }

      final field = find.byKey(const ValueKey('favorite-query'));
      late final titleOrder = find.widgetWithText(FilterChip, 'favoriteTitleOrder'.tr, skipOffstage: false);
      Finder randomButton() => find.widgetWithIcon(IconButton, Icons.shuffle);
      Finder card(int gid) => find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.gid == gid, skipOffstage: false);
      Finder selectedRow(int position, int gid) => find.byKey(ValueKey('gallery-download-row-$position-$gid'), skipOffstage: false);
      Finder checkmark(Finder row) => find.descendant(of: row, matching: find.byIcon(Icons.check_box, skipOffstage: false), skipOffstage: false);
      final expected = <Map<String, String>>[];
      late FavoritePageLogic logic;
      final shelfList = find.descendant(of: find.byType(FavoritePage), matching: find.byType(CustomScrollView));
      Future<void> wheel(double delta) => tester.sendEventToBinding(
            PointerScrollEvent(kind: PointerDeviceKind.mouse, position: tester.getCenter(shelfList), scrollDelta: Offset(0, delta)),
          );

      Future<void> scrollDown() async {
        if (wide) {
          await wheel(640);
        } else {
          await tester.drag(shelfList, const Offset(0, -360));
        }
        await frames();
      }

      Future<void> scrollToEnd() async {
        final position = logic.state.scrollController.position;
        expect(position.extentAfter, greaterThan(3 * position.viewportDimension));
        for (int i = 0; i < 64 && position.extentAfter > 1; i++) {
          await scrollDown();
        }
        expect(position.extentAfter, lessThanOrEqualTo(1));
      }

      Future<void> received(List<Map<String, String>> requests, int pages) async {
        expected.addAll(requests);
        await pumpUntil(
            tester, () => site.queries.length >= expected.length && logic.loadedPageCount == pages && logic.state.loadingState != LoadingState.loading);
        await frames();
        expect(site.queries, expected);
      }

      Future<void> folder(int index, {bool addTag = false}) async {
        await tap(find.byTooltip('filter'.tr));
        await tap(find.text('Favorite $index'));
        if (addTag) {
          final input = find.descendant(of: find.byType(EHSearchConfigDialog), matching: find.byType(TextField));
          await tester.enterText(input, _tag);
          await tester.testTextInput.receiveAction(TextInputAction.done);
        }
        await tap(find.widgetWithIcon(IconButton, Icons.check));
      }

      Future<void> category(String name) async {
        await tap(find.byKey(const ValueKey('favorite-loaded-category')));
        await tap(find.widgetWithText(PopupMenuItem<String>, name.tr));
      }

      void range(int pages, int loaded, int shown, {bool complete = false}) {
        expect(find.textContaining('favoriteLoadedRange'.trParams({'pages': '$pages', 'loaded': '$loaded', 'shown': '$shown'})), findsOneWidget);
        expect(find.textContaining((complete ? 'favoriteQueryComplete' : 'favoriteMorePages').tr), findsOneWidget);
      }

      Future<void> openAndReturn(Finder trigger, List<int> allowed) async {
        await tap(trigger);
        final details = find.byType(DetailsPage);
        await pumpUntil(tester, () => details.evaluate().isNotEmpty && DetailsPageLogic.current?.state.galleryDetails != null);
        final opened = DetailsPageLogic.current!.state.galleryUrl;
        expect(allowed, contains(opened.gid));
        expect(site.details.map((gallery) => gallery.url), contains(opened.url));
        await tap(find.descendant(of: details, matching: find.byType(BackButton)));
        expect(field, findsOneWidget);
        expect(site.queries, expected);
      }

      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: locale,
          supportedLocales: [locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          translations: LocaleText(),
          navigatorObservers: [FullScreenPageObserver()],
          initialRoute: Routes.home,
          getPages: Routes.pages,
        ));
        await frames();
        expect(find.byType(HomePage), findsOneWidget);
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
        if (wide) {
          await tap(find.widgetWithIcon(IconButton, Icons.favorite_outline));
        } else {
          await tap(find.widgetWithIcon(IconButton, Icons.menu));
          await tap(find.widgetWithText(ListTile, 'favorite'.tr));
        }
        expect(find.byType(FavoritePage), findsOneWidget);
        logic = Get.find<FavoritePageLogic>();
        await received([{}], 1);

        tester.view.physicalSize = Size(width, 7600);
        await frames();
        expect(logic.state.scrollController.position.maxScrollExtent, 0);
        await received([], 1);
        tester.view.physicalSize = Size(width, 800);
        await frames();
        await tap(titleOrder);
        await scrollToEnd();
        await received([], 1);
        await tap(titleOrder);
        if (wide) {
          // Leaving the tab cancels paging even if its wheel animation finishes after returning.
          final position = logic.state.scrollController.position;
          for (int i = 0; i < 16 && position.extentAfter > 500; i++) {
            await wheel(position.extentAfter / 12);
            await frames();
          }
          await wheel(position.extentAfter / 3);
          expect(position.extentAfter, greaterThan(1));
          expect(position.isScrollingNotifier.value, isTrue);
          await tester.tap(find.widgetWithIcon(IconButton, Icons.history_outlined), kind: PointerDeviceKind.mouse);
          await tester.pump();
          expect(find.byType(FavoritePage), findsNothing);
          await tester.tap(find.widgetWithIcon(IconButton, Icons.favorite_outline), kind: PointerDeviceKind.mouse);
          await frames();
          expect(position.extentAfter, lessThanOrEqualTo(1));
          await received([], 1);
          await wheel(-position.pixels);
          await frames();
        } else {
          await tap(find.byKey(const ValueKey('gallery-download-select')));
          await tap(selectedRow(0, 1000));
        }
        await scrollToEnd();
        await pumpUntil(tester, () => site.queries.length == 2);
        expect(site.queries.last, {'next': '1048-1'});
        await scrollDown();
        await scrollDown();
        expect(site.queries, [{}, {'next': '1048-1'}]);
        nextShelfPage.complete(page([], next: '1124-2'));
        await received([{'next': '1048-1'}], 2);
        await tester.pump(const Duration(seconds: 5));
        await received([], 2);
        await tap(find.text('tapZoneActionNextPage'.tr));
        await received([{'next': '1124-2'}], 3);
        if (!wide) {
          await tap(find.byKey(const ValueKey('gallery-manage-favorites')));
          await tap(find.widgetWithText(ListTile, 'removeFromFavorites'.tr));
          final chosen = find.widgetWithText(ListTile, 'https://e-hentai.org/g/1000/fixture001/');
          expect(find.descendant(of: chosen, matching: find.text('Shelf volume 0')), findsOneWidget);
          await tap(find.widgetWithText(TextButton, 'cancel'.tr));
        }

        await folder(3, addTag: true);
        await received([_folder], 1);
        expect(find.text(_tag), findsOneWidget);
        await tap(find.widgetWithIcon(IconButton, Icons.sort));
        await tap(find.text('publishedTime'.tr));
        await tap(find.widgetWithText(TextButton, 'OK'.tr));
        await received([
          {'inline_set': 'fs_p'},
          _folder
        ], 1);

        await tester.enterText(field, _keyword);
        await frames();
        expect(site.queries, expected);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await received([_search], 1);
        expect(logic.state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
        range(1, 3, 3);
        await tap(titleOrder);
        expect(tester.getTopLeft(card(802)).dy, lessThan(tester.getTopLeft(card(803)).dy));
        expect(tester.getTopLeft(card(803)).dy, lessThan(tester.getTopLeft(card(801)).dy));
        await tap(titleOrder);
        expect(tester.getTopLeft(card(801)).dy, lessThan(tester.getTopLeft(card(802)).dy));
        await tap(titleOrder);
        await category('Game CG');
        range(1, 3, 0);
        expect(find.text('favoriteNoLoadedMatches'.tr), findsOneWidget);
        expect(tester.widget<IconButton>(randomButton()).onPressed, isNull);
        await tap(randomButton());
        expect(site.details, isEmpty);

        if (!wide) {
          tester.view.physicalSize = const Size(340, 570);
          tester.platformDispatcher.textScaleFactorTestValue = 1.7;
          await frames();
          expect(MediaQuery.textScalerOf(tester.element(field)).scale(10), 17);
          final list = find.descendant(of: find.byType(FavoritePage), matching: find.byType(CustomScrollView));
          await tester.drag(list, const Offset(0, -240));
          await frames();
        }
        await tap(find.text('tapZoneActionNextPage'.tr));
        await received([
          {..._search, 'next': '790-5'}
        ], 2);
        range(2, 4, 0);
        await category('Non-H');
        range(2, 4, 1);
        if (!wide) {
          tester.view.physicalSize = Size(width, 800);
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          await frames();
        }
        await openAndReturn(randomButton(), [801]);
        await tap(find.text('tapZoneActionNextPage'.tr));
        await received([
          {..._search, 'next': '770-4'}
        ], 2);
        expect(logic.state.loadingState, LoadingState.error);
        range(2, 4, 1);
        await tester.pump(const Duration(seconds: 4));
        await frames();
        await tap(find.widgetWithIcon(TextButton, Icons.refresh));
        await received([
          {..._search, 'next': '770-4'}
        ], 3);
        range(3, 4, 1);
        await tap(find.text('tapZoneActionNextPage'.tr));
        await received([
          {..._search, 'next': '730-6'}
        ], 4);
        range(4, 5, 2, complete: true);
        expect(find.text('tapZoneActionNextPage'.tr), findsNothing);
        expect(tester.getTopLeft(card(805)).dy, lessThan(tester.getTopLeft(card(801)).dy));
        await openAndReturn(card(805), [805]);
        await openAndReturn(randomButton(), [801, 805]);

        await tap(find.byTooltip('jumpToDate'.tr));
        final picker = find.byType(DatePickerDialog);
        final seek = DateFormat('yyyy-MM-dd').format(tester.widget<DatePickerDialog>(picker).initialDate!);
        await tap(find.descendant(of: picker, matching: find.text(MaterialLocalizations.of(tester.element(picker)).okButtonLabel)));
        await received([
          {..._search, 'seek': seek}
        ], 1);
        await tap(find.byKey(const ValueKey('gallery-download-select')));
        await tap(selectedRow(1, 902));
        await tap(find.text('tapZoneActionPrevPage'.tr));
        await received([
          {..._search, 'prev': '920-7'}
        ], 2);
        expect(tester.getTopLeft(selectedRow(-1, 903)).dy, lessThan(tester.getTopLeft(selectedRow(1, 902)).dy));
        expect(checkmark(selectedRow(1, 902)), findsOneWidget);
        await tester.enterText(field, 'draft before resize');
        preferenceSetting.defaultTab.value = TabBarIconNameEnum.favorite;
        tester.view.physicalSize = Size(wide ? 380 : 1240, 800);
        await frames();
        expect(styleSetting.actualLayout, wide ? LayoutMode.mobileV2 : LayoutMode.desktop);
        expect(tester.widget<TextField>(field).controller!.text, 'draft before resize');
        expect(logic.state.searchConfig.keyword, _keyword);
        styleSetting.listMode.value = ListMode.waterfallFlowMedium;
        await frames();
        expect(checkmark(selectedRow(1, 902)), findsOneWidget);
        await tap(find.text('tapZoneActionNextPage'.tr));
        await received([
          {..._search, 'next': '710-8'}
        ], 3);
        await tap(find.byKey(const ValueKey('gallery-download-confirm')));
        await tap(find.descendant(of: find.byType(EHDownloadDialog), matching: find.text('OK'.tr)));
        final receipt = find.byKey(const ValueKey('gallery-download-result-0-902'));
        await pumpUntil(tester, () => receipt.evaluate().isNotEmpty);
        expect(find.descendant(of: receipt, matching: find.textContaining('addedToDownloads'.tr)), findsOneWidget);
        expect(site.metadata, [
          [902]
        ]);
        final saved = (await pumpOperation(tester, GalleryDao.selectGalleries())).single;
        expect((saved.gid, saved.galleryUrl), (902, 'https://e-hentai.org/g/902/fixture001/'));
        await tap(find.byTooltip(MaterialLocalizations.of(tester.element(receipt)).closeButtonTooltip));

        await tap(find.descendant(of: field, matching: find.byTooltip('clearKey'.tr)));
        await received([_folder], 1);
        expect(find.text(_tag), findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(logic.state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
        expect(find.byTooltip(['favoriteSiteOrder'.tr, 'publishedTime'.tr].join(' · ')), findsOneWidget);
        expect(find.text('Favorite 3'), findsOneWidget);
        range(1, 1, 0, complete: true);
        await folder(6);
        await received([
          {..._folder, 'favcat': '6'}
        ], 1);
        expect(tester.widget<IconButton>(randomButton()).onPressed, isNull);
        await category('favoriteAllCategories');
        await openAndReturn(randomButton(), [906]);
        expect(site.queries, expected);
        expect(site.details.map((gallery) => gallery.gid), [801, 805, 906]);
        expect(tester.takeException(), isNull);
      } finally {
        if (!nextShelfPage.isCompleted) {
          nextShelfPage.complete(page([]));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
