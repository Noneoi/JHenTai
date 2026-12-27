import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/detail_action.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/blank_page.dart';
import 'package:jhentai/src/pages/details/comment/comment_page.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/thumbnails/thumbnails_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/popular/popular_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_logic.dart';
import 'package:jhentai/src/routes/eh_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/mac_gallery_links.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_rating_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:jhentai/src/widget/mac_workspace_tab.dart';

import 'fixtures/favorite_form.dart';
import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/mac_gallery_links.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';

const _coast = 'Coastal field notes · Maps of the northern islands';
const _garden = 'A garden in spring';
const _valley = 'Across the valley';
const _night = 'Night skies';

Finder _action(DetailAction action) => find.byKey(ValueKey('detail-action-${action.name}'));
Finder get _more => find.descendant(of: find.byType(DetailsPage), matching: find.byType(PopupMenuButton<int>));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late GallerySelectionFixture fixture;
  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
  });

  test('only the three supported shortcuts persist and navigation labels cover all locales', () {
    for (final labels in LocaleText().keys.values) {
      for (final key in ['openInNewDetailTab', 'closeDetailTab', 'pinnedBottomTab', 'emptyDetailsTitle', 'emptyDetailsHint']) {
        expect(labels[key], isNotEmpty);
      }
    }
    for (final name in ['home', 'setting', 'history', 'readLater', 'unknown']) {
      final prefs = PreferenceSetting()..applyBeanConfig('{"pinnedBottomTab":"$name"}');
      expect(prefs.pinnedBottomTab.value, isNull);
    }
  });

  testWidgets('an empty Mac detail pane leaves keyboard focus with the list and search field', (t) async {
    final w = _Window(t, fixture);
    await w.mount(dark: true);
    try {
      expect(find.text('emptyDetailsTitle'.tr), findsOneWidget);
      expect(find.text('emptyDetailsHint'.tr), findsOneWidget);
      expect(find.descendant(of: find.byType(BlankPage), matching: find.byType(IconButton)), findsNothing);
      toRoute(Routes.desktopSearch);
      await w.frames();
      final field = find.byKey(const ValueKey('macos-search-input'));
      await t.enterText(field, 'draft');
      await w.resize(1100);
      expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(fixture.network.detailRequests, isEmpty);

      toRoute(Routes.popular);
      await w.frames();
      final first = find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == _coast, skipOffstage: false).hitTestable();
      await pumpUntil(t, () => first.evaluate().isNotEmpty);
      Focus.of(t.element(first)).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await w.frames();
      await w.loaded(_coast);
      expect(find.text('emptyDetailsTitle'.tr), findsNothing);
      await w.card(_garden, buttons: kMiddleMouseButton);
      await w.loaded(_garden);
      toRoute(Routes.desktopSearch);
      await w.frames();
      await t.tap(field);
      await w.frames();
      expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      final active = t.widgetList<MacWorkspaceTab>(find.byType(MacWorkspaceTab)).where((tab) => tab.selected);
      expect(active, hasLength(2));
      expect(active.map((tab) => tab.title), contains(_garden));
      expect(fixture.network.detailRequests, hasLength(2));
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  for (final width in [390.0, 1240.0]) {
    testWidgets('hidden cards cannot open from the keyboard after a real tab switch at $width', (t) async {
      final w = _Window(t, fixture);
      await w.mount(width: width);
      final wide = width > 600;
      final card = find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == _coast, skipOffstage: false).hitTestable();
      Finder bottom(IconData icon) => find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(icon));
      try {
        await pumpUntil(t, () => card.evaluate().isNotEmpty);
        final focus = Focus.of(t.element(card));
        focus.requestFocus();
        await t.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        await w.click(wide ? find.widgetWithIcon(IconButton, Icons.history_outlined) : bottom(Icons.settings));
        expect(card, findsNothing);
        for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
          await t.sendKeyEvent(key);
          await w.frames();
          expect(fixture.network.detailRequests, isEmpty);
          expect(DetailsPageLogic.current, isNull);
        }
        expect(focus.canRequestFocus, isFalse);
        await w.click(wide ? find.widgetWithIcon(IconButton, Icons.whatshot_outlined) : bottom(Icons.home));
        await pumpUntil(t, () => card.evaluate().isNotEmpty);
        Focus.of(t.element(card)).requestFocus();
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.space);
        await w.frames();
        await w.loaded(_coast);
        expect(fixture.network.detailRequests, hasLength(1));
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('the detail menu keeps progress until reset is confirmed for the current book', (t) async {
    final w = _Window(t, fixture);
    await w.mount(width: 390);
    try {
      await pumpOperation(t, readProgressService.updateReadProgress('52', 6));
      await w.card(_garden);
      await w.loaded(_garden);
      for (final confirm in [false, true]) {
        await w.click(_more);
        await w.click(find.text('resetReadProgress'.tr));
        final dialog = find.byType(AlertDialog);
        expect(find.descendant(of: dialog, matching: find.text(_garden)), findsOneWidget);
        expect(await pumpOperation(t, readProgressService.getReadProgress(52)), 6);
        await w.click(find.widgetWithText(TextButton, (confirm ? 'resetReadProgress' : 'cancel').tr));
        await pumpUntil(t, () => dialog.evaluate().isEmpty);
        expect(await pumpOperation(t, readProgressService.getReadProgress(52)), confirm ? 0 : 6);
      }
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('switching books cancels a queued favorite but a submitted write is checked on its original book', (t) async {
    final w = _Window(t, fixture);
    final site = (await t.runAsync(FavoriteBrowseSite.start))!;
    site.popular = favoritePageHtml([(51, _coast, 'Non-H'), (52, _garden, 'Non-H')], tokenAt: (_) => galleryToken);
    await w.mount(signedIn: true);
    final oldSetting = favoriteSetting;
    final preflight = Completer<void>();
    final receipt = Completer<void>();
    final methods = <String>[];
    try {
      favoriteSetting = FavoriteSetting()..favoriteCounts[0] = 0;
      preferenceSetting.enableDefaultFavorite.value = true;
      userSetting.defaultFavoriteIndex.value = 2;
      site.reply = (_) => favoritePageHtml([]);
      site.popup = (request) async {
        expect(request.uri.queryParameters['gid'], '51');
        methods.add(request.method);
        if (request.method == 'POST') {
          await request.drain<void>();
          await receipt.future;
          request.response.write('OK');
        } else {
          await preflight.future;
          request.response.write(favoritePopupHtml(selectionGallery(51).galleryUrl, methods.contains('POST') ? (category: 2, note: '') : null));
        }
        return false;
      };
      await w.card(_coast);
      final coast = await w.loaded(_coast);
      await w.card(_garden, buttons: kMiddleMouseButton);
      final garden = await w.loaded(_garden);
      await w.click(w.tab(_coast));
      await w.click(_action(DetailAction.favorite));
      await pumpUntil(t, () => methods.isNotEmpty);
      await w.click(w.tab(_garden));
      await w.click(w.tab(_coast));
      preflight.complete();
      await pumpUntil(t, () => coast.state.favoriteState == LoadingState.idle);
      expect(methods, ['GET']);
      await w.click(_action(DetailAction.favorite));
      await pumpUntil(t, () => methods.contains('POST'));
      await w.click(w.tab(_garden));
      receipt.complete();
      await pumpUntil(t, () => coast.state.favoriteState == LoadingState.idle);
      expect(methods, ['GET', 'GET', 'POST', 'GET']);
      expect(coast.displayedFavorite.index, 2);
      expect(garden.displayedFavorite.index, isNull);
      expect(DetailsPageLogic.current, same(garden));
    } finally {
      if (!preflight.isCompleted) {
        preflight.complete();
      }
      if (!receipt.isCompleted) {
        receipt.complete();
      }
      await pumpOperation(t, site.close());
      favoriteSetting = oldSetting;
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('leaving thumbnails in a narrow window does not replay a consumed single-book handoff', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    try {
      await w.card(_garden);
      await w.loaded(_garden);
      for (var pass = 0; pass < 2; pass++) {
        await w.thumbnails();
        await w.resize(390);
        expect(find.byType(ThumbnailsPage), findsOneWidget);
        await w.click(find.descendant(of: find.byType(ThumbnailsPage), matching: find.byType(BackButton)));
        for (final width in [1240.0, 390.0, 1240.0]) {
          await w.resize(width);
          final current = await w.loaded(_garden);
          expect(current.state.galleryUrl.gid, 52);
          expect(current.canRead, isTrue);
          expect(w.tab(_garden), findsNothing);
        }
      }
      expect(fixture.network.detailRequests, hasLength(1));
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('closing a signed-out EX detail leaves the local Read Later row but not the previous account response', (t) async {
    final w = _Window(t, fixture);
    final site = (await t.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
    final gallery = selectionGallery(51, isEH: false).galleryUrl;
    site.popular = favoritePageHtml([(51, _valley, 'Non-H')], tokenAt: (_) => galleryToken).replaceFirst(gallery.copyWith(isEH: true).url, gallery.url);
    site.detail = (url) => detailPageHtml(url, pages: 3);
    await w.mount(signedIn: true);
    try {
      await pumpOperation(t, readLaterService.add(galleryUrl: gallery.url, title: 'Local notebook'));
      await w.card(_valley);
      final old = await w.loaded(_valley);
      expect(old.state.galleryDetails!.galleryUrl.url, gallery.url);
      await pumpOperation(t, ehRequest.removeAllCookies());
      userSetting.ipbMemberId.value = null;
      userSetting.ipbPassHash.value = null;
      site.expectSignedIn = false;
      await w.frames();
      await w.click(find.descendant(of: find.byType(DetailsPage), matching: find.byType(BackButton)));
      expect(old.isClosed, isTrue);
      await w.click(find.widgetWithIcon(IconButton, Icons.bookmarks_outlined));
      final row = find.byKey(ValueKey(gallery.url));
      await pumpUntil(t, () => row.evaluate().isNotEmpty);
      await w.click(row);
      final reopened = DetailsPageLogic.current!;
      await pumpUntil(t, () => reopened.state.loadingState != LoadingState.loading);
      expect(reopened.state.galleryDetails, isNull);
      expect(reopened.canRead, isFalse);
      expect(find.text('needLoginToOperate'.tr), findsOneWidget);
      expect(site.details, hasLength(1));
      await w.click(find.descendant(of: row, matching: find.byIcon(Icons.bookmark_remove_outlined)));
      await pumpUntil(t, () => row.evaluate().isEmpty);
    } finally {
      await pumpOperation(t, site.close());
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  for (final multiple in [false, true]) {
    testWidgets('thumbnails survive a refresh during a layout change and retain their book, multiple=$multiple', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      final pending = Completer<String>();
      try {
        if (multiple) {
          await w.card(_coast);
          final coast = await w.loaded(_coast);
          coast.state.scrollController.jumpTo(160);
        }
        await w.card(_garden, buttons: multiple ? kMiddleMouseButton : kPrimaryMouseButton);
        final garden = await w.loaded(_garden);
        fixture.network.detailHtml = (_) => pending.future;
        final refresh = garden.handleRefresh();
        await w.thumbnails();
        for (final width in [390.0, 1240.0]) {
          await w.resize(width);
          expect(find.byType(ThumbnailsPage), findsOneWidget);
          expect(find.byKey(const ValueKey(0)).hitTestable(), findsOneWidget);
          expect(DetailsPageLogic.current!.state.galleryUrl.gid, 52);
          expect(fixture.network.detailRequests, hasLength(multiple ? 3 : 2));
        }
        pending.complete(detailPageHtml(garden.state.galleryUrl, pages: 6));
        await pumpOperation(t, refresh);
        fixture.network.detailHtml = (url) => detailPageHtml(url, pages: 12);
        await w.click(find.byKey(const ValueKey(0)));
        await pumpUntil(t, () => Get.currentRoute == Routes.read);
        expect((Get.arguments as ReadPageInfo).gid, 52);
        backRoute(currentRoute: Routes.read);
        await w.frames();
        if (multiple) {
          await w.card(_night, buttons: kMiddleMouseButton);
          await w.loaded(_night);
          expect(w.tab(_garden), findsOneWidget);
          await w.click(w.tab(_coast));
          expect(DetailsPageLogic.current!.state.scrollController.offset, 160);
        } else {
          await w.click(find.byType(BackButton));
          expect(w.tab(_garden), findsNothing);
          expect(DetailsPageLogic.current!.state.galleryDetails!.pageCount, 12);
        }
      } finally {
        if (!pending.isCompleted) {
          pending.complete('');
        }
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('opening a card above comments replaces only the active detail and respects a blocking dialog', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    try {
      await w.card(_coast);
      final coast = await w.loaded(_coast);
      coast.state.scrollController.jumpTo(175);
      await w.card(_garden, buttons: kMiddleMouseButton);
      final garden = await w.loaded(_garden);
      await w.click(find.byIcon(Icons.chat_bubble_outline_rounded));
      expect(find.byType(CommentPage), findsOneWidget);
      unawaited(showDialog<void>(context: t.element(find.byType(CommentPage)), useRootNavigator: false, builder: (_) => const AlertDialog(content: TextField())));
      await w.frames();
      await w.card(_night);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(DetailsPageLogic.current, same(garden));
      Navigator.of(t.element(find.byType(AlertDialog))).pop();
      await w.frames();
      await w.card(_night);
      await w.loaded(_night);
      expect(find.byType(CommentPage), findsNothing);
      expect(garden.isClosed, isTrue);
      expect(coast.isClosed, isFalse);
      await w.click(w.tab(_coast));
      expect(DetailsPageLogic.current, same(coast));
      expect(coast.state.scrollController.offset, 175);
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('an EH book replacing a revoked EX detail in place survives repeated resize', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    try {
      userSetting.ipbMemberId.value = 18;
      await w.card(_valley);
      final old = await w.loaded(_valley);
      final route = currentRightRoute;
      userSetting.ipbMemberId.value = null;
      await w.frames();
      expect(old.canAccess, isFalse);
      await w.card(_garden);
      final current = await w.loaded(_garden);
      expect(currentRightRoute, same(route));
      expect(current.state.galleryUrl.isEH, isTrue);
      for (final width in [390.0, 1240.0, 420.0, 1240.0]) {
        await w.resize(width);
        expect(DetailsPageLogic.current?.state.galleryUrl.url, current.state.galleryUrl.url);
        expect(DetailsPageLogic.current?.mainTitleText, _garden);
        expect(DetailsPageLogic.current?.canRead, isTrue);
        expect(w.tab(_garden), findsNothing);
        expect(fixture.network.detailRequests, [old.state.galleryUrl.url, current.state.galleryUrl.url]);
      }
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('old EX details and late responses cannot be selected, read or restored across accounts', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    final pending = Completer<String>();
    try {
      userSetting.ipbMemberId.value = 18;
      await w.card(_coast);
      final coast = await w.loaded(_coast);
      await w.card(_valley, buttons: kMiddleMouseButton);
      final previous = await w.loaded(_valley);
      userSetting.ipbMemberId.value = null;
      await w.frames();
      expect(w.tab(_valley), findsNothing);
      expect(_action(DetailAction.read), findsNothing);
      await previous.goToReadPage(0);
      expect(Get.currentRoute, Routes.home);
      await w.card(_valley, buttons: kMiddleMouseButton);
      expect(w.tab(_valley), findsNothing);
      expect(fixture.network.detailRequests, hasLength(2));
      userSetting.ipbMemberId.value = 19;
      await w.click(w.tab(_coast));
      expect(DetailsPageLogic.current, same(coast));
      fixture.network.detailHtml = (_) => pending.future;
      await w.card(_valley, buttons: kMiddleMouseButton);
      final loading = DetailsPageLogic.current!;
      expect(loading, isNot(same(previous)));
      userSetting.ipbMemberId.value = 20;
      pending.complete(detailPageHtml(loading.state.galleryUrl, pages: 12));
      await w.frames();
      expect(loading.state.galleryDetails, isNull);
      await w.resize(390);
      await w.resize(1240);
      expect(w.tab(_valley), findsNothing);
      expect(DetailsPageLogic.current!.mainTitleText, _coast);
      expect(fixture.network.detailRequests, hasLength(3));
    } finally {
      if (!pending.isCompleted) {
        pending.complete('');
      }
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  group('Mac gallery links', () {
    setUp(() async {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await installGalleryLinks();
    });

    testWidgets('a lock after delivery or while waiting for local images defers the first GET', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      final local = _WaitingDownload(712);
      try {
        await sendGalleryLinks([systemGalleryLink(711)]);
        await pumpUntil(t, () => !macGalleryLinks.hasPending);
        expect(currentRightRoute?.settings.name, Routes.details);
        expect(fixture.network.detailRequests, isEmpty);
        toRoute(Routes.lock);
        await w.frames();
        expect(fixture.network.detailRequests, isEmpty);
        backRoute();
        await w.loaded('Study 711');
        fixture.service.galleryDownloadInfos[712] = local;
        await sendGalleryLinks([systemGalleryLink(712)]);
        await pumpUntil(t, () => local.waiting);
        toRoute(Routes.lock);
        local.ready.complete();
        await w.frames();
        expect(fixture.network.detailRequests, hasLength(1));
        backRoute();
        await w.loaded('Study 712');
        expect(fixture.network.detailRequests, hasLength(2));
      } finally {
        fixture.service.galleryDownloadInfos.remove(712);
        if (!local.ready.isCompleted) {
          local.ready.complete();
        }
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('an EX link opens its original edition beside a redirected ordinary tab', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      try {
        userSetting.ipbMemberId.value = 99;
        fixture.network.matchesCurrentAccount = true;
        ehSetting.redirect2Eh.value = true;
        await w.card(_valley);
        final mirror = await w.loaded(_valley);
        expect(mirror.state.galleryUrl.isEH, isFalse);
        expect(mirror.state.contentUrl.isEH, isTrue);
        await sendGalleryLinks([systemGalleryLink(51, ex: true)]);
        final original = await w.loaded('Study 51');
        expect(original.state.contentUrl.isEH, isFalse);
        expect(fixture.network.detailRequests, [mirror.state.contentUrl.url, original.state.contentUrl.url]);
        await w.click(w.tab(_valley));
        expect(DetailsPageLogic.current, same(mirror));
        await sendGalleryLinks([systemGalleryLink(51, ex: true)]);
        expect(await w.loaded('Study 51'), same(original));
        expect(fixture.network.detailRequests, hasLength(2));
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('a connected external GET waits through lock, stops on close or logout, and publishes only accepted totals', (t) async {
      final w = _Window(t, fixture);
      final site = (await t.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
      site.popular = favoritePageHtml([(51, _coast, 'Non-H')], tokenAt: (_) => galleryToken);
      site.detail = (url) => '${detailPageHtml(url, pages: 2)}<div id="favcount">83 times</div>';
      await w.mount(signedIn: true);
      final openings = <int>[];
      var gate = Completer<void>();
      final aborted = <int>[];
      site.afterSocketOpen = (uri, request) async {
        if (uri.path.startsWith('/g/')) {
          final gid = int.parse(uri.pathSegments[1]);
          openings.add(gid);
          unawaited(request.done.then<void>((_) {}, onError: (Object _) => aborted.add(gid)));
          await gate.future;
        }
      };
      Finder total(String count) => find.text('galleryTotal'.trParams({'count': count}), skipOffstage: false);
      try {
        await pumpUntil(t, () => total('—').evaluate().isNotEmpty);
        await sendGalleryLinks([systemGalleryLink(51)]);
        await pumpUntil(t, () => openings.isNotEmpty);
        toRoute(Routes.lock);
        await w.frames();
        gate.complete();
        await pumpUntil(t, () => aborted.contains(51));
        await w.frames();
        expect(site.details, isEmpty);
        expect(openings, [51]);
        final unlocked = DateTime.now();
        backRoute();
        final opened = await w.loaded('Study 51');
        expect(openings, [51, 51]);
        expect(site.details.single.gid, 51);
        final entry = ehRequest.favoriteTotals.lookup(opened.state.galleryUrl.url)!;
        expect(entry.count, 83);
        expect(entry.fetchedAt.isBefore(unlocked), isFalse);
        expect(total('83'), findsOneWidget);
        gate = Completer<void>();
        await sendGalleryLinks([systemGalleryLink(52)]);
        await pumpUntil(t, () => openings.last == 52);
        await w.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyW);
        expect(DetailsPageLogic.current, same(opened));
        gate.complete();
        await pumpUntil(t, () => aborted.contains(52));
        gate = Completer<void>();
        expect(await sendGalleryLinks([systemGalleryLink(53, ex: true)]), isTrue);
        await pumpUntil(t, () => openings.last == 53);
        await pumpOperation(t, ehRequest.removeAllCookies());
        expect(ehRequest.matchesCurrentAccount, isFalse);
        expect(DetailsPageLogic.current!.canAccess, isFalse);
        expect(await sendGalleryLinks([systemGalleryLink(54, ex: true)]), isFalse);
        gate.complete();
        await pumpUntil(t, () => aborted.contains(53));
        await w.frames();
        expect(openings, [51, 51, 52, 53]);
        expect(site.details.single.gid, 51);
        expect(ehRequest.favoriteTotals.lookup(selectionGallery(53, isEH: false).galleryUrl.url), isNull);
      } finally {
        if (!gate.isCompleted) {
          gate.complete();
        }
        await pumpOperation(t, site.close());
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('native window restoration can precede Flutter metrics and a new lock', (t) async {
      final previous = windowService;
      final restoring = _RestoringWindow();
      windowService = restoring;
      addTearDown(() => windowService = previous);
      final w = _Window(t, fixture);
      await sendGalleryLinks([systemGalleryLink(201)]);
      await w.mount();
      try {
        expect(fixture.network.detailRequests, isEmpty);
        restoring.ready.complete(const Size(390, 800));
        await w.frames();
        expect(fixture.network.detailRequests, isEmpty);
        toRoute(Routes.lock);
        await w.resize(390);
        expect(fixture.network.detailRequests, isEmpty);
        backRoute();
        await w.loaded('Study 201');
        expect(Get.currentRoute, Routes.details);
        expect(fixture.network.detailRequests, hasLength(1));
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('a cold request survives the initial lock and a hot EX request cannot cross accounts', (t) async {
      final w = _Window(t, fixture);
      expect(await sendGalleryLinks([systemGalleryLink(301)]), isTrue);
      await w.mount(initial: Routes.lock, width: 390);
      try {
        expect(Get.currentRoute, Routes.lock);
        expect(fixture.network.detailRequests, isEmpty);
        offRoute(Routes.home);
        await w.loaded('Study 301');
        expect(Get.currentRoute, Routes.details);
        expect(await sendGalleryLinks([systemGalleryLink(302, ex: true)]), isFalse);
        await w.frames();
        expect(find.text('needLoginToOperate'.tr), findsOneWidget);
        expect(fixture.network.detailRequests, hasLength(1));
        userSetting.ipbMemberId.value = 123;
        expect(await sendGalleryLinks([systemGalleryLink(303, ex: true)]), isFalse);
        fixture.network.matchesCurrentAccount = true;
        toRoute(Routes.lock);
        await w.frames();
        expect(await sendGalleryLinks([systemGalleryLink(303, ex: true)]), isTrue);
        await w.frames();
        expect(Get.currentRoute, Routes.lock);
        userSetting.ipbMemberId.value = 456;
        backRoute();
        await w.frames();
        await w.frames();
        expect(fixture.network.detailRequests, hasLength(1));
        expect(macGalleryLinks.hasPending, isFalse);
        ehSetting.redirect2Eh.value = true;
        await sendGalleryLinks([systemGalleryLink(303, ex: true)]);
        final page = await w.loaded('Study 303');
        expect(page.state.galleryUrl.isEH, isFalse);
        expect(fixture.network.detailRequests.last, startsWith('https://exhentai.org/'));
        await w.resize(680);
        await w.loaded('Study 303');
        expect(fixture.network.detailRequests, hasLength(2));
        final old = DetailsPageLogic.current;
        fixture.network.favoriteSessionRevision.value++;
        await w.frames();
        expect(w.tab('Study 303'), findsNothing);
        await old!.goToReadPage(0);
        expect(Get.currentRoute, Routes.home);
        await sendGalleryLinks([systemGalleryLink(303, ex: true)]);
        await w.frames();
        expect(await w.loaded('Study 303'), isNot(same(old)));
        expect(fixture.network.detailRequests, hasLength(3));
        expect(await pumpOperation(t, appDb.select(appDb.galleryHistoryV2).get()), isEmpty);
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('reader, resize, modal and duplicate requests preserve ordinary and external tabs', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      try {
        await w.card(_coast);
        final original = await w.loaded(_coast);
        original.state.scrollController.jumpTo(140);
        await pumpOperation(t, original.goToReadPage());
        await w.frames();
        expect(Get.currentRoute, Routes.read);
        await sendGalleryLinks([systemGalleryLink(401), systemGalleryLink(402), systemGalleryLink(401)]);
        await w.resize(390);
        expect(Get.currentRoute, Routes.read);
        expect(fixture.network.detailRequests, hasLength(1));
        backRoute(currentRoute: Routes.read);
        await w.loaded('Study 401');
        expect(Get.currentRoute, Routes.details);
        expect(w.tab(_coast), findsOneWidget);
        final route = currentRightRoute;
        Get.dialog(const AlertDialog(content: Text('Modal')));
        await w.frames();
        await sendGalleryLinks([systemGalleryLink(402)]);
        await w.frames();
        expect(find.text('Modal'), findsOneWidget);
        expect(DetailsPageLogic.current!.state.galleryUrl.gid, 401);
        backRoute();
        await w.loaded('Study 402');
        await sendGalleryLinks([systemGalleryLink(401)]);
        await w.loaded('Study 401');
        expect(currentRightRoute, same(route));
        expect(fixture.network.detailRequests, hasLength(3));
        await w.resize(1240);
        await w.loaded('Study 401');
        await w.click(w.tab(_coast));
        expect(DetailsPageLogic.current!.state.scrollController.offset, 140);
        expect(w.tab('Study 402'), findsOneWidget);
        expect(fixture.network.detailRequests, hasLength(3));
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('a focused draft, nested popup and held pointer postpone delivery without popping', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      try {
        toRoute(Routes.desktopSearch);
        await w.frames();
        final field = find.byKey(const ValueKey('macos-search-input'));
        await t.enterText(field, 'Unsubmitted draft');
        await w.frames();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await sendGalleryLinks([systemGalleryLink(501)]);
        await w.frames();
        expect(fixture.network.detailRequests, isEmpty);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await w.frames();
        expect(fixture.network.detailRequests, isEmpty);
        final input = t.widget<TextField>(field);
        expect(input.focusNode!.hasFocus, isTrue);
        input.focusNode!.unfocus();
        await w.loaded('Study 501');
        expect(input.controller!.text, 'Unsubmitted draft');
        showDialog<void>(
          context: t.element(find.byType(DetailsPage)),
          useRootNavigator: false,
          builder: (_) => const AlertDialog(content: Text('Nested')),
        );
        await w.frames();
        await sendGalleryLinks([systemGalleryLink(502)]);
        await w.frames();
        expect(find.text('Nested'), findsOneWidget);
        expect(fixture.network.detailRequests, hasLength(1));
        popRightRoute();
        await w.loaded('Study 502');
        final gesture = await t.startGesture(const Offset(2, 2), kind: PointerDeviceKind.mouse);
        await sendGalleryLinks([systemGalleryLink(503)]);
        await w.frames();
        expect(fixture.network.detailRequests, hasLength(2));
        await gesture.cancel();
        await w.loaded('Study 503');
        expect(input.controller!.text, 'Unsubmitted draft');
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    testWidgets('a single bounded tab group holds a burst and reuses freed capacity', (t) async {
      final w = _Window(t, fixture);
      await w.mount();
      try {
        await sendGalleryLinks([for (var i = 1; i <= 17; i++) systemGalleryLink(i)]);
        await w.loaded('Study 17');
        final route = currentRightRoute;
        expect(find.byIcon(Icons.close_rounded), findsNWidgets(MacGalleryLinks.capacity));
        await sendGalleryLinks([systemGalleryLink(18)]);
        await w.frames();
        expect(macGalleryLinks.hasPending, isTrue);
        expect(DetailsPageLogic.current!.state.galleryUrl.gid, 17);
        await w.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyW);
        await w.loaded('Study 18');
        expect(currentRightRoute, same(route));
        expect(macGalleryLinks.hasPending, isFalse);
        expect(find.byIcon(Icons.close_rounded), findsNWidgets(MacGalleryLinks.capacity));
      } finally {
        await w.close();
      }
    }, variant: mac, skip: !Platform.isMacOS);

    for (final option in ['-g', '--gallery']) {
      testWidgets('cold $option uses the complete address even with engine flags', (t) async {
        final previous = launchArguments;
        addTearDown(() => launchArguments = previous);
        final gallery = selectionGallery(702).galleryUrl.url;
        launchArguments = ['--engine-flag', if (option == '-g') ...[option, gallery] else '$option=$gallery'];
        final w = _Window(t, fixture);
        await w.mount();
        try {
          await w.loaded('Study 702');
          expect(launchArguments, isEmpty);
          await sendGalleryLinks([systemGalleryLink(702)]);
          await w.frames();
          expect(fixture.network.detailRequests, [gallery]);
        } finally {
          await w.close();
        }
      }, variant: mac, skip: !Platform.isMacOS);
    }
  });

  testWidgets('customize, reorder, hide and restore the real toolbar across tabs and window sizes', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    try {
      await w.card(_coast);
      await w.loaded(_coast);
      expect(find.descendant(of: find.byType(DetailsPage), matching: find.text(_coast)), findsOneWidget);
      expect(find.descendant(of: find.byType(DetailsPage), matching: find.byType(SelectableText)), findsWidgets);
      for (final action in DetailAction.values) {
        expect(_action(action).hitTestable(), findsOneWidget);
      }

      await w.click(find.text('customizeDetailActions'.tr));
      Finder row(DetailAction action) => find.byKey(ValueKey(action));
      Finder inside(DetailAction action, Finder child) => find.descendant(of: row(action), matching: child);
      final down = inside(DetailAction.read, find.byIcon(Icons.arrow_downward_rounded));
      Focus.of(t.element(down)).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await w.frames();
      double position(DetailAction action) => t.getCenter(row(action)).dy;
      expect(position(DetailAction.download), lessThan(position(DetailAction.read)));
      final handle = inside(DetailAction.favorite, find.byIcon(Icons.drag_indicator));
      final drag = await t.startGesture(t.getCenter(handle), kind: PointerDeviceKind.mouse);
      await t.pump();
      for (int step = 0; step < 9; step++) {
        await drag.moveBy(const Offset(0, -12));
        await t.pump(const Duration(milliseconds: 45));
      }
      await w.frames();
      await drag.up();
      await w.frames();
      expect(position(DetailAction.favorite), lessThan(position(DetailAction.download)));
      await w.click(inside(DetailAction.download, find.byType(Checkbox)));
      await w.click(find.widgetWithText(FilledButton, 'OK'.tr));
      await pumpUntil(t, () => _action(DetailAction.download).evaluate().isEmpty);
      final restored = PreferenceSetting();
      await pumpOperation(t, restored.initBean());
      expect(restored.macDetailActions.value.order.first, DetailAction.favorite);
      expect(restored.macDetailActions.value.hidden, {DetailAction.download});
      expect(t.getCenter(_action(DetailAction.favorite)).dx, lessThan(t.getCenter(_action(DetailAction.read)).dx));
      await w.card(_garden, buttons: kMiddleMouseButton);
      await w.loaded(_garden);
      await w.resize(390);
      expect(_action(DetailAction.download), findsNothing);
      expect(_action(DetailAction.torrent), findsNothing);
      await w.click(_more);
      for (final action in DetailAction.values) {
        expect(_action(action), findsOneWidget);
      }
      await w.click(_action(DetailAction.download));
      expect(find.byType(EHDownloadDialog), findsOneWidget);
      Get.back<void>();
      await w.frames();

      await w.click(find.byTooltip('customizeDetailActions'.tr));
      for (final action in DetailAction.values.where((a) => a != DetailAction.download)) {
        await w.click(inside(action, find.byType(Checkbox)));
      }
      await w.click(find.widgetWithText(FilledButton, 'OK'.tr));
      await w.click(_more);
      for (final action in DetailAction.values) {
        expect(_action(action).hitTestable(), findsOneWidget);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await w.frames();
      await w.click(find.byTooltip('customizeDetailActions'.tr));
      await w.click(find.text('rankRestoreTiming'.tr));
      await w.click(find.text('cancel'.tr));
      expect(preferenceSetting.macDetailActions.value.hidden, hasLength(8));
      await w.click(find.byTooltip('customizeDetailActions'.tr));
      await w.click(find.text('rankRestoreTiming'.tr));
      await w.click(find.widgetWithText(FilledButton, 'OK'.tr));
      await w.resize(1240);
      await w.click(w.tab(_coast));
      expect(preferenceSetting.macDetailActions.value.order, DetailAction.values);
      for (final action in DetailAction.values) {
        expect(_action(action).hitTestable(), findsOneWidget);
      }
      expect(fixture.network.detailRequests, hasLength(2));
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('long translated labels, book titles and download updates fit a narrow detail column', (t) async {
    final w = _Window(t, fixture);
    await w.mount(width: 380, locale: const Locale('ru', 'RU'));
    try {
      await w.card(_garden);
      final logic = await w.loaded(_garden);
      final state = logic.state;
      final title = 'Записи о весеннем саде ' * 5;
      final folder = 'Наблюдения за цветением ' * 5;
      state.gallery!.title = title;
      state.galleryDetails!
        ..rawTitle = title
        ..favoriteTagIndex = 2
        ..favoriteTagName = folder
        ..uploader = 'Anonymous contributor'
        ..size = '124.50 MiB';
      logic.update();
      await w.frames();
      expect(find.descendant(of: find.byType(DetailsPage), matching: find.text(title)), findsOneWidget);
      expect(find.descendant(of: _action(DetailAction.favorite), matching: find.text(folder)), findsOneWidget);
      await w.click(find.byIcon(Icons.info_outline));
      expect(find.text(title.breakWord), findsOneWidget);
      Get.back<void>();
      await w.frames();
      await pumpOperation(t, fixture.enqueue([selectionGallery(52, pages: 12)]));
      final download = fixture.service.galleryDownloadInfos[52]!.downloadProgress;
      for (final (status, label) in [(DownloadStatus.paused, 'resume'), (DownloadStatus.downloading, 'pause'), (DownloadStatus.downloaded, 'finished')]) {
        download.downloadStatus = status;
        fixture.service.update(['${fixture.service.galleryDownloadProgressId}::52']);
        await w.frames();
        expect(find.descendant(of: _action(DetailAction.download), matching: find.text(label.tr)), findsOneWidget);
      }
      await w.click(find.byTooltip('customizeDetailActions'.tr));
      expect(find.byType(ReorderableListView), findsOneWidget);
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('More retains live loading, progress, login checks and secondary actions through teardown', (t) async {
    final w = _Window(t, fixture);
    await w.mount(dark: true);
    final load = Completer<String>();
    fixture.network.detailHtml = (_) => load.future;
    try {
      preferenceSetting.macDetailActions.value =
          DetailActionSettings([], [DetailAction.rating, DetailAction.favorite, DetailAction.archive, DetailAction.torrent]);
      preferenceSetting.enableDefaultFavorite.value = true;
      await w.card(_garden);
      final logic = DetailsPageLogic.current!;
      await w.click(_more);
      bool enabled(DetailAction action) =>
          t.widget<PopupMenuItem<int>>(find.descendant(of: _action(action), matching: find.byType(PopupMenuItem<int>))).enabled;
      expect(enabled(DetailAction.archive), isFalse);
      expect(enabled(DetailAction.rating), isFalse);
      load.complete(detailPageHtml(logic.state.galleryUrl, pages: 12));
      await w.loaded(_garden);
      expect(enabled(DetailAction.archive), isTrue);
      expect(enabled(DetailAction.rating), isTrue);
      expect(enabled(DetailAction.torrent), isFalse);
      logic.state.ratingState = LoadingState.loading;
      logic.update([DetailsPageLogic.ratingId]);
      await w.frames();
      expect(enabled(DetailAction.rating), isFalse);
      logic.state.ratingState = LoadingState.idle;
      logic.update([DetailsPageLogic.ratingId]);
      await w.frames();
      await t.tap(_action(DetailAction.favorite), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await w.frames();
      expect(find.text('needLoginToOperate'.tr), findsOneWidget);
      expect(_action(DetailAction.favorite), findsNothing);
      userSetting.ipbMemberId.value = 42;
      await w.click(_more);
      await w.click(_action(DetailAction.rating));
      expect(find.byType(EHRatingDialog), findsOneWidget);
      Get.back<void>();
      await w.frames();
      userSetting.ipbMemberId.value = null;
      await w.click(_more);
      await t.longPress(_action(DetailAction.favorite));
      await w.frames();
      expect(find.text('needLoginToOperate'.tr), findsOneWidget);
      await w.click(_more);
      expect(_action(DetailAction.favorite), findsOneWidget);
      // Close the host while the separate popup route still owns its listeners.
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('petitions require confirmation, launch only the original site and discard stale or mirrored detail responses', (t) async {
    final w = _Window(t, fixture);
    await w.mount();
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = t.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['headers'], isEmpty);
      expect(call.arguments['useWebView'], isFalse);
      opened.add(call.arguments['url'] as String);
      return opened.length == 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final rename = find.text('viewRenamePetition'.tr);
    final expunge = find.text('viewExpungePetition'.tr);
    final confirm = find.widgetWithText(FilledButton, 'openPetitionInBrowser'.tr);
    try {
      fixture.network.detailHtml = detailWithPetitions;
      await w.card(_coast);
      final first = await w.loaded(_coast);
      await w.click(_more);
      await w.click(rename);
      expect(find.textContaining('e-hentai.org'), findsOneWidget);
      await w.click(find.text('cancel'.tr));
      expect(opened, isEmpty);
      await w.click(_more);
      await w.click(expunge);
      await pumpOperation(t, first.handleRefresh());
      await w.click(confirm);
      expect(opened, isEmpty);
      await w.click(_more);
      await w.click(rename);
      await w.click(confirm);
      expect(opened, ['https://e-hentai.org/gallerypopups.php?gid=51&t=$galleryToken&act=rename']);

      await w.card(_valley, buttons: kMiddleMouseButton);
      final other = await w.loaded(_valley);
      await w.click(_more);
      await w.click(expunge);
      expect(find.textContaining('exhentai.org'), findsOneWidget);
      await w.click(confirm);
      expect(opened.last, 'https://exhentai.org/g/51/$galleryToken/?act=expunge');
      expect(find.text('openPetitionFailed'.tr), findsOneWidget);
      fixture.network.detailHtml = (url) => detailWithPetitions(url.copyWith(isEH: true));
      await pumpOperation(t, other.handleRefresh());
      await w.click(_more);
      expect(rename, findsNothing);
      expect(expunge, findsNothing);
      expect(opened, hasLength(2));
      expect(fixture.network.detailRequests, hasLength(4));
    } finally {
      await w.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('list and waterfall open independent details, navigate, migrate and release each book', (t) async {
    final window = _Window(t, fixture);
    await window.mount();
    final site = fixture.network;
    final latePage = Completer<String>();
    try {
      expect(site.detailRequests, isEmpty);
      await window.card(_coast);
      final first = await window.loaded(_coast);
      expect(window.tab(_coast), findsNothing);
      first.state.scrollController.jumpTo(240);
      await window.frames();

      await window.card(_garden, buttons: kSecondaryMouseButton);
      expect(site.detailRequests, hasLength(1));
      await window.click(find.text('openInNewDetailTab'.tr));
      final second = await window.loaded(_garden);
      expect(first, isNot(same(second)));
      expect(first.state.scrollController.hasClients, isFalse);
      expect(window.tab(_coast), findsOneWidget);
      expect(window.tab(_garden), findsOneWidget);
      expect(find.byType(DetailsPage, skipOffstage: false), findsOneWidget);
      second.state.scrollController.jumpTo(106);
      await window.frames();
      await first.goToReadPage();
      await window.frames();
      expect(Get.currentRoute, Routes.home);

      await window.click(window.tab(_coast));
      expect(DetailsPageLogic.current, same(first));
      expect(first.state.scrollController.offset, 240);
      await window.chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.tab);
      expect(DetailsPageLogic.current, same(second));
      expect(second.state.scrollController.offset, 106);
      await window.card(_coast, buttons: kMiddleMouseButton);
      expect(DetailsPageLogic.current, same(first));
      expect(site.detailRequests, hasLength(2));

      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await window.card(_valley);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      final third = await window.loaded(_valley);
      expect(third.state.galleryUrl.gid, first.state.galleryUrl.gid);
      expect(third.state.galleryUrl.isEH, isFalse);
      expect(first.state.galleryUrl.isEH, isTrue);
      expect(site.detailRequests.last, third.state.galleryUrl.url);
      await pumpOperation(t, third.goToReadPage());
      await window.frames();
      expect(Get.currentRoute, Routes.read);
      expect((Get.arguments as ReadPageInfo).galleryUrl, third.state.galleryUrl.url);
      await window.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyW);
      backRoute(currentRoute: Routes.read);
      await window.frames();
      expect(DetailsPageLogic.current, same(third));

      await window.click(window.tab(_garden));
      expect(second.state.scrollController.offset, 106, reason: 'before resize');
      for (final width in [390.0, 680.0, 1240.0]) {
        await window.resize(width);
        final restored = await window.loaded(_garden);
        expect(restored.state.scrollController.offset, 106, reason: 'restored width $width');
        expect(window.tab(_coast), findsOneWidget);
        expect(window.tab(_valley), findsOneWidget);
        expect(site.detailRequests, hasLength(3));
      }
      expect(first.isClosed && second.isClosed && third.isClosed, isTrue);
      await window.click(window.tab(_coast));
      final restored = await window.loaded(_coast);
      expect(restored.state.scrollController.offset, 240);
      await window.click(find.byTooltip("${'closeDetailTab'.tr} · ⌘W\n$_garden"));
      expect(DetailsPageLogic.current, same(restored));
      expect(window.tab(_garden), findsNothing);

      styleSetting.listMode.value = ListMode.waterfallFlowSmall;
      await window.frames();
      site.detailHtml = (_) => latePage.future;
      await window.card(_night, buttons: kMiddleMouseButton);
      final delayed = DetailsPageLogic.current!;
      expect(delayed.mainTitleText, _night);
      await window.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyW);
      expect(delayed.isClosed, isTrue);
      latePage.completeError(StateError('Closed request'));
      await window.frames();
      expect(find.textContaining('Closed request'), findsNothing);
      expect(DetailsPageLogic.current!.mainTitleText, _valley);

      final back = find.descendant(of: find.byType(DetailsPage), matching: find.byType(BackButton));
      await window.click(back);
      expect(DetailsPageLogic.current, same(restored));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await window.frames();
      expect(rightRouting.current, Routes.blank);
      expect(DetailsPageLogic.current, isNull);
      expect(restored.isClosed, isTrue);
    } finally {
      if (!latePage.isCompleted) {
        latePage.complete('');
      }
      await window.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('an ordinary click replaces only the selected tab and an older response never changes its neighbor', (t) async {
    final window = _Window(t, fixture);
    await window.mount(dark: true);
    final pending = Completer<String>();
    final site = fixture.network;
    site.detailHtml = (url) async => url.gid == 52 ? await pending.future : detailPageHtml(url, pages: 12);
    try {
      await window.card(_garden, buttons: kMiddleMouseButton);
      final garden = DetailsPageLogic.current!;
      await window.card(_coast, buttons: kMiddleMouseButton);
      final first = await window.loaded(_coast);
      pending.complete(detailPageHtml(garden.state.galleryUrl, pages: 12));
      await pumpUntil(t, () => garden.state.loadingState == LoadingState.success);
      expect(DetailsPageLogic.current, same(first));
      await window.card(_night);
      final night = await window.loaded(_night);
      expect(first.isClosed, isTrue);
      expect(window.tab(_coast), findsNothing);
      await window.card(_garden);
      expect(DetailsPageLogic.current, same(garden));
      expect(night.isClosed, isFalse);
      expect(site.detailRequests, hasLength(3));
      expect(garden.state.galleryDetails!.galleryUrl.gid, 52);

      // Leaving the book before its read position resolves must suppress
      // navigation, even when the original book is reselected immediately.
      final held = Completer<void>();
      final release = Completer<void>();
      final transaction = appDb.transaction(() async {
        held.complete();
        await release.future;
      });
      await pumpOperation(t, held.future);
      final read = garden.goToReadPage();
      try {
        await window.click(window.tab(_night));
        await window.click(window.tab(_garden));
      } finally {
        release.complete();
        await pumpOperation(t, transaction);
      }
      await pumpOperation(t, read);
      expect(Get.currentRoute, Routes.home);
      expect(DetailsPageLogic.current, same(garden));

      final other = night.state.galleryUrl;
      await pumpOperation(t, readLaterService.add(galleryUrl: other.url, title: _night));
      await window.click(find.widgetWithIcon(IconButton, Icons.bookmarks_outlined));
      final row = find.byKey(ValueKey(other.url));
      await pumpUntil(t, () => row.evaluate().isNotEmpty);
      await window.click(row);
      expect(DetailsPageLogic.current!.openedFromReadLater, isTrue);
      expect(DetailsPageLogic.current, isNot(same(night)));
      await window.click(find.descendant(of: find.byType(DetailsPage), matching: find.byType(BackButton)));
      expect(DetailsPageLogic.current, same(garden));
      await window.click(window.tab(_night));
      expect(DetailsPageLogic.current, same(night));
    } finally {
      if (!pending.isCompleted) {
        pending.complete('');
      }
      await window.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('preferences pin one mobileV2 destination and preserve drawer, focus, back and layout state', (t) async {
    final window = _Window(t, fixture);
    await window.mount(width: 420);
    NavigationBar bar() => t.widget(find.byType(NavigationBar));
    final nav = find.byType(NavigationBar);
    Finder destination(IconData icon) => find.descendant(of: nav, matching: find.byIcon(icon));
    final pin = find.widgetWithText(ListTile, 'pinnedBottomTab'.tr);
    try {
      expect(bar().destinations, hasLength(3));
      await window.click(destination(Icons.settings));
      await window.click(find.widgetWithText(ListTile, 'preference'.tr));
      await t.ensureVisible(pin);
      await window.frames();
      await window.click(find.descendant(of: pin, matching: find.byType(DropdownButton<String>)));
      await window.click(find.text('favorite'.tr).hitTestable().last);
      final restored = PreferenceSetting();
      await pumpOperation(t, restored.initBean());
      expect(restored.pinnedBottomTab.value, TabBarIconNameEnum.favorite);
      await window.click(find.byType(BackButton));
      expect(bar().destinations, hasLength(4));
      expect(bar().selectedIndex, 2);
      await window.click(destination(Icons.favorite_outline));
      expect(bar().selectedIndex, 3);
      expect(find.byType(FavoritePage), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await window.frames();
      expect(bar().selectedIndex, 0);
      expect(find.byType(PopularPage), findsOneWidget);
      await window.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.digit4);
      expect(bar().selectedIndex, 3);
      await window.resize(1240);
      expect(nav, findsNothing);
      await window.resize(420);
      expect(bar().selectedIndex, 3);
      expect(find.byType(FavoritePage), findsOneWidget);
      await window.click(destination(Icons.home));
      expect(bar().selectedIndex, 0);
      await window.click(find.byIcon(Icons.menu));
      await window.click(find.widgetWithText(ListTile, 'favorite'.tr));
      expect(bar().selectedIndex, 3);
      expect(find.byType(FavoritePage, skipOffstage: false), findsOneWidget);
      await pumpOperation(t, preferenceSetting.saveHideBottomBar(true));
      expect(nav, findsNothing);
      await pumpOperation(t, preferenceSetting.saveHideBottomBar(false));
      expect(bar().selectedIndex, 3);
      await pumpOperation(t, preferenceSetting.savePinnedBottomTab(TabBarIconNameEnum.watched));
      expect(bar().selectedIndex, 0);
      await window.click(destination(Icons.visibility_outlined));
      expect(bar().selectedIndex, 3);
      await pumpOperation(t, preferenceSetting.savePinnedBottomTab(null));
      expect(bar().destinations, hasLength(3));
      expect(bar().selectedIndex, 0);
      final rank = FixtureRanklistLogic(pageCount: 1);
      Get.put<RanklistPageLogic>(rank, permanent: true);
      await pumpOperation(t, preferenceSetting.savePinnedBottomTab(TabBarIconNameEnum.ranklist));
      await window.click(destination(Icons.bar_chart_outlined));
      expect(bar().selectedIndex, 3);
      await pumpUntil(t, () => rank.state.galleries.isNotEmpty);
      await t.enterText(find.byType(TextField).hitTestable().first, 'Coastal');
      await window.chord(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.digit1);
      expect(bar().selectedIndex, 3);
      await window.click(destination(Icons.home));
      await window.click(destination(Icons.bar_chart_outlined));
      expect(rank.requests, hasLength(1));
      await pumpOperation(t, switchLayoutMode(LayoutMode.tabletV2));
      await window.resize(1180);
      expect(styleSetting.actualLayout, LayoutMode.tabletV2);
      expect(bar().destinations, hasLength(3));
    } finally {
      await window.close();
    }
  }, variant: mac, skip: !Platform.isMacOS);
}

class _WaitingDownload extends GalleryDownloadInfo {
  _WaitingDownload(int gid)
      : super(
          gid: gid,
          token: galleryToken,
          galleryUrl: selectionGallery(gid).galleryUrl.url,
          title: 'Local $gid',
          category: 'Non-H',
          pageCount: 12,
          thumbnailsCountPerPage: 20,
          cancelToken: CancelToken(),
          downloadProgress: GalleryDownloadProgress(curCount: 0, totalCount: 12, downloadStatus: DownloadStatus.paused),
          imageHrefs: List.filled(12, null),
          priority: 1,
          sortOrder: 0,
          group: '',
          downloadOriginalImage: false,
          tags: '',
          tagRefreshTime: null,
          publishTime: '2026-01-01 00:00',
          insertTime: '2026-01-01 00:00:00',
          onSpeedUpdate: () {},
        );

  final ready = Completer<void>();
  bool waiting = false;

  @override
  Future<void> ensureImagesLoaded({bool retained = false}) {
    waiting = true;
    return ready.future;
  }
}

class _RestoringWindow extends WindowService {
  final ready = Completer<Size>();

  @override
  Future<Size?> restoredContentSize() => ready.future;
}

class _Window {
  _Window(this.t, this.fixture);
  final WidgetTester t;
  final GallerySelectionFixture fixture;

  Future<void> mount({String initial = Routes.home, double width = 1240, bool dark = false, bool signedIn = false, Locale locale = const Locale('zh', 'CN')}) async {
    final oldDownloads = galleryDownloadService, oldProgress = readProgressService, oldQuick = quickSearchService;
    final oldStyle = styleSetting, oldPrefs = preferenceSetting, oldAdvanced = advancedSetting, oldUser = userSetting;
    final oldRedirect = ehSetting.redirect2Eh.value, oldToast = FToast().context;
    addTearDown(() {
      t.view.reset();
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      quickSearchService = oldQuick;
      styleSetting = oldStyle;
      preferenceSetting = oldPrefs;
      advancedSetting = oldAdvanced;
      if (!signedIn) {
        userSetting = oldUser;
        ehSetting.redirect2Eh.value = oldRedirect;
      }
      FToast().context = oldToast;
      leftRouting = Routing();
      rightRouting = Routing();
    });
    galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
    Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    quickSearchService = Get.put(QuickSearchService(), permanent: true);
    preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.popular;
    advancedSetting = AdvancedSetting()
      ..inNoImageMode.value = true
      ..enableCheckClipboard.value = false;
    styleSetting = StyleSetting()
      ..layout.value = LayoutMode.desktop
      ..listMode.value = ListMode.listWithoutTags;
    if (!signedIn) {
      userSetting = UserSetting();
    }
    ehSetting.redirect2Eh.value = false;
    fixture.network.page = (_, __) => GalleryPageInfo(galleries: [
          selectionGallery(51, title: _coast, pages: 12),
          selectionGallery(52, title: _garden, pages: 12),
          selectionGallery(51, title: _valley, isEH: false, pages: 12),
          selectionGallery(54, title: _night, pages: 12),
        ]);
    fixture.network.detailHtml = (url) => detailPageHtml(url, pages: 12);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 800);
    await t.pumpWidget(GetMaterialApp(
      theme: dark ? ThemeConfig.theme(UIConfig.defaultDarkThemeColor, Brightness.dark) : ThemeConfig.theme(UIConfig.defaultLightThemeColor, Brightness.light),
      initialRoute: initial,
      getPages: [
        for (final page in Routes.pages)
          if (page.name == Routes.read) EHPage(name: Routes.read, side: Side.fullScreen, page: () => const Scaffold(body: Text('Reading'))) else page,
      ],
      navigatorObservers: [FullScreenPageObserver()],
      translations: LocaleText(),
      locale: locale,
      supportedLocales: [locale],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
    ));
    await frames();
  }

  Finder tab(String title) => find.byTooltip(title);

  Future<void> card(String title, {int buttons = kPrimaryMouseButton}) async {
    final target = find
        .byWidgetPredicate(
          (w) => w is EHGalleryListCard && w.gallery.title == title || w is EHGalleryWaterFlowCard && w.gallery.title == title,
          skipOffstage: false,
        )
        .hitTestable();
    await pumpUntil(t, () => target.evaluate().length == 1);
    await t.tap(target, kind: PointerDeviceKind.mouse, buttons: buttons);
    await frames();
  }

  Future<DetailsPageLogic> loaded(String title) async {
    await pumpUntil(t, () => DetailsPageLogic.current?.mainTitleText == title && DetailsPageLogic.current?.state.loadingState == LoadingState.success);
    await frames();
    return DetailsPageLogic.current!;
  }

  Future<void> thumbnails() async {
    await click(_more);
    await click(find.text('jump'.tr));
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '1');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await frames();
    expect(find.byType(ThumbnailsPage), findsOneWidget);
  }

  Future<void> resize(double width) async {
    t.view.physicalSize = Size(width, 800);
    await frames();
    await frames();
  }

  Future<void> click(Finder target) async {
    await t.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
    await frames();
  }

  Future<void> chord(LogicalKeyboardKey modifier, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(modifier);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(modifier);
    await frames();
  }

  Future<void> frames() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox.shrink());
    await pumpOperation(t, fixture.close());
    await t.pump(const Duration(seconds: 6));
  }
}
