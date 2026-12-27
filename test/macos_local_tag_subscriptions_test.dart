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
import 'package:jhentai/src/database/dao/tag_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/local_tag_subscriptions/local_tag_subscriptions_page.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_tag.dart';
import 'package:jhentai/src/widget/eh_tag_dialog.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _artist = TagData(namespace: 'artist', key: 'field notes', tagName: '田野手记', translatedNamespace: '作者');
const _group = TagData(namespace: 'group', key: 'field notes');
const _combined = r'artist:"field notes$" group:"field notes$"';

Future<void> _tabTo(WidgetTester tester, Finder target) async {
  final element = tester.element(target);
  for (int i = 0; i < 100; i++) {
    final focus = FocusManager.instance.primaryFocus?.context;
    bool found = focus == element;
    focus?.visitAncestorElements((ancestor) {
      found |= ancestor == element;
      return !found;
    });
    if (found) {
      return;
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  fail('Keyboard focus did not reach $target');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  test('all six locales label local subscriptions, query limits and selection counts', () {
    final dictionaries = LocaleText().keys;
    expect(dictionaries.length, 6);
    for (final strings in dictionaries.values) {
      for (final key in [
        'localTagSubscriptions',
        'localTagSubscribe',
        'localTagRemove',
        'localTagEmpty',
        'localTagLoadFailed',
        'localTagRetryLoad',
        'localTagUpdateFailed',
        'localTagInvalid'
      ]) {
        expect(strings[key], isNotEmpty, reason: key);
      }
      expect(strings['localTagSearchSelected'], contains('@count'));
      expect(strings['localTagTooMany'], contains('@limit'));
      expect(strings['localTagQueryTooLong'], contains('@limit'));
    }
  });

  for (final width in [380.0, 1240.0]) {
    testWidgets('Home saves detail tags offline and searches only the selected original keys at ${width.toInt()}px', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
      addTearDown(site.close);
      final wide = width > 600;
      final locale = wide ? const Locale('zh', 'CN') : const Locale('ru', 'RU');
      final searches = <Map<String, String>>[];
      final firstResults = Completer<String>();
      const resultTitle = 'Result from the selected tags';
      final results = favoritePageHtml([(91, resultTitle, 'Non-H')]);
      site.popular = favoritePageHtml([(81, 'Field notebook', 'Non-H')]);
      site.detail = (gallery) =>
          detailPageHtml(gallery, pages: 2) +
          '''
<div id="taglist"><table><tbody><tr><td class="tc">artist:</td><td>
  <div class="gt" id="td_artist:field_notes"><a>field notes</a></div>
</td></tr><tr><td class="tc">group:</td><td>
  <div class="gt" id="td_group:field_notes"><a>field notes</a></div>
  <div class="gt" id="td_group:bad+key"><a>bad+key</a></div>
</td></tr></tbody></table></div>''';
      site.search = (query) {
        searches.add(query);
        if (searches.length == 1) {
          return firstResults.future;
        }
        return results;
      };
      site.myTags = (request) async {
        expectSync(request.uri.queryParameters, {'tagset': '2'});
        if (request.method == 'POST') {
          final fields = Uri.splitQueryString(await utf8.decoder.bind(request).join());
          expectSync(fields['tagname_new'], 'group:field notes');
          expectSync(fields['tagwatch_new'], 'on');
          return '<p>Saved</p>';
        }
        expectSync(request.method, 'GET');
        return '''<div id="outer"><div></div><script>var apikey = "fixture";</script></div>
<div id="usertags_outer"><div id="usertag_2"><span id="tagpreview_2" title="group:field notes"></span>
<input id="tagwatch_2" checked><input id="tagweight_2" value="10"></div></div>''';
      };

      final oldDownloads = galleryDownloadService;
      final oldProgress = readProgressService;
      final oldQuick = quickSearchService;
      final oldHistory = searchHistoryService;
      final oldTranslations = tagTranslationService;
      final oldPreferences = preferenceSetting;
      final oldStyle = styleSetting;
      final oldAdvanced = advancedSetting;
      final oldTags = myTagsSetting;
      final oldFavorites = favoriteSetting;
      final oldToast = FToast().context;
      final watched = WatchedTag(tagId: 1, tagData: _artist, watched: true, hidden: false, weight: 10);
      myTagsSetting = MyTagsSetting()..onlineTags[1] = (enable: true, tagSetBackGroundColor: null, tags: [watched]);
      favoriteSetting = FavoriteSetting();
      final originalCounts = List.of(favoriteSetting.favoriteCounts);
      styleSetting = StyleSetting()
        ..layout.value = LayoutMode.desktop
        ..listMode.value = ListMode.listWithoutTags;
      preferenceSetting = PreferenceSetting()
        ..defaultTab.value = TabBarIconNameEnum.popular
        ..enableDefaultTagSet.value = true
        ..enableTagZHTranslation.value = true;
      userSetting.defaultTagSetNo.value = 2;
      tagTranslationService = TagTranslationService()..loadingState.value = LoadingState.success;
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        galleryDownloadService = oldDownloads;
        readProgressService = oldProgress;
        quickSearchService = oldQuick;
        searchHistoryService = oldHistory;
        tagTranslationService = oldTranslations;
        preferenceSetting = oldPreferences;
        styleSetting = oldStyle;
        advancedSetting = oldAdvanced;
        myTagsSetting = oldTags;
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

      Future<void> click(Finder target) async {
        await pumpUntil(tester, () => target.evaluate().length == 1);
        await tester.ensureVisible(target);
        await tester.pump();
        await pumpUntil(tester, () => target.hitTestable().evaluate().length == 1);
        await tester.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
        await frames();
      }

      Future<void> mountHome() async {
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

      final dialog = find.byType(EHTagDialog);
      Finder button(String key) => find.widgetWithText(TextButton, key.tr);
      Finder chip(String label) => find.widgetWithText(EHTag, label);
      Finder row(TagData tag) => find.byKey(ValueKey('${tag.namespace}:${tag.key}'));
      Finder checkbox(TagData tag) => find.descendant(of: row(tag), matching: find.byType(CheckboxListTile));
      final search = find.byType(FilledButton);
      Future<void> openList() async {
        if (wide) {
          final icon = find.widgetWithIcon(IconButton, Icons.local_offer_outlined);
          final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await pointer.moveTo(tester.getCenter(icon));
          await tester.pump(const Duration(seconds: 1));
          expect(find.text('localTagSubscriptions'.tr), findsOneWidget);
          expect(find.byTooltip('localTagSubscriptions'.tr), findsNothing);
          await click(icon);
          expect(find.widgetWithIcon(IconButton, Icons.local_offer), findsOneWidget);
          expect(isRouteAtTop(Routes.localTagSubscriptions), isTrue);
          expect(Navigator.of(tester.element(find.byType(LocalTagSubscriptionsPage))), same(Get.nestedKey(left)!.currentState));
        } else {
          await click(find.widgetWithIcon(IconButton, Icons.menu));
          await click(find.widgetWithText(ListTile, 'localTagSubscriptions'.tr));
        }
        expect(find.byType(LocalTagSubscriptionsPage), findsOneWidget);
        await pumpUntil(tester, () => row(_artist).evaluate().isNotEmpty);
      }

      Future<void> openTag(String label, {bool byKeyboard = false}) async {
        final tag = chip(label);
        await tester.ensureVisible(tag);
        await frames();
        if (byKeyboard) {
          await _tabTo(tester, tag);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.f10);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        } else {
          await tester.tap(tag, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
        }
        await frames();
        expect(dialog, findsOneWidget);
      }

      Future<void> change(String action, String next, {bool byKeyboard = false}) async {
        final target = button(action);
        await pumpUntil(tester, () => target.evaluate().length == 1 && tester.widget<TextButton>(target).onPressed != null);
        if (byKeyboard) {
          await _tabTo(tester, target);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await click(target);
        }
        await pumpUntil(tester, () => button(next).evaluate().length == 1);
      }

      Future<void> closeDialog() => click(find.descendant(of: dialog, matching: find.widgetWithIcon(IconButton, Icons.close)));
      try {
        await pumpOperation(tester, TagDao.insertTag(_artist));
        await mountHome();
        await click(find.byType(EHGalleryListCard, skipOffstage: false));
        await pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.success);
        await frames();
        expect(DetailsPageLogic.current!.state.galleryDetails!.tags['artist']!.single.tagData.tagName, _artist.tagName);
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
        expect(site.details.single.gid, 81);
        var baseline = List.of(site.requests);
        site.offline = true;
        await openTag(_artist.tagName!);
        expect(find.text('tagActionFollow'.tr), findsOneWidget);
        expect(find.text('tagActionHide'.tr), findsNothing);
        await change('localTagSubscribe', 'localTagRemove', byKeyboard: true);
        await change('localTagRemove', 'localTagSubscribe');
        await change('localTagSubscribe', 'localTagRemove');
        await closeDialog();
        expect(find.text('localTagUpdateFailed'.tr), findsNothing);
        final originalDetail = DetailsPageLogic.current;
        if (wide) {
          await openList();
          expect(rightRouting.current, Routes.details);
          expect(DetailsPageLogic.current, same(originalDetail));
          await click(checkbox(_artist));
          expect(row(_group), findsNothing);
          // Lazily inserting the preceding tab must keep this list's selection.
          await click(find.widgetWithIcon(IconButton, Icons.bookmarks_outlined));
          expect(isRouteAtTop(Routes.readLater), isTrue);
          expect(DetailsPageLogic.current, same(originalDetail));
          await openList();
          expect(tester.widget<CheckboxListTile>(checkbox(_artist)).value, isTrue);
        }
        await openTag(_group.key, byKeyboard: true);
        expect(find.text('tagActionHide'.tr), findsOneWidget);
        expect(site.requests, baseline);
        site.offline = false;
        await click(button('tagActionFollow'));
        await pumpUntil(tester, () => myTagsSetting.onlineTags[2]?.tags.singleOrNull?.watched == true);
        expect(site.requests.skip(baseline.length), [('POST', '/mytags'), ('GET', '/mytags')]);
        expect(await pumpOperation(tester, localTagSubscriptionService.contains(_group)), isFalse);
        baseline = List.of(site.requests);
        site.offline = true;
        await change('localTagSubscribe', 'localTagRemove');
        await closeDialog();
        if (wide) {
          await pumpUntil(tester, () => row(_group).evaluate().isNotEmpty);
          expect(tester.widget<CheckboxListTile>(checkbox(_artist)).value, isTrue);
          expect(DetailsPageLogic.current, same(originalDetail));
        }
        await openTag('bad+key');
        await pumpUntil(tester, () => find.text('localTagInvalid'.tr).evaluate().isNotEmpty);
        expect(button('localTagSubscribe'), findsNothing);
        await closeDialog();
        expect(myTagsSetting.onlineTags[1]!.tags, [watched]);
        expect(myTagsSetting.onlineTags[2]!.tags.single.tagData.key, _group.key);
        expect(watched.watched, isTrue);
        expect(favoriteSetting.favoriteCounts, originalCounts);
        expect(site.requests, baseline);

        // A fresh window and SQLite connection can manage subscriptions while signed out.
        await tester.pumpWidget(const SizedBox.shrink());
        Get.reset();
        await pumpOperation(tester, appDb.close());
        appDb = AppDb();
        userSetting.ipbMemberId.value = null;
        userSetting.ipbPassHash.value = null;
        await pumpOperation(tester, ehRequest.removeAllCookies());
        site.expectSignedIn = false;
        preferenceSetting.defaultTab.value = TabBarIconNameEnum.history;
        await mountHome();
        expect(userSetting.hasLoggedIn(), isFalse);
        await openList();
        expect(find.text('作者:田野手记'), findsOneWidget);
        expect(find.text('artist:field notes'), findsOneWidget);
        expect(find.text('group:field notes'), findsOneWidget);
        expect(tester.widget<FilledButton>(search).onPressed, isNull);
        await _tabTo(tester, checkbox(_artist));
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await frames();
        expect(tester.widget<CheckboxListTile>(checkbox(_artist)).value, isTrue);
        await click(checkbox(_group));
        await tester.pump(const Duration(seconds: 12));
        expect(site.requests, baseline);

        site.offline = false;
        await _tabTo(tester, search);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await frames();
        await pumpUntil(tester, () => searches.isNotEmpty);
        expect(searches, [
          {'f_search': _combined, 'f_cats': '0'}
        ]);
        expect(site.requests.skip(baseline.length), [('GET', '/')]);
        final initialSearch = wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
        expect(initialSearch.state.searchConfig.computeFullKeywords(), _combined);
        if (wide) {
          expect(find.byType(LocalTagSubscriptionsPage), findsNothing);
          expect(leftRouting.current, Routes.desktopHome);
          expect(rightRouting.current, Routes.blank);
        } else {
          // A previously opened search may still be waiting below a new route.
          toRoute(Routes.localTagSubscriptions);
          await frames();
          await pumpUntil(tester, () => row(_group).evaluate().isNotEmpty);
          await click(checkbox(_group));
          await click(search);
          await pumpUntil(tester, () => searches.length == 2);
          expect(searches.last, {'f_search': r'group:"field notes$"', 'f_cats': '0'});
          expect(SearchPageMobileV2Logic.current, isNot(same(initialSearch)));
          expect(initialSearch.state.searchConfig.computeFullKeywords(), _combined);
        }
        firstResults.complete(results);
        final resultCard = find.byWidgetPredicate((widget) => widget is EHGalleryListCard && widget.gallery.gid == 91, skipOffstage: false);
        await pumpUntil(tester, () => initialSearch.state.galleries.any((row) => row.gid == 91) && resultCard.hitTestable().evaluate().isNotEmpty);
        final afterSearch = List.of(site.requests);
        expect(afterSearch.skip(baseline.length), [('GET', '/'), if (!wide) ('GET', '/')]);
        await tester.pump(const Duration(seconds: 10));
        expect(searches.length, wide ? 1 : 2);
        expect(site.requests, afterSearch);

        if (wide) {
          await openList();
          expect(tester.widget<CheckboxListTile>(checkbox(_artist)).value, isTrue);
          expect(tester.widget<CheckboxListTile>(checkbox(_group)).value, isTrue);
        } else {
          await click(find.widgetWithIcon(IconButton, Icons.arrow_back));
          expect(find.byType(LocalTagSubscriptionsPage), findsOneWidget);
        }
        site.offline = true;
        final remove = find.byTooltip('localTagRemove'.tr);
        await click(find.descendant(of: row(_artist), matching: remove));
        await pumpUntil(tester, () => row(_artist).evaluate().isEmpty);
        expect(row(_group), findsOneWidget);
        await click(find.descendant(of: row(_group), matching: remove));
        await pumpUntil(tester, () => find.text('localTagEmpty'.tr).evaluate().isNotEmpty);
        expect(await pumpOperation(tester, localTagSubscriptionService.listTags()), isEmpty);
        expect(site.requests, afterSearch);
        expect(tester.takeException(), isNull);
      } finally {
        if (!firstResults.isCompleted) {
          firstResults.complete(results);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('offline list retries SQLite errors and keeps an over-limit selection editable', (tester) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    addTearDown(fixture.close);
    final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
    addTearDown(site.close);
    site.offline = true;
    final tags = List.generate(6, (i) => TagData(namespace: 'artist', key: 'notebook $i'));
    final long = TagData(namespace: 'artist', key: 'x' * 191, tagName: 'Длинный тег');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 570);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final search = find.byType(FilledButton);
    Finder row(TagData tag) => find.byKey(ValueKey('${tag.namespace}:${tag.key}'));
    Future<void> toggle(TagData tag, {double delta = 100}) async {
      await tester.scrollUntilVisible(row(tag), delta, scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)));
      final tile = find.descendant(of: row(tag), matching: find.byType(CheckboxListTile));
      await tester.ensureVisible(tile);
      await tester.pump();
      await tester.tap(tile.hitTestable());
      await tester.pump();
    }

    try {
      await pumpOperation(tester, appDb.transaction(() async {
        for (final tag in [long, ...tags.reversed]) {
          await localTagSubscriptionService.add(tag);
        }
      }));
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE local_config RENAME TO held_config'));
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('ru', 'RU'),
        supportedLocales: const [Locale('ru', 'RU')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        translations: LocaleText(),
        home: const LocalTagSubscriptionsPage(),
      ));
      await pumpUntil(tester, () => find.text('localTagLoadFailed'.tr).evaluate().isNotEmpty);
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE held_config RENAME TO local_config'));
      await tester.tap(find.widgetWithText(TextButton, 'refresh'.tr));
      await pumpUntil(tester, () => row(tags.first).evaluate().isNotEmpty);
      for (final tag in tags.take(5)) {
        await toggle(tag);
      }
      expect(tester.widget<FilledButton>(search).onPressed, isNotNull);
      await toggle(tags.last);
      expect(find.text('localTagTooMany'.trParams({'limit': '5'})), findsOneWidget);
      expect(tester.widget<FilledButton>(search).onPressed, isNull);
      await tester.tap(search, kind: PointerDeviceKind.mouse);
      for (final tag in tags.reversed) {
        await toggle(tag, delta: -100);
      }
      await toggle(long);
      expect(find.text('localTagQueryTooLong'.trParams({'limit': '200'})), findsOneWidget);
      expect(tester.widget<FilledButton>(search).onPressed, isNull);
      await toggle(long);
      await toggle(tags.first, delta: -100);
      final remove = find.descendant(of: row(tags.first), matching: find.byTooltip('localTagRemove'.tr));
      await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));
      await tester.tap(remove);
      await pumpUntil(tester, () => find.text('localTagUpdateFailed'.tr).evaluate().isNotEmpty);
      expect(tester.widget<CheckboxListTile>(find.descendant(of: row(tags.first), matching: find.byType(CheckboxListTile))).value, isTrue);
      await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = OFF'));
      await tester.tap(remove);
      await pumpUntil(tester, () => row(tags.first).evaluate().isEmpty);
      expect(tester.widget<FilledButton>(search).onPressed, isNull);
      expect(site.requests, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, site.close());
      await pumpOperation(tester, fixture.close());
      await tester.pump(const Duration(seconds: 6));
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('other desktop platforms retain the site tag actions', (tester) async {
    await tester.pumpWidget(GetMaterialApp(
      translations: LocaleText(),
      locale: const Locale('en', 'US'),
      home: const Scaffold(body: EHTagDialog(tagData: _group, gid: 81, token: 'fixture001', apikey: 'fixture')),
    ));
    expect(find.text('tagActionFollow'.tr), findsOneWidget);
    expect(find.text('tagActionTagSets'.tr), findsOneWidget);
    expect(find.text('localTagSubscribe'.tr), findsNothing);
    expect(find.text('localTagRemove'.tr), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
