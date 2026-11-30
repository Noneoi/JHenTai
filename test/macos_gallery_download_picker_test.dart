import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/ranklist_request_gate.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';
import 'package:jhentai/src/widget/eh_favorite_dialog.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('all six locales label each selection outcome and include each queue count', () {
    final translations = LocaleText().keys;
    expect(translations, hasLength(6));
    for (final strings in translations.values) {
      for (final key in [
        'selectGalleries',
        'stopUnsubmittedDownloads',
        'downloadQueueResults',
        'retryGallerySubmission',
        'addedToDownloads',
        'alreadyInDownloads',
        'duplicateGallerySelection',
        'galleryNotSubmitted',
        'gallerySelectionInvalid',
        'galleryMetadataFailed',
        'galleryQueueWriteFailed',
      ]) {
        expect(strings[key], isNotEmpty, reason: key);
      }
      final params = RegExp(r'@(\w+)').allMatches(strings['galleryQueueCounts']!).map((m) => m[1]);
      expect(params, unorderedEquals(GallerySelectionEnqueueStatus.values.map((status) => status.name)));
      expect(strings['galleryLookupPausedUntil'], contains('@time'));
    }
  });

  late GallerySelectionFixture fixture;
  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
  });

  for (final width in [420.0, 1240.0]) {
    testWidgets('Home opens search and favorites, queues selected rows and cancels stale work at ${width.toInt()}px', (tester) async {
      final wide = width > 600;
      final locale = wide ? const Locale('en', 'US') : const Locale('ru', 'RU');
      final oldService = galleryDownloadService;
      final oldProgress = readProgressService;
      final oldSearch = quickSearchService;
      final oldHistory = searchHistoryService;
      final oldNotifications = macDownloadNotificationService;
      final oldFavorites = favoriteSetting;
      final oldPreferences = preferenceSetting;
      final oldUser = userSetting;
      final oldLayout = styleSetting.actualLayout;
      final oldMode = styleSetting.listMode.value;
      final oldNoImages = advancedSetting.inNoImageMode.value;
      final oldClipboard = advancedSetting.enableCheckClipboard.value;
      final oldToast = FToast().context;
      galleryDownloadService = fixture.service;
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      quickSearchService = Get.put(QuickSearchService(), permanent: true);
      searchHistoryService = SearchHistoryService();
      preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.history;
      userSetting = UserSetting()..ipbMemberId.value = 1;
      fixture.network.favoriteSession = (isEH: true, revision: fixture.network.favoriteSessionRevision.value);
      favoriteSetting = FavoriteSetting()..favoriteCounts[0] = 0;
      advancedSetting.inNoImageMode.value = true;
      advancedSetting.enableCheckClipboard.value = false;
      styleSetting.listMode.value = ListMode.listWithoutTags;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        galleryDownloadService = oldService;
        readProgressService = oldProgress;
        quickSearchService = oldSearch;
        searchHistoryService = oldHistory;
        preferenceSetting = oldPreferences;
        favoriteSetting = oldFavorites;
        macDownloadNotificationService = oldNotifications;
        userSetting = oldUser;
        styleSetting.actualLayout = oldLayout;
        styleSetting.listMode.value = oldMode;
        advancedSetting.inNoImageMode.value = oldNoImages;
        advancedSetting.enableCheckClipboard.value = oldClipboard;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });

      final notifications = macDownloadNotificationService = MacDownloadNotificationService(downloads: fixture.service);
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MacDownloadNotificationService.channel;
      final nativeCalls = <String>[];
      var pendingOpen = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        nativeCalls.add(call.method);
        if (call.method == 'takeOpenRequest') {
          final pending = pendingOpen;
          pendingOpen = false;
          return pending;
        }
        return null;
      });
      final nextPage = Completer<GalleryPageInfo>();
      Completer<GalleryPageInfo>? favoriteRefresh;
      final favoritePages = <int?>[];
      fixture.network.detailHtml = (gallery) => detailPageHtml(gallery, pages: 2);
      fixture.network.page = (query, next) {
        if (query.searchType == SearchType.favorite) {
          favoritePages.add(query.searchFavoriteCategoryIndex);
          if (query.searchFavoriteCategoryIndex == null && favoriteRefresh != null) {
            return favoriteRefresh.future;
          }
          final gid = query.searchFavoriteCategoryIndex == null ? 510 : 520;
          return GalleryPageInfo(galleries: [
            selectionGallery(gid, pages: 2, title: 'Travel Vol 10'),
            selectionGallery(gid + 1, title: 'Travel Vol 2'),
            selectionGallery(gid + 2, title: 'Travel Vol 12'),
          ]);
        }
        if (query.keyword == 'replacement') {
          return GalleryPageInfo(galleries: [selectionGallery(404, title: 'New result'), selectionGallery(409)]);
        }
        if (next != null) {
          return nextPage.future;
        }
        final first = selectionGallery(401, pages: 2);
        return GalleryPageInfo(galleries: [
          first,
          selectionGallery(402),
          first.copyWith(galleryUrl: first.galleryUrl.copyWith(token: '1234567890'), cover: first.cover.copyWith(), title: 'Second listing'),
          selectionGallery(403, pages: 7),
        ], nextGid: '403');
      };

      Finder key(String name) => find.byKey(ValueKey(name));
      final start = key('gallery-download-select');
      final confirm = key('gallery-download-confirm');
      Finder row(int index, int gid) => find.byKey(ValueKey('gallery-download-row-$index-$gid'), skipOffstage: false);
      Finder closeButton() => find.byTooltip(MaterialLocalizations.of(tester.element(find.byType(Scaffold).last)).closeButtonTooltip);
      Finder receipt(int index, int gid) => key('gallery-download-result-$index-$gid');
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 430));
        await tester.pump();
      }

      Future<void> tap(Finder target, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target.hitTestable(), kind: kind);
        await frames();
      }

      Future<void> openTab(String label, IconData icon) async {
        if (wide) {
          await tap(find.widgetWithIcon(IconButton, icon).first);
        } else {
          await tap(find.widgetWithIcon(IconButton, Icons.menu).first);
          await tap(find.widgetWithText(ListTile, label.tr));
        }
      }

      void expectStatus(int index, int gid, String label) {
        expect(find.descendant(of: receipt(index, gid), matching: find.text('GID $gid · ${label.tr}')), findsOneWidget);
      }

      Future<void> choose(Finder target) async {
        await tap(start);
        await tap(target);
        await tap(confirm);
      }

      final lookups = <GallerySelectionLookup>[];
      final sub = fixture.network.lookups.stream.listen(lookups.add);

      try {
        await pumpOperation(tester, notifications.doInitBean());
        expect(notifications.enabled.value, isFalse);
        await pumpOperation(tester, fixture.enqueue([selectionGallery(403, pages: 1)], group: const GalleryDownloadGroupChoice('Last shelf'), original: false));
        await pumpOperation(tester, downloadSetting.saveGalleryDownloadGroupMode(GalleryDownloadGroupMode.lastUsed));
        for (var i = 1; i <= 6; i++) {
          final name = 'A long collection name $i';
          await pumpOperation(tester, GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: name, sortOrder: i)));
          fixture.service.allGroups.add(name);
        }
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
        await openTab('search', Icons.search);
        final field = wide ? key('macos-search-input') : find.byType(TextField).first;
        await tester.enterText(field, 'selection');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await pumpUntil(tester, () => start.evaluate().isNotEmpty);
        await frames();
        expect(find.byKey(const ValueKey('macos-search-download-401'), skipOffstage: false).hitTestable(), findsNWidgets(2));
        // Outside selection the title opens this gallery and keeps its favorite action.
        await tap(find.text('List gallery 401', skipOffstage: false).hitTestable());
        final details = find.byType(DetailsPage);
        await pumpUntil(tester, () => details.evaluate().isNotEmpty && DetailsPageLogic.current?.state.galleryDetails != null);
        expect(DetailsPageLogic.current!.state.galleryUrl.gid, 401);
        await tap(find.descendant(of: details, matching: find.text('favorite'.tr)));
        expect(find.byType(EHFavoriteDialog), findsOneWidget);
        Get.back<void>();
        await frames();
        backRoute(currentRoute: Routes.details);
        await frames();
        await tap(start);
        await tap(row(0, 401));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await frames();
        expect(start, findsOneWidget);
        await tap(start);
        await tap(row(0, 401));
        final second = row(1, 402);
        await tap(second, kind: PointerDeviceKind.touch);
        // Deselect and reselect with the keyboard on the same visible card.
        final focus = Focus.of(tester.element(find.descendant(of: second, matching: find.byIcon(Icons.check_box, skipOffstage: false), skipOffstage: false)));
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await frames();
        expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await frames();
        await tap(row(2, 401));
        await tap(row(3, 403));
        nextPage.complete(GalleryPageInfo(galleries: [for (var gid = 404; gid <= 420; gid++) selectionGallery(gid)..blockedByLocalRules = gid == 405]));
        await frames();
        final view = find.ancestor(of: row(3, 403), matching: find.byType(CustomScrollView, skipOffstage: false)).first;
        final position = tester.widget<CustomScrollView>(view).controller!.position;
        await tester.trackpadFlingFrom(tester.getCenter(view), const Offset(0, -190), 420);
        await frames();
        expect(position.pixels, greaterThan(0));
        position.jumpTo(0);
        await frames();
        styleSetting.listMode.value = ListMode.waterfallFlowMedium;
        await frames();
        expect(find.text('downloadSelectedCount'.trParams({'count': '4'})), findsOneWidget);
        expect(row(4, 404), findsOneWidget);
        expect(row(5, 405), findsNothing);
        await tap(confirm);
        final dialog = find.byType(EHDownloadDialog);
        final groupField = find.descendant(of: dialog, matching: find.byType(TextField));
        expect(tester.widget<TextField>(groupField).controller!.text, 'Last shelf');
        expect(tester.getTopLeft(key('A long collection name 5')).dy, greaterThan(tester.getTopLeft(key('A long collection name 1')).dy));
        expect(find.text('originalImageQuotaHint'.tr), findsOneWidget);
        await tap(find.descendant(of: dialog, matching: find.byType(Checkbox)));
        await tester.enterText(groupField, 'Shared shelf');
        await tap(find.text('OK'.tr));
        await pumpUntil(tester, () => lookups.isNotEmpty);
        expect(lookups.single.list.map((g) => g.gid), [402]);
        lookups.single.response.complete([]);
        await pumpUntil(tester, () => receipt(0, 401).evaluate().isNotEmpty);
        expectStatus(0, 401, 'addedToDownloads');
        expectStatus(1, 402, 'galleryMetadataFailed');
        expectStatus(2, 401, 'duplicateGallerySelection');
        expectStatus(3, 403, 'alreadyInDownloads');
        expect(find.text('galleryQueueCounts'.trParams({'queued': '1', 'alreadyExists': '1', 'duplicate': '1', 'failed': '1', 'notSubmitted': '0'})),
            findsOneWidget);
        final retry = find.descendant(of: receipt(1, 402), matching: find.byTooltip('retryGallerySubmission'.tr));
        // Two taps before the next frame must still create just one request.
        await tester.tap(retry);
        await tester.tap(retry);
        await pumpUntil(tester, () => lookups.length == 2);
        expect(lookups.last.list.map((g) => g.gid), [402]);
        lookups.last.response.complete([selectionMetadata(402)]);
        await pumpUntil(tester, () => retry.evaluate().isEmpty);
        expectStatus(1, 402, 'addedToDownloads');
        expect(find.text('galleryQueueCounts'.trParams({'queued': '2', 'alreadyExists': '1', 'duplicate': '1', 'failed': '0', 'notSubmitted': '0'})),
            findsOneWidget);
        for (final gid in [401, 402]) {
          final saved = (await pumpOperation(tester, GalleryDao.selectGallery(gid)))!;
          expect((saved.groupName, saved.downloadOriginalImage), ('Shared shelf', true));
        }
        final existing = (await pumpOperation(tester, GalleryDao.selectGallery(403)))!;
        expect((existing.groupName, existing.downloadOriginalImage), ('Last shelf', false));
        expect(downloadSetting.lastGalleryDownloadGroup, 'Shared shelf');
        await tap(closeButton());
        expect(find.byKey(const ValueKey('macos-search-download-401'), skipOffstage: false).hitTestable(), findsWidgets);
        // Changing the search while metadata is pending retires the old GID and its response.
        await choose(row(4, 404));
        await tap(find.text('OK'.tr));
        await pumpUntil(tester, () => lookups.length == 3);
        await tester.enterText(field, 'replacement');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await pumpUntil(tester, () => start.evaluate().isNotEmpty);
        expect(lookups.last.token!.isCancelled, isTrue);
        lookups.last.response.complete([selectionMetadata(404)]);
        // A new tab or a popped route also retires an outstanding confirmation.
        await choose(row(0, 404));
        if (wide) {
          Get.find<DesktopSearchPageLogic>().addNewTab(keyword: '', loadImmediately: false);
        } else {
          // The root group dialog is above the search page; a notification or deep link can replace both.
          Get.until((route) => route.settings.name == Routes.home);
        }
        await frames();
        expect(dialog, findsNothing);
        expect(await pumpOperation(tester, GalleryDao.containsGallery(404)), isFalse);

        styleSetting.listMode.value = ListMode.listWithoutTags;
        await openTab('favorite', Icons.favorite_outline);
        await pumpUntil(tester, () => start.evaluate().isNotEmpty);
        await tap(start);
        await tap(row(0, 510));
        final favoriteLogic = Get.find<FavoritePageLogic>();
        await tap(find.widgetWithText(FilterChip, 'favoriteTitleOrder'.tr));
        expect(tester.getTopLeft(row(1, 511)).dy, lessThan(tester.getTopLeft(row(0, 510)).dy));
        expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
        // Both home layouts display the very same retained favorite result set across this resize.
        preferenceSetting.defaultTab.value = TabBarIconNameEnum.favorite;
        tester.view.physicalSize = Size(wide ? 420 : 1240, 800);
        await frames();
        expect(styleSetting.actualLayout, wide ? LayoutMode.mobileV2 : LayoutMode.desktop);
        expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
        tester.view.physicalSize = Size(width, 800);
        await frames();
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
        expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
        await tap(row(1, 511));
        await tap(confirm);
        expect(tester.widget<TextField>(groupField).controller!.text, 'Shared shelf');
        await tap(find.text('OK'.tr));
        await pumpUntil(tester, () => lookups.length == 4);
        expect(lookups.last.list.map((g) => g.gid), [511]);
        await tap(find.text('stopUnsubmittedDownloads'.tr));
        await pumpUntil(tester, () => receipt(1, 511).evaluate().isNotEmpty);
        expectStatus(0, 510, 'addedToDownloads');
        expectStatus(1, 511, 'galleryNotSubmitted');
        expect(lookups.last.token!.isCancelled, isTrue);
        lookups.last.response.complete([selectionMetadata(511)]);
        await tap(closeButton());

        await tap(start);
        await tap(row(1, 511));
        // A pull refresh can still be returning when a different favorite category is accepted.
        favoriteRefresh = Completer<GalleryPageInfo>();
        final refreshing = favoriteLogic.handleRefresh();
        await frames();
        expect(confirm, findsNothing);
        await tap(find.widgetWithIcon(IconButton, Icons.filter_alt_outlined));
        await tap(find.text('Favorite 2'));
        await tap(find.widgetWithIcon(IconButton, Icons.check));
        await pumpUntil(tester, () => favoritePages.contains(2) && start.evaluate().isNotEmpty);
        favoriteRefresh.complete(GalleryPageInfo(galleries: [selectionGallery(599, pages: 2)]));
        await pumpOperation(tester, refreshing);
        expect(favoriteLogic.state.galleries.map((g) => g.gid), [520, 521, 522]);
        await choose(row(2, 522));
        await tap(find.text('OK'.tr));
        await pumpUntil(tester, () => lookups.length == 5);
        final until = DateTime.now().add(const Duration(hours: 2));
        lookups.last.response.completeError(SiteRequestCooldown(until));
        await pumpUntil(tester, () => receipt(0, 522).evaluate().isNotEmpty);
        expectStatus(0, 522, 'galleryNotSubmitted');
        final strings = MaterialLocalizations.of(tester.element(receipt(0, 522)));
        final localTime = '${strings.formatShortDate(until)} ${strings.formatTimeOfDay(TimeOfDay.fromDateTime(until))}';
        expect(find.text('galleryLookupPausedUntil'.trParams({'time': localTime})), findsOneWidget);
        await tap(closeButton());

        await choose(row(1, 521));
        await tap(find.text('OK'.tr));
        await pumpUntil(tester, () => lookups.length == 6);
        if (wide) {
          await openTab('search', Icons.search);
        } else {
          await tap(find.byType(NavigationDestination).last);
        }
        expect(lookups.last.token!.isCancelled, isTrue);
        lookups.last.response.complete([selectionMetadata(521)]);
        final savedGids = (await pumpOperation(tester, GalleryDao.selectGalleries())).map((g) => g.gid);
        expect(savedGids, unorderedEquals([401, 402, 403, 510]));
        expect(fixture.network.requestCount, 6);
        pendingOpen = true;
        await messenger.handlePlatformMessage(channel.name, const StandardMethodCodec().encodeMethodCall(const MethodCall('openDownloads')), (_) {});
        final segment = find.byType(DownloadPageSegmentControl);
        await pumpUntil(tester, () => segment.evaluate().isNotEmpty);
        expect(tester.widget<DownloadPageSegmentControl>(segment).galleryType, DownloadPageGalleryType.download);
        expect(nativeCalls, isNot(contains('requestAuthorization')));
        expect(nativeCalls, isNot(contains('showSummary')));
        expect(tester.takeException(), isNull);
      } finally {
        if (favoriteRefresh != null && !favoriteRefresh.isCompleted) {
          favoriteRefresh.complete(GalleryPageInfo(galleries: []));
        }
        if (!nextPage.isCompleted) {
          nextPage.complete(GalleryPageInfo(galleries: []));
        }
        for (final lookup in lookups) {
          if (!lookup.response.isCompleted) {
            lookup.response.complete([]);
          }
        }
        await pumpOperation(tester, sub.cancel());
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, notifications.dispose());
        messenger.setMockMethodCallHandler(channel, null);
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
