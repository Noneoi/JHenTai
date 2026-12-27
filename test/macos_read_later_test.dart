import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart' show ExtendedNetworkImageProvider, ExtendedRawImage, cacheImageFolderName, keyToMd5;
import 'package:flutter/foundation.dart';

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
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/home_tab_scope.dart';
import 'package:jhentai/src/pages/popular/popular_page_logic.dart';
import 'package:jhentai/src/pages/read_later/read_later_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/gallery_favorite_total.dart';
import 'package:jhentai/src/widget/gallery_library_badges.dart';
import 'package:flutter_rating_bar/flutter_rating_bar.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _eh = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
final _ex = _eh.copyWith(isEH: false);
const _title = 'Coastal field notes';
const _otherTitle = 'Coastal field notes · EX';
const _cardCover = 'https://ehgt.org/w/74/823/65432-m7q4p0s2.webp';
const _detailCover = 'https://ehgt.org/w/81/046/00015-c4j3z6x9.webp';
const _exCover = 'https://s.exhentai.org/w/06/827/09121-z8ba4cd1.webp';

String _withCover(GalleryUrl gallery) => detailPageHtml(gallery, pages: 1).replaceFirst('https://example.invalid/cover.png', _detailCover);

class _LocalImages extends HttpOverrides {}

class _ImageProbe implements HttpClient {
  _ImageProbe(this.port);

  final int port;
  final requests = <String>[];
  final client = _LocalImages().createHttpClient(null)..findProxy = (_) => 'DIRECT';

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url.toString());
    return client.getUrl(Uri.http('127.0.0.1:$port', '/fixture.png'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CoverPath extends PathProviderPlatform {
  _CoverPath(this.path);

  final String path;

  @override
  Future<String> getTemporaryPath() async => path;
}

Future<Object> _imageKey(String url) {
  final provider = ExtendedNetworkImageProvider(galleryImageDisplayUrl(url), cache: true);
  return provider.obtainKey(ImageConfiguration.empty);
}

Future<void> _cacheCover(WidgetTester tester, String url, int width) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(Colors.teal, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = (await tester.runAsync(() => picture.toImage(width, 180)))!;
  picture.dispose();
  PaintingBinding.instance.imageCache.putIfAbsent(await _imageKey(url), () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))));
}

String _exPage(String cover) => favoritePageHtml([(_ex.gid, _title, 'Non-H')], tokenAt: (_) => _ex.token)
    .replaceFirst(_eh.url, _ex.url)
    .replaceFirst('https://example.invalid/cover', cover);

Future<Gallery> _loadCard() async {
  final page = await ehRequest.requestGalleryPage(url: 'https://exhentai.org/popular', parser: EHSpiderParser.galleryPage2GalleryPageInfo);
  return page.galleries.single;
}

Future<void> _saveVerifiedCard(WidgetTester tester) async {
  final site = await pumpOperation(tester, FavoriteBrowseSite.start(allowEx: true));
  try {
    site.popular = _exPage(_exCover);
    final fresh = await pumpOperation(tester, _loadCard());
    await pumpOperation(tester, readLaterService.add(galleryUrl: _ex.url, title: _title, gallery: fresh));
  } finally {
    await pumpOperation(tester, site.close());
  }
}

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
        return GalleryPageInfo(galleries: [selectionGallery(_eh.gid, pages: 1, title: _title)..cover.url = _cardCover]);
      };
      site.detailHtml = (gallery) => offline ? throw StateError('Offline') : _withCover(gallery);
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
          final icon = find.widgetWithIcon(IconButton, Icons.bookmarks_outlined);
          final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await pointer.moveTo(tester.getCenter(icon));
          await tester.pump(const Duration(seconds: 1));
          expect(find.text('readLater'.tr), findsOneWidget);
          expect(find.byTooltip('readLater'.tr), findsNothing);
          await click(icon);
          expect(find.widgetWithIcon(IconButton, Icons.bookmarks), findsOneWidget);
          expect(isRouteAtTop(Routes.readLater), isTrue);
          expect(Navigator.of(tester.element(list)), same(Get.nestedKey(left)!.currentState));
          expect(find.descendant(of: list, matching: find.byType(BackButton)), findsNothing);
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
        if (wide) {
          await openList();
          await pumpUntil(tester, () => row(_ex).evaluate().isNotEmpty);
          expect(rightRouting.current, Routes.blank);
          await click(find.widgetWithIcon(IconButton, Icons.whatshot_outlined));
        }

        // The quick action works without a session or a connection. A failed write can be retried.
        offline = true;
        final quick = find.byKey(ValueKey('gallery-read-later-card-0-${_eh.gid}'), skipOffstage: false);
        await pumpUntil(tester, () => quick.hitTestable().evaluate().isNotEmpty);
        expect(tester.widget<IconButton>(quick).tooltip, '${'addToReadLater'.tr}\n$_title');
        expect(userSetting.hasLoggedIn(), isFalse);
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));
        await click(quick);
        await pumpUntil(tester, () => find.text('readLaterUpdateFailed'.tr).evaluate().isNotEmpty);
        await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = OFF'));
        expect(await pumpOperation(tester, readLaterService.contains(_eh.url)), isFalse);
        await tester.tap(quick.hitTestable(), kind: PointerDeviceKind.mouse);
        await tester.tap(quick.hitTestable(), kind: PointerDeviceKind.mouse);
        await pumpUntil(tester, () => find.text('inReadLater'.tr).evaluate().isNotEmpty);
        await click(quick);
        final saved = await pumpOperation(tester, readLaterService.listEntries());
        expect(saved.map((entry) => entry.galleryUrl.url), [_eh.url, _ex.url]);
        expect(saved.first.title, _title);
        expect(saved.first.coverUrl, _cardCover);
        expect(details, findsNothing);
        expect(site.detailRequests, isEmpty);
        expect(site.requestCount, 0);
        expect(galleryRequests, 1);
        if (wide) {
          await openList();
          await pumpUntil(tester, () => row(_eh).evaluate().isNotEmpty);
          await click(find.widgetWithIcon(IconButton, Icons.whatshot_outlined));
        }
        await pumpOperation(tester, readLaterService.remove(_eh.url));
        offline = false;
        await click(card);
        final originalDetail = DetailsPageLogic.current!;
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
        expect((await pumpOperation(tester, readLaterService.listEntries())).first.coverUrl, _detailCover);
        expect(find.descendant(of: list, matching: find.byType(EHImage)), findsNothing);
        expect(find.descendant(of: row(_eh), matching: find.text('EH')), findsOneWidget);
        expect(find.descendant(of: row(_ex), matching: find.text('EX')), findsOneWidget);
        expect(find.descendant(of: list, matching: find.textContaining('https://')), findsNothing);
        await click(find.descendant(of: row(_ex), matching: find.byIcon(Icons.info_outline_rounded)));
        expect(find.text(_ex.url), findsOneWidget);
        expect(find.text(_eh.url), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await frames();
        expect(find.byType(AlertDialog), findsNothing);
        expect(row(_ex), findsOneWidget);
        expect(site.detailRequests, [_eh.url]);
        expect(galleryRequests, 1);

        if (wide) {
          expect(DetailsPageLogic.current, same(originalDetail));
          expect(rightRouting.current, Routes.details);
          expect(tester.getRect(list).right, lessThanOrEqualTo(tester.getRect(details).left));
          await menu();
          await click(remove);
          await pumpUntil(tester, () => row(_eh).evaluate().isEmpty);
          await menu();
          await click(add);
          await pumpUntil(tester, () => row(_eh).evaluate().isNotEmpty);
        }
        offline = false;
        final point = tester.getCenter(row(_eh));
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await frames();
        expect(DetailsPageLogic.current!.state.galleryUrl.url, _eh.url);
        expect(DetailsPageLogic.current!.openedFromReadLater, isTrue);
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
        expect(details, wide ? findsOneWidget : findsNothing);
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
        if (wide) {
          expect(DetailsPageLogic.current, same(originalDetail));
          expect(DetailsPageLogic.current!.mainTitleText, _title);
          await back(details);
          expect(rightRouting.current, Routes.blank);
          expect(list, findsOneWidget);
          await click(find.widgetWithIcon(IconButton, Icons.whatshot_outlined));
          expect(card.hitTestable(), findsOneWidget);

          // A separately pushed route still owns its back action.
          Get.toNamed(Routes.readLater, id: right);
          await frames();
          expect(Navigator.of(tester.element(list)), same(Get.nestedKey(right)!.currentState));
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await frames();
          expect(list, findsNothing);
          expect(rightRouting.current, Routes.blank);
          expect(card.hitTestable(), findsOneWidget);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await frames();
          expect(list, findsNothing);
          expect(Get.currentRoute, Routes.home);
          expect(find.byType(FavoritePage), findsOneWidget);

          // Crossing the breakpoint maps the drawer route to the left tab and back.
          await openList();
          tester.view.physicalSize = const Size(1240, 800);
          await frames();
          await pumpUntil(tester, () => find.text('readLaterEmpty'.tr).evaluate().isNotEmpty);
          expect(isRouteAtTop(Routes.readLater), isTrue);
          expect(Navigator.of(tester.element(list)), same(Get.nestedKey(left)!.currentState));
          expect(rightRouting.current, Routes.blank);
          tester.view.physicalSize = Size(width, 800);
          await frames();
          await pumpUntil(tester, () => find.text('readLaterEmpty'.tr).evaluate().isNotEmpty);
          expect(Get.currentRoute, Routes.readLater);
          await back(list);
          expect(Get.currentRoute, Routes.home);
        }
        expect(site.detailRequests, [_eh.url, _eh.url, _ex.url, _ex.url, _ex.url, _ex.url]);
        expect(galleryRequests, 1);

        if (wide) {
          // Switch books above an ordinary detail, then repeat above a blank column.
          // The last two have the same site, title and GID but different tokens.
          final books = [for (var gid = 51; gid <= 54; gid++) _eh.copyWith(gid: gid), _eh.copyWith(gid: 54, token: 'sample0088')];
          for (final book in books) {
            await pumpOperation(tester, readLaterService.add(galleryUrl: book.url, title: 'Study ${book.gid}'));
          }
          site.detailHtml = _withCover;
          await click(card);
          final original = DetailsPageLogic.current!;
          await openList();
          final allDetails = find.byType(DetailsPage, skipOffstage: false);
          for (final withOriginal in [true, false]) {
            final start = site.detailRequests.length;
            DetailsPage? previous;
            for (final book in books) {
              await pumpUntil(tester, () => row(book).evaluate().isNotEmpty);
              await tester.ensureVisible(row(book));
              await tester.pump();
              await click(row(book));
              expect(allDetails, findsNWidgets(withOriginal ? 2 : 1));
              if (previous != null) {
                expect(previous.logic.isClosed, isTrue);
                expect(Get.isRegistered<DetailsPageLogic>(tag: previous.tag), isFalse);
              }
              previous = tester.widget<DetailsPage>(details);
              expect(DetailsPageLogic.current, same(previous.logic));
              expect(previous.logic.state.galleryUrl.url, book.url);
            }
            final reloaded = await pumpOperation(tester, readLaterService.listEntries());
            expect(reloaded.map((book) => book.galleryUrl.url), books.reversed.map((book) => book.url));
            expect(reloaded.map((book) => book.coverUrl), everyElement(_detailCover));
            final covers = await pumpOperation(tester, (appDb.select(appDb.localConfig)..where((row) => row.configKey.equals('readLaterCover'))).get());
            expect(covers.map((cover) => cover.subConfigKey), unorderedEquals(books.map((book) => book.url)));
            await click(row(books.last));
            expect(site.detailRequests.skip(start), books.map((book) => book.url));
            expect(DetailsPageLogic.current, same(previous!.logic));
            if (withOriginal) {
              await back(details);
              expect(DetailsPageLogic.current, same(original));

              // A held Escape closes only the route above the standalone Read Later detail.
              await tester.ensureVisible(row(books.first));
              await tester.pump();
              await click(row(books.first));
              final standalone = DetailsPageLogic.current!;
              expect(standalone.openedFromReadLater, isTrue);
              toRoute(Routes.quickSearch);
              await frames();
              expect(rightRouting.current, Routes.quickSearch);
              await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
              await frames();
              await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
              await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
              await frames();
              expect(rightRouting.current, Routes.details);
              expect(DetailsPageLogic.current, same(standalone));

              await tester.tapAt(tester.getCenter(details), kind: PointerDeviceKind.mouse, buttons: kBackMouseButton);
              await frames();
              expect(DetailsPageLogic.current, same(original));
            } else {
              for (final size in [const Size(420, 800), const Size(1240, 800)]) {
                final beforeResize = site.detailRequests.length;
                tester.view.physicalSize = size;
                await frames();
                await frames();
                expect(allDetails, findsOneWidget);
                expect(DetailsPageLogic.current!.state.galleryUrl.url, books.last.url);
                expect(site.detailRequests.skip(beforeResize), [books.last.url]);
              }
            }
            await back(details);
            expect(allDetails, findsNothing);
            expect(DetailsPageLogic.current, isNull);
            expect(rightRouting.current, Routes.blank);
            expect(list, findsOneWidget);
          }

          // Disable just the pending book. Its compact remove target sits
          // inside the same gesture detector that opens the whole card.
          tester.view.physicalSize = const Size(1193, 800);
          await frames();
          expect(tester.getSize(list).width, closeTo(422, 2));
          final target = books.last;
          final neighbor = books[books.length - 2];
          final button = find.ancestor(of: removeRow(target), matching: find.byType(IconButton));
          await pumpOperation(
              tester,
              appDb.customStatement(
                  "CREATE TRIGGER keep_book BEFORE DELETE ON local_config WHEN OLD.config_key = 'readLater' BEGIN SELECT RAISE(ABORT, 'held'); END"));
          for (final reject in [true, false]) {
            await tester.ensureVisible(row(target));
            await frames();
            final start = site.detailRequests.length;
            final held = Completer<void>(), release = Completer<void>();
            final pending = appDb.transaction(() async {
              held.complete();
              await release.future;
            });
            try {
              await pumpOperation(tester, held.future);
              final point = tester.getCenter(removeRow(target));
              if (reject) {
                await tester.tapAt(point, kind: PointerDeviceKind.mouse);
              } else {
                Focus.of(tester.element(find.descendant(of: row(target), matching: find.byIcon(Icons.bookmark_remove_outlined)))).requestFocus();
                await tester.pump();
                await tester.sendKeyEvent(LogicalKeyboardKey.enter);
              }
              await tester.pump();
              expect(tester.widget<IconButton>(button).onPressed, isNull);
              await tester.tapAt(point, kind: PointerDeviceKind.mouse);
              await frames();
              expect(rightRouting.current, Routes.blank);
              expect(allDetails, findsNothing);
              await click(row(target));
              expect(site.detailRequests.skip(start), isEmpty);
              expect(rightRouting.current, Routes.blank);
              await click(find.descendant(of: row(neighbor), matching: find.byIcon(Icons.info_outline_rounded)));
              expect(find.text(neighbor.url), findsOneWidget);
              await tester.sendKeyEvent(LogicalKeyboardKey.escape);
              await frames();
            } finally {
              release.complete();
              await pumpOperation(tester, pending);
            }
            if (reject) {
              await pumpUntil(tester, () => find.text('readLaterUpdateFailed'.tr).evaluate().isNotEmpty);
              expect(tester.widget<IconButton>(button).onPressed, isNotNull);
              await pumpOperation(tester, appDb.customStatement('DROP TRIGGER keep_book'));
              expect(site.detailRequests.skip(start), isEmpty);
              await click(row(target));
              expect(site.detailRequests.skip(start), [target.url]);
              await back(details);
            } else {
              await pumpUntil(tester, () => row(target).evaluate().isEmpty);
              expect(rightRouting.current, Routes.blank);
              expect(site.detailRequests.skip(start), isEmpty);
              final remaining = await pumpOperation(tester, readLaterService.listEntries());
              expect(remaining.map((entry) => entry.galleryUrl.url), books.reversed.skip(1).map((book) => book.url));
            }
          }
        }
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

  testWidgets('saved titles use the original two-line heading with full text and address available by keyboard', (tester) async {
    const work = '風の図書室 | 风的图书室';
    const original = '  [Paper Garden (Aoi)] $work [Chinese]  ';
    const untouched = ['[春日手记]', '[Field] 小路 [English]', '[A (B)] [Chinese]', '[A (B)] 山 [Draft]', '[A (B)] [Part I] 山 [Chinese]', '一'];
    addTearDown(tester.view.reset);
    try {
      for (final (index, title) in untouched.indexed) {
        await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.copyWith(gid: 100 + index).url, title: title));
      }
      await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: original));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(422, 1350);
      const zh = Locale('zh', 'CN');
      await tester.pumpWidget(GetMaterialApp(
        locale: zh,
        supportedLocales: const [zh],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        translations: LocaleText(),
        home: const ReadLaterPage(),
      ));
      await pumpUntil(tester, () => find.text(original).evaluate().isNotEmpty);
      for (final title in untouched) {
        expect(find.text(title), findsOneWidget);
      }
      expect(find.text(original), findsOneWidget);
      expect(tester.widget<Text>(find.text(original)).maxLines, 2);
      expect(find.text('0P'), findsNothing);
      expect(find.byType(EHGalleryListCard), findsNWidgets(untouched.length + 1));
      expect(find.text('#42'), findsOneWidget);
      expect(find.text(_eh.url), findsNothing);
      final row = find.byKey(ValueKey(_eh.url));
      final info = find.descendant(of: row, matching: find.byTooltip('galleryInformation'.tr));
      final remove = find.descendant(of: row, matching: find.byTooltip('removeFromReadLater'.tr));
      expect(tester.getRect(info).height, 32);
      expect(tester.getRect(remove).height, 32);
      expect(tester.getRect(remove).overlaps(tester.getRect(info)), isFalse);
      Focus.of(tester.element(find.descendant(of: row, matching: find.byIcon(Icons.info_outline_rounded)))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final fields = tester.widgetList<SelectableText>(find.descendant(of: find.byType(AlertDialog), matching: find.byType(SelectableText)));
      expect(fields.map((field) => field.data), [original, _eh.url]);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(DetailsPage), findsNothing);
      expect(fixture.network.detailRequests, isEmpty);
      expect(fixture.network.requestCount, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('the first list open borrows a cached WebP from EH history for a saved card without a cover', (tester) async {
    const url = 'https://ehgt.org/w/05/012/03456-g7h8j9k0.webp';
    final paths = PathProviderPlatform.instance;
    final client = debugNetworkImageHttpClientProvider;
    var requests = 0;
    PathProviderPlatform.instance = _CoverPath(fixture.root.path);
    debugNetworkImageHttpClientProvider = () {
      requests++;
      throw StateError('Unexpected image request');
    };
    try {
      final book = LocalConfigData(configKey: 'readLater', subConfigKey: _eh.url, value: _title, utime: '5');
      final snapshot = jsonEncode({
        'galleryUrl': _eh.url,
        'tags': ['other:paper'],
        'rating': 4.5,
      });
      await pumpOperation(tester, appDb.into(appDb.localConfig).insert(book));
      await pumpOperation(tester, appDb.into(appDb.localConfig).insert(book.copyWith(configKey: 'readLaterCover', value: snapshot)));
      final history = gallery2GalleryHistoryModel(selectionGallery(_eh.gid)..cover.url = url);
      final row = GalleryHistoryV2Data(gid: _eh.gid, jsonBody: jsonEncode(history), lastReadTime: gallerySelectionPublishTime);
      await pumpOperation(tester, appDb.into(appDb.galleryHistoryV2).insert(row));
      await pumpOperation(tester, appDb.close());
      appDb = AppDb();
      await pumpOperation(tester, appDb.customStatement('PRAGMA query_only = ON'));

      // A 2 x 3 lossless WebP under the ordinary gallery card's disk key, with no decoded image in memory.
      final cache = Directory('${fixture.root.path}/$cacheImageFolderName')..createSync();
      File('${cache.path}/${keyToMd5(galleryImageDisplayUrl(url))}').writeAsBytesSync(base64Decode('UklGRhgAAABXRUJQVlA4TAwAAAAvAYAAAKhlAYrY/wA='));
      await tester.pumpWidget(GetMaterialApp(locale: const Locale('en', 'US'), translations: LocaleText(), home: const ReadLaterPage()));
      await pumpUntil(tester, () => find.byType(EHGalleryListCard).evaluate().isNotEmpty);
      final gallery = tester.widget<EHGalleryListCard>(find.byType(EHGalleryListCard)).gallery;
      expect(gallery.cover.url, url);
      expect(gallery.tags['other']!.single.tagData.key, 'paper');
      expect(gallery.rating, 4.5);
      await pumpUntil(tester, () => find.byType(ExtendedRawImage).evaluate().isNotEmpty);
      final image = tester.widget<ExtendedRawImage>(find.byType(ExtendedRawImage)).image!;
      expect((image.width, image.height), (2, 3));
      expect(requests, 0);
      expect(fixture.network.detailRequests, isEmpty);
      expect(fixture.network.requestCount, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      PathProviderPlatform.instance = paths;
      debugNetworkImageHttpClientProvider = client;
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('loaded covers obey no-image mode, exact addresses, and both kinds of EX cookie changes', (tester) async {
    final oldUser = userSetting, oldAdvanced = advancedSetting, oldStyle = styleSetting;
    styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
    final network = fixture.network;
    userSetting = UserSetting()
      ..ipbMemberId.value = 991
      ..ipbPassHash.value = 'fixture-secret';
    advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
    network.matchesCurrentAccount = true;
    addTearDown(() {
      tester.view.reset();
      userSetting = oldUser;
      advancedSetting = oldAdvanced;
      styleSetting = oldStyle;
    });
    final alternate = _eh.copyWith(token: 'sample0999');
    Finder row(GalleryUrl url) => find.byKey(ValueKey(url.url));
    Finder frame(GalleryUrl url) => find.descendant(of: row(url), matching: find.byType(ExtendedRawImage));
    int? width(GalleryUrl url) => tester.widget<ExtendedRawImage>(frame(url)).image?.width;
    try {
      await _cacheCover(tester, _cardCover, 100);
      await _cacheCover(tester, _detailCover, 110);
      await _cacheCover(tester, _exCover.replaceFirst('s.exhentai.org', 'ehgt.org'), 120);
      await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: _title, gallery: selectionGallery(_eh.gid)..cover.url = _cardCover));
      await _saveVerifiedCard(tester);
      await pumpOperation(tester, readLaterService.add(galleryUrl: alternate.url, title: _title));
      final saved = await pumpOperation(tester, (appDb.select(appDb.localConfig)..where((row) => row.configKey.equals('readLaterCover'))).get());
      expect(saved, hasLength(2));
      expect(saved.map((item) => item.value).join(), isNot(contains('991')));
      expect(saved.map((item) => item.value).join(), isNot(contains('synthetic-fixture-hash')));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      await tester.pumpWidget(GetMaterialApp(
        theme: ThemeData.dark(),
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
        getPages: [GetPage(name: Routes.details, page: () => const Scaffold())],
      ));
      await pumpUntil(tester, () => row(_eh).evaluate().isNotEmpty);
      expect(find.byType(EHImage), findsNothing);
      advancedSetting.inNoImageMode.value = false;
      await tester.pumpAndSettle();
      expect(width(_eh), 100);
      expect(width(_ex), 120);
      expect(frame(alternate), findsNothing);
      final legacy = (await pumpOperation(tester, readLaterService.listEntries())).first;
      await pumpOperation(
          tester, readLaterService.rememberGallery(legacy, selectionGallery(alternate.gid).copyWith(galleryUrl: alternate)..cover.url = _detailCover));
      await pumpUntil(tester, () => frame(alternate).evaluate().isNotEmpty);
      expect(width(alternate), 110);
      final art = find.descendant(of: row(_eh), matching: find.byType(EHImage));
      final displayed = tester.state(art);
      await tester.tap(find.descendant(of: row(_eh), matching: find.byIcon(Icons.info_outline_rounded)));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.state(art), same(displayed));
      expect(width(_ex), 120);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.state(art), same(displayed));
      await tester.pumpAndSettle();
      expect(tester.state(art), same(displayed));
      expect(tester.getRect(frame(_eh)).right, lessThan(tester.getRect(find.descendant(of: row(_eh), matching: find.text(_title))).left));
      for (final (target, expected) in [(frame(alternate), alternate), (find.descendant(of: row(_eh), matching: find.text(_title)), _eh)]) {
        await tester.tap(target);
        await tester.pumpAndSettle();
        expect(Get.currentRoute, Routes.details);
        expect((Get.arguments as ReadLaterDetailsPageArgument).entry.galleryUrl.url, expected.url);
        Get.back<void>();
        await tester.pumpAndSettle();
      }
      // A cookie-only update can revoke access before the member preference changes.
      network.matchesCurrentAccount = false;
      network.favoriteSessionRevision.value++;
      await tester.pumpAndSettle();
      expect(frame(_ex), findsNothing);
      expect(width(_eh), 100);
      network.matchesCurrentAccount = true;
      network.ranklistAccountRevision.value++;
      await tester.pumpAndSettle();
      expect(width(_ex), 120);
      userSetting.ipbMemberId.value = 678902;
      await tester.pumpAndSettle();
      expect(frame(_ex), findsNothing);
      expect(width(alternate), 110);
      advancedSetting.inNoImageMode.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(EHImage), findsNothing);
      expect(find.textContaining('https://'), findsNothing);
      await tester.tap(find.descendant(of: row(alternate), matching: find.byIcon(Icons.info_outline_rounded)));
      await tester.pumpAndSettle();
      expect(find.text(alternate.url), findsOneWidget);
      expect(find.text(_eh.url), findsNothing);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: row(alternate), matching: find.byIcon(Icons.bookmark_remove_outlined)));
      await pumpUntil(tester, () => row(alternate).evaluate().isEmpty);
      expect(row(_eh), findsOneWidget);
      expect(row(_ex), findsOneWidget);
      expect(fixture.network.detailRequests, isEmpty);
      expect(fixture.network.requestCount, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('EH history saved before or after a failed detail never publishes the previous vote', (tester) async {
    final oldStyle = styleSetting, oldAdvanced = advancedSetting, oldDownloads = galleryDownloadService, oldProgress = readProgressService;
    final oldUser = userSetting;
    final pending = Completer<String>();
    final site = fixture.network;
    final row = find.byKey(ValueKey(_eh.url));
    Future<void> frames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
    }

    try {
      styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
      advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
      galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      userSetting = UserSetting();
      final html = _withCover(_eh).replaceFirst('<div class="ir" id="rating_image"></div>',
          '<div class="ir rated" id="rating_image" style="background-position:-48px -21px"></div><div id="rating_label">Average: 4.50</div>');
      site.detailHtml = (_) => html;
      final result = await site.requestDetailPage(galleryUrl: _eh.url, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey);
      final detail = result.galleryDetails;
      expect(detail.hasRated, isTrue);
      expect(detail.rating, 1.5);
      expect(detail.realRating, 4.5);
      await pumpOperation(tester, historyService.record(galleryDetail2GalleryHistoryModel(detail)));
      final history = galleryHistoryModel2Gallery((await pumpOperation(tester, historyService.getByPageIndex(0))).single);
      expect(history.rating, 1.5);
      expect(history.hasRated, isFalse);
      expect(userSetting.hasLoggedIn(), isFalse);
      site.detailHtml = (_) => pending.future;
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
        getPages: [GetPage(name: Routes.details, page: DetailsPage.new)],
      ));
      Get.toNamed(Routes.details, arguments: DetailsPageArgument(galleryUrl: _eh, gallery: history));
      await frames();
      final logic = DetailsPageLogic.current!;
      for (final state in [LoadingState.loading, LoadingState.error]) {
        await pumpUntil(tester, () => logic.state.loadingState == state);
        logic.changeReadLater(_eh.url, history.title, save: true);
        expect(await pumpOperation(tester, logic.isSavedForLater(_eh.url)), isTrue);
        final snapshot = await pumpOperation(tester, (appDb.select(appDb.localConfig)..where((row) => row.configKey.equals('readLaterCover'))).getSingle());
        expect(jsonDecode(snapshot.value), isNot(contains('rating')));
        if (state == LoadingState.loading) {
          await pumpOperation(tester, readLaterService.remove(_eh.url));
          pending.completeError(StateError('Offline'));
          await tester.pump(const Duration(seconds: 5));
        }
      }
      await pumpOperation(tester, historyService.deleteAll());
      Get.back<void>();
      await frames();
      await pumpUntil(tester, () => row.hitTestable().evaluate().isNotEmpty);
      expect(find.descendant(of: row, matching: find.byType(RatingBar)), findsNothing);
      expect((await pumpOperation(tester, readLaterService.listEntries())).single.coverUrl, _detailCover);
      site.detailHtml = (_) => html;
      await tester.tap(row);
      await frames();
      await pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.success);
      final repaired = (await pumpOperation(tester, readLaterService.listEntries())).single;
      expect(repaired.gallery.rating, 4.5);
      expect(repaired.gallery.hasRated, isFalse);
      expect(history.rating, 1.5);
    } finally {
      if (!pending.isCompleted) {
        pending.complete(_withCover(_eh));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
      styleSetting = oldStyle;
      advancedSetting = oldAdvanced;
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      userSetting = oldUser;
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('an EX history row, old card and late response cannot transfer their cover to another member', (tester) async {
    const freshCover = 'https://s.exhentai.org/t/ab/ab/abababababababababababababababababababab-1999-800-1200-jpg_250.jpg';
    final site = await pumpOperation(tester, FavoriteBrowseSite.start(allowEx: true));
    final oldStyle = styleSetting, oldAdvanced = advancedSetting, oldDownloads = galleryDownloadService, oldProgress = readProgressService;
    final requested = Completer<void>(), release = Completer<void>();
    final page = find.byType(ReadLaterPage);
    final row = find.byKey(ValueKey(_ex.url));
    Future<void> saveCard(Gallery card) async {
      final logic = PopularPageLogic();
      logic.state.galleries.add(card);
      await pumpOperation(tester, logic.handleAddToReadLater(tester.element(page), card, 0));
    }

    Future<ReadLaterEntry> saved() async => (await pumpOperation(tester, readLaterService.listEntries())).single;
    Future<void> frames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
    }

    try {
      styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
      advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
      galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      ehSetting.site.value = 'EX';
      ehSetting.redirect2Eh.value = false;
      site.popular = _exPage(_exCover);
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
        getPages: [GetPage(name: Routes.details, page: DetailsPage.new)],
      ));
      final card = await pumpOperation(tester, _loadCard());
      final history = galleryHistoryModel2Gallery(gallery2GalleryHistoryModel(card));
      expect(history.cover.url, _exCover);
      site.detail = (gallery) => detailPageHtml(gallery, pages: 1).replaceFirst('https://example.invalid/cover.png', _exCover);
      final earlier = await pumpOperation(
          tester,
          ehRequest.requestDetailPage(
            galleryUrl: _ex.url,
            parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
          ));
      expect(ehRequest.ownsExCover(_ex, earlier.galleryDetails.cover), isTrue);
      await saveCard(card);
      expect((await saved()).coverUrl, _exCover);

      site.search = (_) async {
        requested.complete();
        await release.future;
        return _exPage(_exCover);
      };
      final pending = ehRequest.requestGalleryPage(url: 'https://exhentai.org/', parser: EHSpiderParser.galleryPage2GalleryPageInfo);
      await pumpOperation(tester, requested.future);
      site.expectedMember = 992;
      await pumpOperation(tester, ehRequest.storeEHCookies([Cookie('ipb_member_id', '992')]));
      userSetting.ipbMemberId.value = 992;
      expect(ehRequest.matchesCurrentAccount, isTrue);
      release.complete();
      final lateCard = (await pumpOperation(tester, pending)).galleries.single;
      await saveCard(card);
      await saveCard(earlier.galleryDetails.toGallery());
      expect((await saved()).coverUrl, isNull);
      expect((await saved()).gallery.category, isEmpty);
      expect((await saved()).gallery.pageCount, isNull);
      expect((await saved()).gallery.tags, isEmpty);
      // B really fetched this listing, but cannot borrow A's valid cover.
      site.popular = _exPage('$_exCover?private=1');
      final noCover = await pumpOperation(tester, _loadCard());
      expect(ehRequest.ownsExCover(_ex, noCover.cover), isTrue);
      await saveCard(noCover);
      expect((await saved()).coverUrl, isNull);
      expect((await saved()).gallery.category, 'Non-H');
      site.popular = _exPage(_exCover);
      await pumpOperation(tester, readLaterService.remove(_ex.url));
      await saveCard(lateCard);
      expect((await saved()).coverUrl, isNull);
      await pumpOperation(tester, readLaterService.remove(_ex.url));

      // The title remains usable when the EX detail of a history item fails.
      site.offline = true;
      Get.toNamed(Routes.details, arguments: DetailsPageArgument(galleryUrl: _ex, gallery: history));
      await frames();
      await pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.error);
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(find.descendant(of: find.byType(DetailsPage), matching: find.byType(PopupMenuButton<int>)));
      await pumpUntil(tester, () => find.text('addToReadLater'.tr).hitTestable().evaluate().isNotEmpty);
      await tester.tap(find.text('addToReadLater'.tr));
      await frames();
      expect(await pumpOperation(tester, DetailsPageLogic.current!.isSavedForLater(_ex.url)), isTrue);
      expect((await saved()).title, _title);
      expect((await saved()).coverUrl, isNull);
      Get.back<void>();
      await frames();
      await pumpUntil(tester, () => row.hitTestable().evaluate().isNotEmpty);
      site.offline = false;
      site.detail = (gallery) => detailPageHtml(gallery, pages: 1).replaceFirst('https://example.invalid/cover.png', freshCover);
      await tester.tap(row);
      await frames();
      await pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.success);
      expect((await saved()).coverUrl, freshCover);
      expect((await saved()).gallery.pageCount, 1);
      expect((await saved()).title, _title);
      expect(site.details.map((url) => url.url), [_ex.url, _ex.url]);
      Get.back<void>();
      await frames();
      await saveCard(card);
      expect((await saved()).coverUrl, freshCover);
      final current = await pumpOperation(tester, _loadCard());
      await saveCard(current);
      expect((await saved()).coverUrl, _exCover);
      await saveCard(noCover);
      expect((await saved()).coverUrl, _exCover);
      expect((await saved()).gallery.pageCount, 1);
      expect(site.metadata, isEmpty);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
      await pumpOperation(tester, site.close());
      styleSetting = oldStyle;
      advancedSetting = oldAdvanced;
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('an offstage tab and its obsolete rows never start new image loads', (tester) async {
    const pendingCover = 'https://ehgt.org/ee/ee/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-2800-700-1200-png_250.jpg';
    const nextCover = 'https://ehgt.org/ff/ff/ffffffffffffffffffffffffffffffffffffffff-3700-700-1200-png_250.jpg';
    final originalClient = debugNetworkImageHttpClientProvider, paths = PathProviderPlatform.instance;
    final oldAdvanced = advancedSetting, oldUser = userSetting;
    final server = (await tester.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    final probe = _ImageProbe(server.port);
    await tester.runAsync(() async {
      server.listen((request) {
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII='));
        request.response.close();
      });
    });
    debugNetworkImageHttpClientProvider = () => probe;
    PathProviderPlatform.instance = _CoverPath(fixture.root.path);
    advancedSetting = AdvancedSetting();
    userSetting = UserSetting()..ipbMemberId.value = 991;
    fixture.network.matchesCurrentAccount = true;
    final tab = ValueNotifier<String?>(Routes.readLater);
    final held = Completer<void>(), release = Completer<void>();
    final reloading = Completer<void>(), resume = Completer<void>();
    Future<void> hold(Completer<void> started, Completer<void> until) => appDb.transaction(() async {
          started.complete();
          await until.future;
        });
    final images = find.byType(EHImage, skipOffstage: false);
    final list = find.byType(ListView, skipOffstage: false);
    ScrollController controller() => tester.widget<ListView>(list).controller!;
    try {
      await pumpOperation(tester, appDb.transaction(() async {
        for (var i = 1; i <= 14; i++) {
          await readLaterService.add(galleryUrl: _eh.copyWith(gid: 100 + i).url, title: 'Book $i');
        }
        await readLaterService.add(galleryUrl: _eh.url, title: _title, gallery: selectionGallery(_eh.gid)..cover.url = pendingCover);
      }));
      await _saveVerifiedCard(tester);
      PaintingBinding.instance.imageCache.evict(await _imageKey(_exCover));
      final blocked = hold(held, release);
      await pumpOperation(tester, held.future);
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: HomeTabScope(
          selectedRoute: tab,
          child: ValueListenableBuilder<String?>(
            valueListenable: tab,
            builder: (_, current, child) => Offstage(offstage: current != Routes.readLater, child: child),
            child: const ReadLaterPage(),
          ),
        ),
      ));
      tab.value = Routes.popular;
      await tester.pump();
      release.complete();
      await pumpOperation(tester, blocked);
      await pumpUntil(tester, () => list.evaluate().isNotEmpty);
      expect(images, findsNothing);
      advancedSetting.inNoImageMode.value = true;
      tab.value = Routes.readLater;
      await tester.pumpAndSettle();
      await pumpOperation(tester, readLaterService.listEntries());
      controller().jumpTo(97);
      await tester.pumpAndSettle();
      tab.value = Routes.popular;
      await tester.pump();
      advancedSetting.inNoImageMode.value = false;
      fixture.network.favoriteSessionRevision.value++;
      fixture.network.ranklistAccountRevision.value++;
      await tester.pumpAndSettle();
      expect(images, findsNothing);
      expect(probe.requests, isEmpty);

      await pumpOperation(tester, readLaterService.remove(_ex.url));
      await pumpOperation(tester, readLaterService.remove(_eh.url));
      await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: 'Current', gallery: selectionGallery(_eh.gid)..cover.url = nextCover));
      final reload = hold(reloading, resume);
      await pumpOperation(tester, reloading.future);
      tab.value = Routes.readLater;
      await tester.pumpAndSettle();
      expect(images, findsNothing);
      expect(probe.requests, isEmpty);
      resume.complete();
      await pumpOperation(tester, reload);
      await pumpUntil(tester, () => find.byType(ExtendedRawImage).evaluate().isNotEmpty);
      expect(probe.requests, [nextCover]);
      expect(controller().offset, 97);
      expect(find.text('Current'), findsOneWidget);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      if (!resume.isCompleted) {
        resume.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      tab.dispose();
      debugNetworkImageHttpClientProvider = originalClient;
      PathProviderPlatform.instance = paths;
      advancedSetting = oldAdvanced;
      userSetting = oldUser;
      probe.client.close(force: true);
      await tester.runAsync(() => server.close(force: true));
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('a failed cover retries independently from the local image cache', (tester) async {
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CoverPath(fixture.root.path);
    addTearDown(() => PathProviderPlatform.instance = paths);
    try {
      const failedCover = 'https://ehgt.org/dd/dd/dddddddddddddddddddddddddddddddddddddddd-2000-700-1200-png_250.jpg';
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(100, 640);
      final load = Completer<ImageInfo>();
      PaintingBinding.instance.imageCache.putIfAbsent(await _imageKey(failedCover), () => OneFrameImageStreamCompleter(load.future));
      await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: _title, gallery: selectionGallery(_eh.gid)..cover.url = failedCover));
      await tester.pumpWidget(GetMaterialApp(locale: const Locale('en', 'US'), translations: LocaleText(), home: const ReadLaterPage()));
      await pumpUntil(tester, () => find.byType(EHImage).evaluate().isNotEmpty);
      final bounds = tester.getRect(find.byType(EHImage));
      expect(bounds.height, greaterThan(bounds.width));
      expect(find.text(_title).hitTestable(), findsOneWidget);
      load.completeError(StateError('Offline'));
      await tester.pumpAndSettle();
      final retry = find.byIcon(Icons.refresh_rounded);
      expect(retry, findsOneWidget);
      expect(tester.getRect(retry).overlaps(tester.getRect(find.byTooltip('removeFromReadLater'.tr))), isFalse);
      final cache = Directory('${fixture.root.path}/$cacheImageFolderName')..createSync();
      File('${cache.path}/${keyToMd5(failedCover)}').writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=',
      ));
      await tester.tap(retry);
      await pumpUntil(tester, () => find.byType(ExtendedRawImage).evaluate().isNotEmpty);
      expect(tester.getRect(find.byType(EHImage)), bounds);
      expect(find.byType(DetailsPage), findsNothing);
      expect(fixture.network.detailRequests, isEmpty);
      expect(fixture.network.requestCount, 0);
      expect(find.byTooltip('removeFromReadLater'.tr), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('compact and shared cards keep both actions outside the cover at the splitter limits', (tester) async {
    final oldStyle = styleSetting, oldAdvanced = advancedSetting;
    styleSetting = StyleSetting()..actualLayout = LayoutMode.mobileV2;
    advancedSetting = AdvancedSetting();
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      styleSetting = oldStyle;
      advancedSetting = oldAdvanced;
    });
    final row = find.byKey(ValueKey(_eh.url));
    final cover = find.descendant(of: row, matching: find.byType(EHImage));
    final info = find.descendant(of: row, matching: find.byIcon(Icons.info_outline_rounded));
    final remove = find.descendant(of: row, matching: find.byIcon(Icons.bookmark_remove_outlined));
    final gallery = selectionGallery(_eh.gid, pages: 37)
      ..cover.url = _cardCover
      ..uploader = 'Paper Garden'
      ..language = 'chinese'
      ..favoriteTagIndex = 1;
    gallery.tags['other'] = [GalleryTag(tagData: const TagData(namespace: 'other', key: 'paper', tagName: '纸上风景'))];
    try {
      await _cacheCover(tester, _cardCover, 100);
      await pumpOperation(tester, readLaterService.add(galleryUrl: _eh.url, title: _title, gallery: gallery));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(422, 900);
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
        getPages: [GetPage(name: Routes.details, page: () => const Scaffold())],
      ));
      await pumpUntil(tester, () => cover.evaluate().isNotEmpty);
      expect(find.byType(EHGalleryListCard), findsOneWidget);
      expect(find.text('Paper Garden'), findsOneWidget);
      expect(find.text('纸上风景'), findsOneWidget);
      expect(find.text('37P'), findsOneWidget);
      expect(find.text('ZH'), findsOneWidget);
      expect(find.byType(RatingBar), findsOneWidget);
      expect(find.byType(GalleryFavoriteTotalLabel), findsNothing);
      expect(find.byType(GalleryLibraryBadges), findsNothing);
      expect(find.byIcon(Icons.favorite), findsNothing);
      for (final scale in [1.0, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        for (final width in [100.0, 120.0, 160.0, 200.0, 299.0, 300.0, 301.0, 320.0, 422.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpAndSettle();
          await pumpUntil(tester, () => cover.evaluate().isNotEmpty);
          final bounds = tester.getRect(cover);
          final infoTarget = tester.getRect(find.ancestor(of: info, matching: find.byType(IconButton)));
          final removeTarget = tester.getRect(find.ancestor(of: remove, matching: find.byType(IconButton)));
          expect(bounds.size, width < 300 ? const Size(64, 96) : const Size(112, 168));
          expect(infoTarget.overlaps(bounds) || removeTarget.overlaps(bounds) || infoTarget.overlaps(removeTarget), isFalse);
          // Match the Mac favorites controls where there is room, keep larger targets in narrow panes.
          expect(infoTarget.width, width >= 360 ? 34 : greaterThanOrEqualTo(44));
          expect(removeTarget.height, width >= 360 ? 32 : greaterThanOrEqualTo(44));
          expect(removeTarget.right, lessThanOrEqualTo(width));
          expect(find.text(_title), findsOneWidget);
          expect(find.descendant(of: find.byType(AppBar), matching: find.text('1')), width < 160 ? findsNothing : findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tapAt(bounds.topRight + const Offset(-6, 7));
          await tester.pumpAndSettle();
          expect(Get.currentRoute, Routes.details);
          Get.back<void>();
          await tester.pumpAndSettle();
          await pumpUntil(tester, () => cover.evaluate().isNotEmpty);
        }
      }
      tester.view.physicalSize = const Size(100, 900);
      advancedSetting.inNoImageMode.value = true;
      await tester.pumpAndSettle();
      expect(cover, findsNothing);
      await tester.tap(info);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, _eh.url), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await pumpUntil(tester, () => find.text('readLaterEmpty'.tr).evaluate().isNotEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

  testWidgets('narrow and wide lists at double scale retain the full long title and keyboard scrolling', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final work = '雨后山间小路上的故事' * 30;
    final original = '[Quiet House (Rain)] $work [Japanese]';
    try {
      await pumpOperation(tester, appDb.transaction(() async {
        for (var i = 1; i < 12; i++) {
          await readLaterService.add(galleryUrl: _eh.copyWith(gid: _eh.gid + i).url, title: 'Notebook $i');
        }
        await readLaterService.add(galleryUrl: _eh.url, title: original);
      }));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 580);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: const ReadLaterPage(),
      ));
      await pumpUntil(tester, () => find.text(original).evaluate().isNotEmpty);
      for (final width in [320.0, 422.0, 680.0]) {
        tester.view.physicalSize = Size(width, 580);
        await tester.pumpAndSettle();
        final row = find.byKey(ValueKey(_eh.url));
        final info = find.descendant(of: row, matching: find.byTooltip('galleryInformation'.tr));
        expect(tester.getRect(info).contains(tester.getCenter(row)), isFalse);
        expect(tester.widget<Text>(find.text(original)).maxLines, 2);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text(original), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, original), findsOneWidget);
      expect(find.text(_eh.url), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      expect(scroll.pixels, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(0));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, fixture.close());
    }
  }, variant: mac, skip: !Platform.isMacOS);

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
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(100, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('readLaterEmpty'.tr), findsNothing);
      final retry = find.widgetWithText(TextButton, 'refresh'.tr);
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      await pumpUntil(tester, () => find.text('readLaterLoadFailed'.tr).evaluate().isNotEmpty);
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE held_config RENAME TO local_config'));
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      tester.view.physicalSize = const Size(422, 640);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'refresh'.tr));
      await pumpUntil(tester, () => find.text(_title).evaluate().isNotEmpty);
      expect(find.text(_eh.url), findsNothing);
      expect(find.textContaining(_eh.token), findsNothing);
      await tester.tap(find.descendant(of: find.byKey(ValueKey(_eh.url)), matching: find.byIcon(Icons.info_outline_rounded)));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, _eh.url), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text(_title)), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await pumpUntil(tester, () => find.text(_title).evaluate().isNotEmpty);
      await pumpOperation(tester, appDb.customStatement('ALTER TABLE local_config RENAME TO held_config'));
      try {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 640);
        await tester.pump();
        await tester.scrollUntilVisible(find.text('Field notes 1'), 350);
        await tester.pumpAndSettle();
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
