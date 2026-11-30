import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/read_later/read_later_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _eh = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
final _ex = _eh.copyWith(isEH: false);
const _title = 'Coastal field notes';
const _otherTitle = 'Coastal field notes · EX';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late GallerySelectionFixture fixture;
  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
  });

  for (final width in [420.0, 1240.0]) {
    testWidgets('Home opens the local list and retains each saved site at width $width', (tester) async {
      final wide = width > 600;
      final locale = wide ? const Locale('en', 'US') : const Locale('zh', 'CN');
      final oldDownloads = galleryDownloadService;
      final oldProgress = readProgressService;
      final oldSearch = quickSearchService;
      final oldPreferences = preferenceSetting;
      final oldStyle = styleSetting;
      final oldAdvanced = advancedSetting;
      final oldUser = userSetting;
      final oldRedirect = ehSetting.redirect2Eh.value;
      final oldToast = FToast().context;
      galleryDownloadService = fixture.service;
      void bindServices() {
        Get.put<GalleryDownloadService>(fixture.service, permanent: true);
        Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
        Get.put<SuperResolutionService>(superResolutionService, permanent: true);
        readProgressService = Get.put(ReadProgressService(), permanent: true);
        quickSearchService = Get.put(QuickSearchService(), permanent: true);
      }

      preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.popular;
      styleSetting = StyleSetting()..layout.value = LayoutMode.desktop;
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      userSetting = UserSetting();
      ehSetting.redirect2Eh.value = true;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        galleryDownloadService = oldDownloads;
        readProgressService = oldProgress;
        quickSearchService = oldSearch;
        preferenceSetting = oldPreferences;
        styleSetting = oldStyle;
        advancedSetting = oldAdvanced;
        userSetting = oldUser;
        ehSetting.redirect2Eh.value = oldRedirect;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });
      final site = fixture.network;
      var galleryRequests = 0;
      var offline = false;
      site.page = (query, next) {
        galleryRequests++;
        if (offline) {
          throw StateError('Offline');
        }
        return GalleryPageInfo(galleries: [selectionGallery(_eh.gid, pages: 1, title: _title)]);
      };
      site.detailHtml = (gallery) => offline ? throw StateError('Offline') : detailPageHtml(gallery, pages: 1);
      final details = find.byType(DetailsPage);
      final list = find.byType(ReadLaterPage);
      Finder row(GalleryUrl gallery) => find.byKey(ValueKey(gallery.url));
      final card = find.byType(EHGalleryListCard, skipOffstage: false);
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      Future<void> click(Finder target) async {
        await pumpUntil(tester, () => target.hitTestable().evaluate().length == 1);
        await tester.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
        await frames();
      }

      Future<void> menu() => click(find.descendant(of: details, matching: find.byType(PopupMenuButton<int>)));
      Future<void> openList() async {
        if (wide) {
          await click(find.byTooltip('readLater'.tr));
        } else {
          await click(find.byIcon(Icons.menu));
          await click(find.widgetWithText(ListTile, 'readLater'.tr));
        }
        expect(list, findsOneWidget);
      }

      Future<void> back(Finder page) => click(find.descendant(of: page, matching: find.byType(BackButton)));
      Future<void> mountHome() async {
        bindServices();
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
      }

      final delayedDetail = Completer<String>();
      final releaseWrite = Completer<void>();
      try {
        await pumpOperation(tester, readLaterService.add(galleryUrl: _ex.url, title: _otherTitle));
        await mountHome();
        await click(card);
        expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
        expect(userSetting.hasLoggedIn(), isFalse);
        expect(site.detailRequests, [_eh.url]);
        await menu();
        final add = find.text('addToReadLater'.tr);
        final remove = find.text('removeFromReadLater'.tr);
        await pumpUntil(tester, () => add.evaluate().isNotEmpty);
        // A second writer can save the same address while its Add menu is open.
        await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: 'First snapshot'));
        final writeHeld = Completer<void>();
        final transaction = appDb.transaction(() async {
          writeHeld.complete();
          await releaseWrite.future;
        });
        await pumpOperation(tester, writeHeld.future);
        await click(add);
        await menu();
        expect(find.text('loading'.tr), findsOneWidget);
        expect(add, findsNothing);
        expect(remove, findsNothing);
        releaseWrite.complete();
        await pumpOperation(tester, transaction);
        await pumpUntil(tester, () => remove.evaluate().isNotEmpty);
        expect((await pumpOperation(tester, readLaterService.listEntries())).first.title, 'First snapshot');
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));
        await click(remove);
        await pumpUntil(tester, () => find.text('readLaterUpdateFailed'.tr).evaluate().isNotEmpty);
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = OFF'));
        await menu();
        await click(remove);
        await menu();
        await click(add);
        await pumpUntil(tester, () => find.text('inReadLater'.tr).evaluate().isNotEmpty);
        if (!wide) {
          await back(details);
          await tester.pumpWidget(const SizedBox.shrink());
          Get.reset();
        }

        offline = true;
        await pumpOperation(tester, appDb.close());
        appDb = AppDb();
        if (!wide) {
          // Relaunch while signed out and offline, with no loaded home cards.
          preferenceSetting.defaultTab.value = TabBarIconNameEnum.favorite;
          await mountHome();
        }
        await openList();
        await pumpUntil(tester, () => row(_eh).evaluate().isNotEmpty);
        expect(find.descendant(of: row(_eh), matching: find.text(_title)), findsOneWidget);
        expect(find.descendant(of: row(_ex), matching: find.text(_otherTitle)), findsOneWidget);
        expect(site.detailRequests, [_eh.url]);
        expect(galleryRequests, 1);

        offline = false;
        final point = tester.getCenter(row(_eh));
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await frames();
        expect(DetailsPageLogic.current!.state.galleryUrl.url, _eh.url);
        await menu();
        await click(remove);
        await back(details);
        await pumpUntil(tester, () => row(_eh).evaluate().isEmpty);
        expect(row(_ex), findsOneWidget);

        site.detailHtml = (_) => throw EHSiteException(type: EHSiteExceptionType.galleryDeleted, message: 'Gallery withdrawn');
        await click(row(_ex));
        expect(find.text('Gallery withdrawn'), findsOneWidget);
        expect(DetailsPageLogic.current!.mainTitleText, _otherTitle);
        expect(site.detailRequests, [_eh.url, _eh.url, _ex.url]);
        expect(site.requestCount, 0);
        final retry = find.descendant(of: details, matching: find.widgetWithText(TextButton, 'refresh'.tr));
        site.detailHtml = (_) => detailPageHtml(_eh, pages: 1);
        await click(retry);
        expect(find.text('invisibleHints'.tr), findsOneWidget);
        site.detailHtml = (gallery) => detailPageHtml(gallery, pages: 1);
        await click(retry);
        await pumpUntil(tester, () => DetailsPageLogic.current?.state.galleryDetails != null);
        expect(DetailsPageLogic.current!.state.galleryDetails!.galleryUrl.url, _ex.url);
        await back(details);
        expect(row(_ex), findsOneWidget);

        site.detailHtml = (_) => delayedDetail.future;
        await click(row(_ex));
        await back(details);
        delayedDetail.completeError(StateError('Offline after leaving'));
        await frames();
        expect(details, findsNothing);
        expect(find.textContaining('Offline after leaving'), findsNothing);
        expect(site.detailRequests.last, _ex.url);

        Finder removeRow(GalleryUrl gallery) => find.descendant(of: row(gallery), matching: find.byTooltip('removeFromReadLater'.tr));
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));
        await click(removeRow(_ex));
        await pumpUntil(tester, () => find.text('readLaterUpdateFailed'.tr).evaluate().isNotEmpty);
        expect(row(_ex), findsOneWidget);
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = OFF'));

        final secondDb = AppDb();
        try {
          expect(await pumpOperation(tester, ReadLaterService(secondDb).add(galleryUrl: _eh.url, title: _title)), isTrue);
        } finally {
          await pumpOperation(tester, secondDb.close());
        }
        expect(row(_eh), findsNothing);
        await click(removeRow(_ex));
        await pumpUntil(tester, () => row(_eh).evaluate().isNotEmpty);
        expect(row(_ex), findsNothing);
        await click(removeRow(_eh));
        await pumpUntil(tester, () => find.text('readLaterEmpty'.tr).evaluate().isNotEmpty);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await frames();
        expect(list, findsNothing);
        if (wide) {
          expect(DetailsPageLogic.current!.mainTitleText, _title);
          await back(details);
          expect(rightRouting.current, Routes.blank);
          expect(card.hitTestable(), findsOneWidget);
        } else {
          expect(Get.currentRoute, Routes.home);
          expect(find.byType(FavoritePage), findsOneWidget);
        }
        expect(site.detailRequests, [_eh.url, _eh.url, _ex.url, _ex.url, _ex.url, _ex.url]);
        expect(galleryRequests, 1);
        expect(tester.takeException(), isNull);
      } finally {
        if (!releaseWrite.isCompleted) {
          releaseWrite.complete();
        }
        if (!delayedDetail.isCompleted) {
          delayedDetail.complete(detailPageHtml(_ex, pages: 1));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: mac, skip: !Platform.isMacOS);
  }

  testWidgets('the list retries failed reads and scrolls loaded titles without another read', (tester) async {
    addTearDown(tester.view.reset);
    try {
      await pumpOperation(tester, appDb.transaction(() async {
        for (var i = 1; i <= 24; i++) {
          await readLaterService.add(galleryUrl: _eh.copyWith(gid: _eh.gid + i).url, title: 'Field notes $i');
        }
        await readLaterService.add(galleryUrl: _eh.url, title: _title);
      }));
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE local_config RENAME TO held_config'));
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
      ));
      await pumpUntil(tester, () => find.text('readLaterLoadFailed'.tr).evaluate().isNotEmpty);
      expect(find.text('readLaterEmpty'.tr), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'refresh'.tr));
      await tester.pump();
      await pumpUntil(tester, () => find.text('readLaterLoadFailed'.tr).evaluate().isNotEmpty);
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE held_config RENAME TO local_config'));
      await tester.tap(find.widgetWithText(TextButton, 'refresh'.tr));
      await pumpUntil(tester, () => find.text(_title).evaluate().isNotEmpty);
      expect(find.text(_eh.url), findsOneWidget);
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE local_config RENAME TO held_config'));
      try {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 640);
        await tester.pump();
        await tester.scrollUntilVisible(find.text('Field notes 1'), 350);
        expect(find.text('Field notes 1').hitTestable(), findsOneWidget);
        expect(find.text('readLaterLoadFailed'.tr), findsNothing);
      } finally {
        await pumpOperation(tester, appDb.customStatement('ALTER TABLE held_config RENAME TO local_config'));
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);
}
