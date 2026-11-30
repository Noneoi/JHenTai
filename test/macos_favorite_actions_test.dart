import 'dart:async';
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
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';

import 'fixtures/favorite_form.dart';
import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

const _normal = 'fixture001';
const _other = 'fixture002';
const _note = '  Notes & <文字> + café\n🐈  ';

class _Shelf {
  final entries = <(int, String), ({int category, String note})>{
    (71, _normal): (category: 2, note: _note),
    (74, _normal): (category: 2, note: 'second note'),
    (76, _normal): (category: 9, note: 'popular note'),
  };
  final reads = <(int, String)>[];
  final posts = <(int, String, String)>[];
  Completer<void>? holdRead;
  Completer<void>? holdPost;
  var loseNextReceipt = false;
  var hideNextNote = false;
  var published = false;

  List<int> get counts {
    final count = List.filled(10, 0);
    for (final item in entries.values) {
      count[item.category]++;
    }
    return count;
  }

  String favorites(Map<String, String> query) {
    if (query['inline_set'] == 'fs_p') {
      published = true;
    }
    final rows = switch (query['prev']) {
      '905' => [(75, 'Volume 1', 'Non-H')],
      _ => [(71, 'Volume 10', 'Non-H'), (74, 'Volume 2', 'Non-H'), (73, 'Other type', 'Manga')],
    };
    final page = favoritePageHtml(rows, prev: query['prev'] == null ? '905' : null, published: published);
    final stats = counts;
    return page.replaceFirst(
        '<div class="fp">Sample folder</div>',
        [
          for (var i = 0; i < 10; i++) '<div class="fp"><div>${stats[i]}</div><div>Shelf $i</div></div>',
          '<div class="fp"><div>0</div><div>All</div></div>',
        ].join());
  }

  String search(Map<String, String> query) {
    if (query['f_search'] == 'many') {
      return favoritePageHtml([for (var i = 0; i < 26; i++) (100 + i, 'Issue $i', 'Manga')]);
    }
    if (query['f_search'] == 'blocked') {
      return favoritePageHtml([(99, 'Hidden', 'Manga')]);
    }
    if (query['f_search'] == 'replacement') {
      return favoritePageHtml([(71, 'New result with the same GID', 'Manga')], tokenAt: (_) => _other);
    }
    return favoritePageHtml([
      (71, 'Notebook', 'Non-H'),
      (72, 'First listing', 'Manga'),
      (72, 'Repeated listing', 'Manga'),
      (71, 'Different token', 'Manga'),
    ], tokenAt: (i) => i == 3 ? _other : _normal);
  }

  Future<bool> popup(HttpRequest request) async {
    expectSync(request.cookies.map((c) => (c.name, c.value)), contains(('ipb_pass_hash', 'synthetic-fixture-hash')));
    final query = request.uri.queryParameters;
    expectSync(query['act'], 'addfav');
    final gid = int.parse(query['gid']!);
    final token = query['t']!;
    final key = (gid, token);
    final gallery = GalleryUrl(isEH: true, gid: gid, token: token);
    if (request.method == 'GET') {
      reads.add(key);
      await holdRead?.future;
      request.response.write(favoritePopupHtml(gallery, entries[key], omitNote: hideNextNote));
      hideNextNote = false;
      return false;
    }
    expectSync(request.method, 'POST');
    expectSync(request.headers.contentType?.mimeType, 'application/x-www-form-urlencoded');
    final fields = Uri.splitQueryString(await utf8.decoder.bind(request).join());
    expectSync(fields.keys, unorderedEquals(['favcat', 'favnote', 'apply', 'update']));
    final category = fields['favcat']!;
    posts.add((gid, token, category));
    if (category == 'favdel') {
      entries.remove(key);
    } else {
      entries[key] = (category: int.parse(category), note: fields['favnote']!);
    }
    await holdPost?.future;
    if (loseNextReceipt) {
      loseNextReceipt = false;
      hideNextNote = true;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.destroy();
      return true;
    }
    request.response.write('<script>window.close();</script>');
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('favorite actions and outcomes are translated in every supported locale', () {
    final strings = LocaleText().keys;
    expect(strings.length, 6);
    for (final locale in strings.values) {
      for (final key in [
        'selectGalleries',
        'chooseFavoriteFolder',
        'manageFavorites',
        'addToFavoriteFolder',
        'moveToFavoriteFolder',
        'removeFromFavorites',
        'favoriteChangeResults',
        'favoriteUnchanged',
        'favoriteUnverified',
        'verifyFavoriteStatus',
        'previousFavoriteChange',
        'favoriteSourceChanged',
        'favoriteInOtherFolder',
        'notInFavorites',
        'favoriteStateChanged',
        'favoriteAccessDenied',
        'favoriteQuotaReached',
        'favoriteRateLimited',
        'favoriteFormUnavailable',
        'favoriteConnectionFailed',
        'favoriteStopped',
        'favoriteStopRemaining',
      ]) {
        expect(locale[key], isNotEmpty, reason: key);
      }
      expect(locale['favoriteSelectionLimit'], contains('@limit'));
      expect(locale['confirmRemoveFavorites'], contains('@count'));
    }
  });

  for (final width in [380.0, 1240.0]) {
    testWidgets('Home checks favorite changes, guards the source and reopens an unknown receipt at ${width.toInt()}px', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
      addTearDown(site.close);
      final shelf = _Shelf();
      site
        ..popup = shelf.popup
        ..popular = favoritePageHtml([(76, 'Weekly notebook', 'Manga')])
        ..reply = shelf.favorites
        ..search = shelf.search;

      final oldDownloads = galleryDownloadService;
      final oldQuickSearch = quickSearchService;
      final oldHistory = searchHistoryService;
      final oldProgress = readProgressService;
      final oldStyle = styleSetting;
      final oldPrefs = preferenceSetting;
      final oldAdvanced = advancedSetting;
      final oldFavorites = favoriteSetting;
      final oldBlock = localBlockRuleService;
      final oldToast = FToast().context;
      styleSetting = StyleSetting()
        ..layout.value = LayoutMode.desktop
        ..listMode.value = ListMode.listWithoutTags;
      preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.history;
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      favoriteSetting = FavoriteSetting();
      localBlockRuleService = LocalBlockRuleService();
      final wide = width > 600;
      final locale = wide ? const Locale('en', 'US') : const Locale('ru', 'RU');
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        galleryDownloadService = oldDownloads;
        quickSearchService = oldQuickSearch;
        searchHistoryService = oldHistory;
        readProgressService = oldProgress;
        styleSetting = oldStyle;
        preferenceSetting = oldPrefs;
        advancedSetting = oldAdvanced;
        favoriteSetting = oldFavorites;
        localBlockRuleService = oldBlock;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });

      Finder key(String id) => find.byKey(ValueKey(id), skipOffstage: false);
      Finder button(int index, int gid) => key('gallery-favorite-card-$index-$gid');
      Finder row(int index, int gid) => key('gallery-download-row-$index-$gid');
      final select = find.byKey(const ValueKey('gallery-download-select'));
      final manage = find.byKey(const ValueKey('gallery-manage-favorites'));
      final dialog = find.byType(AlertDialog);
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      Future<void> click(Finder target) async {
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
        await frames();
      }

      Future<void> mountWindow() async {
        galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
        Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
        Get.put<SuperResolutionService>(superResolutionService, permanent: true);
        readProgressService = Get.put(ReadProgressService(), permanent: true);
        quickSearchService = Get.put(QuickSearchService(), permanent: true);
        searchHistoryService = SearchHistoryService();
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
      }

      Future<void> openTab(String name, IconData icon) async {
        if (wide) {
          await click(find.widgetWithIcon(IconButton, icon).first);
        } else {
          await click(find.widgetWithIcon(IconButton, Icons.menu).first);
          await click(find.widgetWithText(ListTile, name.tr));
        }
      }

      Future<void> search(String query) async {
        final field = wide ? key('macos-search-input') : find.byType(TextField).first;
        await tester.enterText(field, query);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await frames();
      }

      void status(int index, int gid, String label) {
        expect(find.descendant(of: key('favorite-result-$index-$gid'), matching: find.textContaining(label.tr)), findsOneWidget);
      }

      Future<void> results() async {
        await pumpUntil(
            tester, () => find.text('favoriteChangeResults'.tr).evaluate().isNotEmpty && find.byType(LinearProgressIndicator).hitTestable().evaluate().isEmpty);
        await frames();
      }

      Future<void> closeResult() => click(find.widgetWithText(TextButton, MaterialLocalizations.of(tester.element(dialog)).closeButtonLabel));
      Future<void> action(String label) async {
        await click(manage);
        await click(find.widgetWithText(ListTile, label.tr));
      }

      try {
        const localTag = TagData(namespace: 'artist', key: 'field notes');
        await pumpOperation(tester, localTagSubscriptionService.add(localTag));
        await localBlockRuleService.doInitBean();
        final rule = await pumpOperation(
            tester,
            localBlockRuleService.upsertBlockRule(
              LocalBlockRule(
                  groupId: 'hidden',
                  target: LocalBlockTargetEnum.gallery,
                  attribute: LocalBlockAttributeEnum.gid,
                  pattern: LocalBlockPatternEnum.equal,
                  expression: '99'),
            ));
        expect(rule.success, isTrue);
        expect(ehRequest.favoriteSession, isNotNull);
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        expect(site.queries, [{}]);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await mountWindow();
        await openTab('popular', Icons.whatshot_outlined);
        await pumpUntil(tester, () => button(0, 76).hitTestable().evaluate().isNotEmpty);
        expect(select, findsNothing);
        await click(button(0, 76));
        await click(key('favorite-target-9'));
        await results();
        status(0, 76, 'favoriteUnchanged');
        expect(shelf.posts, isEmpty);
        await closeResult();
        await openTab('search', Icons.search);
        await search('notebooks');
        await pumpUntil(tester, () => button(0, 71).hitTestable().evaluate().isNotEmpty);
        final BasePageLogic searchLogic = wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
        // The desktop workspace drops exact duplicate addresses during publication.
        expect(searchLogic.visibleGalleries, hasLength(wide ? 3 : 4));
        expect(key('macos-search-download-71').hitTestable(), findsWidgets);
        expect(shelf.reads, [(76, _normal)]);

        // Activate the card's folder button with the keyboard without opening its details.
        final folderIcon = find.descendant(of: button(0, 71), matching: find.byIcon(Icons.folder_special_outlined, skipOffstage: false), skipOffstage: false);
        Focus.of(tester.element(folderIcon)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await frames();
        expect(dialog, findsOneWidget);
        expect(shelf.reads, [(76, _normal)]);
        await click(key('favorite-target-5'));
        await results();
        status(0, 71, 'success');
        expect(shelf.posts, [(71, _normal, '5')]);
        expect(shelf.entries[(71, _normal)], (category: 5, note: _note));
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, 5);
        expect(searchLogic.visibleGalleries.last.favoriteTagIndex, isNull);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();
        expect(site.details, isEmpty);
        styleSetting.listMode.value = ListMode.waterfallFlowSmall;
        styleSetting.crossAxisCountInWaterFallFlow.value = 6;
        await frames();
        final download = key('macos-search-download-71').hitTestable().first;
        expect(tester.getRect(button(0, 71)).overlaps(tester.getRect(download)), isFalse);
        await click(button(0, 71));
        await click(key('favorite-target-5'));
        await results();
        status(0, 71, 'favoriteUnchanged');
        expect(shelf.posts.length, 1);
        await closeResult();
        styleSetting.crossAxisCountInWaterFallFlow.value = null;
        styleSetting.listMode.value = ListMode.listWithoutTags;
        await frames();

        await click(select);
        expect(button(0, 71), findsNothing);
        for (final (index, gallery) in searchLogic.visibleGalleries.indexed) {
          await click(row(index, gallery.gid));
        }
        await action('addToFavoriteFolder');
        await click(key('favorite-target-3'));
        await results();
        status(0, 71, 'failed');
        status(0, 71, 'favoriteInOtherFolder');
        status(1, 72, 'success');
        if (!wide) {
          status(2, 72, 'galleryNotSubmitted');
          status(2, 72, 'duplicateGallerySelection');
        }
        status(wide ? 2 : 3, 71, 'success');
        expect(shelf.posts, [(71, _normal, '5'), (72, _normal, '3'), (71, _other, '3')]);
        expect(searchLogic.visibleGalleries.map((row) => row.favoriteTagIndex), [5, 3, if (!wide) 3, 3]);
        await closeResult();

        await click(select);
        await click(row(1, 72));
        await action('removeFromFavorites');
        expect(find.text('confirmRemoveFavorites'.trParams({'count': '1'})), findsOneWidget);
        final readsBeforeCancel = shelf.reads.length;
        await click(find.widgetWithText(TextButton, 'cancel'.tr));
        expect(shelf.reads.length, readsBeforeCancel);
        expect(shelf.posts.length, 3);
        await action('removeFromFavorites');
        await click(find.widgetWithText(FilledButton, 'removeFromFavorites'.tr));
        await results();
        status(0, 72, 'success');
        expect(shelf.posts.last, (72, _normal, 'favdel'));
        expect(searchLogic.visibleGalleries.map((row) => row.favoriteTagIndex), [5, null, if (!wide) null, 3]);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();

        // Replacing the query during preflight must cancel before a POST to either token.
        shelf.holdRead = Completer();
        final beforeHold = shelf.reads.length;
        await click(button(0, 71));
        await click(key('favorite-target-4'));
        await pumpUntil(tester, () => shelf.reads.length > beforeHold);
        searchLogic.state.searchConfig.keyword = 'replacement';
        final replacement = searchLogic.handleClearAndRefresh();
        await frames();
        shelf.holdRead!.complete();
        shelf.holdRead = null;
        await pumpOperation(tester, replacement);
        await frames();
        expect(dialog, findsNothing);
        expect(searchLogic.visibleGalleries.single.galleryUrl.token, _other);
        expect(searchLogic.visibleGalleries.single.favoriteTagIndex, isNull);
        expect(shelf.posts.length, 4);

        await click(button(0, 71));
        Future<void> signIn(int id, String hash) async {
          await pumpOperation(tester, ehRequest.storeEHCookies([Cookie('ipb_member_id', '$id'), Cookie('ipb_pass_hash', hash)]));
          userSetting.ipbMemberId.value = id;
          userSetting.ipbPassHash.value = hash;
          await frames();
          expect(ehRequest.favoriteSession, isNotNull);
        }

        await signIn(992, 'second-fixture-hash');
        await frames();
        expect(dialog, findsNothing);
        await signIn(991, 'synthetic-fixture-hash');
        await click(button(0, 71));
        ehSetting.site.value = 'EX';
        await frames();
        expect(dialog, findsNothing);
        ehSetting.site.value = 'EH';
        await frames();
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(shelf.posts.length, 4);
        await search('blocked');
        await pumpUntil(tester, () => searchLogic.visibleGalleries.firstOrNull?.blockedByLocalRules == true);
        await frames();
        expect(button(0, 99), findsNothing);
        await click(select);
        expect(row(0, 99), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await frames();

        if (!wide) {
          styleSetting.listMode.value = ListMode.waterfallFlowSmall;
          styleSetting.crossAxisCountInWaterFallFlow.value = 6;
          await search('many');
          await pumpUntil(tester, () => searchLogic.visibleGalleries.length == 26);
          await frames();
          await click(select);
          for (var i = 0; i < 25; i++) {
            await click(row(i, 100 + i));
          }
          await click(manage);
          expect(find.widgetWithText(ListTile, 'addToFavoriteFolder'.tr), findsOneWidget);
          await click(find.widgetWithText(TextButton, 'cancel'.tr));
          await click(row(25, 125));
          await click(manage);
          expect(find.text('favoriteSelectionLimit'.trParams({'limit': '25'})), findsOneWidget);
          expect(find.widgetWithText(ListTile, 'addToFavoriteFolder'.tr), findsNothing);
          expect(shelf.posts.length, 4);
          await click(find.widgetWithText(TextButton, 'cancel'.tr));
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          styleSetting.crossAxisCountInWaterFallFlow.value = null;
          styleSetting.listMode.value = ListMode.listWithoutTags;
          await frames();
        }

        await search('notebooks');
        await pumpUntil(tester, () => button(0, 71).hitTestable().evaluate().isNotEmpty);
        shelf.loseNextReceipt = true;
        await click(button(0, 71));
        await click(key('favorite-target-6'));
        await results();
        status(0, 71, 'favoriteUnverified');
        expect(shelf.posts.length, 5);
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, isNull);
        expect(favoriteSetting.favoriteCounts[6], 0);
        await closeResult();

        // Recreate the entire window, including its navigator and source controllers.
        final oldNavigator = Get.key.currentState;
        final oldService = ehRequest.favoriteWrites;
        await tester.pumpWidget(const SizedBox.shrink());
        Get.reset();
        leftRouting = Routing();
        rightRouting = Routing();
        await mountWindow();
        expect(identical(Get.key.currentState, oldNavigator), isFalse);
        expect(ehRequest.favoriteWrites, same(oldService));
        await openTab('favorite', Icons.favorite_outline);
        final favorites = Get.find<FavoritePageLogic>();
        await pumpUntil(tester, () => button(0, 71).hitTestable().evaluate().isNotEmpty);
        final beforeVerify = shelf.reads.length;
        await click(button(0, 71));
        status(0, 71, 'previousFavoriteChange');
        expect(key('favorite-target-6'), findsNothing);
        await click(find.widgetWithText(TextButton, 'verifyFavoriteStatus'.tr));
        await results();
        status(0, 71, 'success');
        expect(shelf.reads.length, beforeVerify + 1);
        expect(shelf.posts.length, 5);
        expect(favorites.visibleGalleries.first.favoriteTagIndex, 6);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();

        if (!wide) {
          preferenceSetting.defaultTab.value = TabBarIconNameEnum.favorite;
          await click(button(0, 71));
          tester.view.physicalSize = const Size(1240, 800);
          await frames();
          expect(styleSetting.actualLayout, LayoutMode.desktop);
          expect(dialog, findsNothing);
          tester.view.physicalSize = Size(width, 800);
          await frames();
          expect(styleSetting.actualLayout, LayoutMode.mobileV2);
          expect(shelf.posts.length, 5);
        }

        await click(select);
        await click(row(0, 71));
        await action('removeFromFavorites');
        await pumpOperation(tester, favorites.setFavoriteSortOrder(FavoriteSortOrder.publishedTime));
        await frames();
        expect(dialog, findsNothing);
        expect(favorites.state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
        expect(shelf.posts.length, 5);
        await click(key('favorite-loaded-category'));
        await click(find.widgetWithText(PopupMenuItem<String>, 'Non-H'.tr));
        await click(select);
        await click(row(1, 74));
        await click(find.widgetWithText(FilterChip, 'favoriteTitleOrder'.tr));
        await click(find.text('tapZoneActionPrevPage'.tr));
        await pumpUntil(tester, () => favorites.loadedPageCount == 2);
        await frames();
        expect(favorites.visibleGalleries.map((row) => row.gid), [75, 74, 71]);
        Finder mark(Finder tile, IconData icon) => find.descendant(of: tile, matching: find.byIcon(icon, skipOffstage: false), skipOffstage: false);
        expect(mark(row(-1, 75), Icons.check_box_outline_blank), findsOneWidget);
        expect(mark(row(1, 74), Icons.check_box), findsOneWidget);
        expect(row(2, 73), findsNothing);
        await click(row(0, 71));
        if (!wide) {
          tester.view.physicalSize = const Size(340, 650);
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          await frames();
        }
        await action('moveToFavoriteFolder');
        shelf.holdPost = Completer();
        await click(key('favorite-target-8'));
        await pumpUntil(tester, () => shelf.posts.length == 6);
        if (wide) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await frames();
        } else {
          await click(find.widgetWithText(TextButton, 'favoriteStopRemaining'.tr));
        }
        shelf.holdPost!.complete();
        shelf.holdPost = null;
        await results();
        status(0, 74, 'success');
        status(1, 71, 'galleryNotSubmitted');
        expect(shelf.posts.last, (74, _normal, '8'));
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(shelf.entries[(74, _normal)], (category: 8, note: 'second note'));
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(shelf.posts, [(71, _normal, '5'), (72, _normal, '3'), (71, _other, '3'), (72, _normal, 'favdel'), (71, _normal, '6'), (74, _normal, '8')]);
        await closeResult();
        await click(select);
        await click(row(1, 74));
        await click(row(0, 71));
        await action('moveToFavoriteFolder');
        shelf.holdPost = Completer();
        await click(key('favorite-target-4'));
        await pumpUntil(tester, () => shelf.posts.length == 7);
        final confirmed = ehRequest.favoriteWrites.changes.firstWhere((change) => change.item.gallery.gid == 74 && change.item.category == 4);
        if (wide) {
          final home = Get.find<DesktopLayoutPageLogic>();
          home.handleTapTabBarButton(home.state.icons.indexWhere((icon) => icon.routeName == Routes.history));
        } else {
          Get.find<MobileLayoutPageV2Logic>().handleTapTabBarButtonByRouteName(Routes.history);
        }
        await frames();
        expect(dialog, findsNothing);
        shelf.holdPost!.complete();
        shelf.holdPost = null;
        await pumpOperation(tester, confirmed);
        await frames();
        expect(shelf.posts.length, 7);
        expect(await pumpOperation(tester, localTagSubscriptionService.listTags()), [localTag]);
        expect(shelf.posts.last, (74, _normal, '4'));
        expect(
            shelf.reads,
            unorderedEquals([
              (76, _normal),
              ...List.filled(8, (71, _normal)),
              ...List.filled(2, (71, _other)),
              ...List.filled(4, (72, _normal)),
              ...List.filled(4, (74, _normal)),
            ]));
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(site.details, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        shelf.holdRead?.complete();
        shelf.holdPost?.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
