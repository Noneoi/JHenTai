import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/popular/popular_page_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_favorite_totals.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/gallery_favorite_total.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _book = GalleryUrl(isEH: true, gid: 1, token: 'fixture001');

String _html(GalleryUrl url, String? count) => detailPageHtml(url, pages: 2) + (count == null ? '' : '<div id="favcount">$count</div>');

GalleryDetail _parse(GalleryUrl url, String? count) => EHSpiderParser.detailPage2GalleryAndDetailAndApikey(Headers(), _html(url, count)).galleryDetails;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  test('missing and malformed counts stay unknown on a valid detail page', () {
    for (final raw in [null, '', 'unknown', '-1', '1,2 times', '3 pages', '12.5 times']) {
      expect(_parse(_book, raw).favoriteCount, isNull, reason: raw);
    }
    for (final (raw, count) in [('Never', 0), (' 0 times ', 0), ('Once', 1), ('39 times', 39), ('1,283 times', 1283)]) {
      expect(_parse(_book, raw).favoriteCount, count, reason: raw);
    }
  });

  test('only the accepted site and edition publish, and older captures cannot replace a newer unknown', () {
    final index = GalleryFavoriteTotals();
    final detail = _parse(_book, 'Once');
    final now = DateTime.now();
    final lifetime = (fetchedAt: now.subtract(const Duration(seconds: 5)), expiresAt: now.add(const Duration(minutes: 1)));
    index.identify(detail, _book.copyWith(isEH: false).url, lifetime);
    index.opened(detail);
    expect(index.lookup(_book.url), isNull);
    index.identify(detail, _book.url, lifetime);
    expect(index.lookup(_book.url), isNull);
    index.opened(detail);
    expect(index.lookup(_book.url), (count: 1, fetchedAt: lifetime.fetchedAt));
    expect(index.lookup(_book.copyWith(isEH: false).url), isNull);
    expect(index.lookup(_book.copyWith(token: 'fixture002').url), isNull);
    final unknown = _parse(_book, null);
    index.identify(unknown, _book.url, (fetchedAt: now, expiresAt: lifetime.expiresAt));
    index.opened(unknown);
    index.opened(detail);
    expect(index.lookup(_book.url), isNull);
    final expired = _parse(_book.copyWith(gid: 2), 'Once');
    index.identify(expired, expired.galleryUrl.url, (fetchedAt: lifetime.fetchedAt, expiresAt: now));
    index.opened(expired);
    expect(index.lookup(expired.galleryUrl.url), isNull);

    for (var gid = 1; gid <= GalleryFavoriteTotals.capacity + 1; gid++) {
      final row = _parse(_book.copyWith(gid: gid), 'Never');
      index.identify(row, row.galleryUrl.url, (fetchedAt: DateTime.now(), expiresAt: lifetime.expiresAt));
      index.opened(row);
    }
    expect(index.lookup(_book.url), isNull);
    expect(index.lookup(_book.copyWith(gid: 2).url)?.count, 0);
  });

  test('clearing one page or the entire cache invalidates late detail results', () {
    final index = GalleryFavoriteTotals();
    final detail = _parse(_book, 'Once');
    final other = _parse(_book.copyWith(isEH: false), 'Never');
    final now = DateTime.now();
    final lifetime = (fetchedAt: now.subtract(const Duration(minutes: 1)), expiresAt: now.add(const Duration(minutes: 1)));
    index.identify(detail, _book.url, lifetime);
    index.identify(other, other.galleryUrl.url, lifetime);
    index.invalidate('${_book.url}?p=0');
    index.opened(detail);
    index.opened(other);
    expect(index.lookup(_book.url), isNull);
    expect(index.lookup(other.galleryUrl.url)?.count, 0);
    index.identify(other, other.galleryUrl.url, lifetime);
    index.clear();
    index.opened(other);
    expect(index.lookup(other.galleryUrl.url), isNull);
  });

  testWidgets('Popular cards use the supplying site and original cache time, across list modes, refresh and expiry', (t) async {
    final fixture = (await t.runAsync(GallerySelectionFixture.create))!;
    addTearDown(fixture.close);
    final site = (await t.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
    addTearDown(site.close);
    final oldDownloads = galleryDownloadService, oldProgress = readProgressService, oldQuick = quickSearchService;
    final oldStyle = styleSetting, oldPrefs = preferenceSetting, oldAdvanced = advancedSetting, oldToast = FToast().context;
    addTearDown(() {
      t.view.reset();
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      quickSearchService = oldQuick;
      styleSetting = oldStyle;
      preferenceSetting = oldPrefs;
      advancedSetting = oldAdvanced;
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
    ehSetting.redirect2Eh.value = true;
    final mirror = _book.copyWith(isEH: false);
    final legacy = _book.copyWith(gid: 2);
    site.popular = favoritePageHtml([
      (1, 'Mirror', 'Non-H'),
      (1, 'Original', 'Non-H'),
      (2, 'Older page', 'Manga'),
      for (int i = 3; i < 30; i++) (i, 'Study $i', 'Non-H'),
    ]).replaceFirst(_book.url, mirror.url);
    String? count = 'Never';
    site.detail = (url) => _html(url, count);
    final index = ehRequest.favoriteTotals;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1240, 800);

    Future<void> frames() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 420));
      await t.pump();
    }

    Finder total(GalleryUrl address, String text) => find.descendant(
          of: find.byWidgetPredicate((w) => w is GalleryFavoriteTotalLabel && w.address.url == address.url, skipOffstage: false),
          matching: find.text('galleryTotal'.trParams({'count': text}), skipOffstage: false),
          skipOffstage: false,
        );
    Future<DetailsPageLogic> open(String title) async {
      final card = find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == title, skipOffstage: false).hitTestable();
      await pumpUntil(t, () => card.evaluate().length == 1);
      await t.tap(card, kind: PointerDeviceKind.mouse);
      await frames();
      await pumpUntil(t, () => DetailsPageLogic.current?.mainTitleText == title && DetailsPageLogic.current?.state.loadingState == LoadingState.success);
      await frames();
      return DetailsPageLogic.current!;
    }

    try {
      await pumpOperation(t, fixture.cacheDetail(legacy, _html(legacy, '27 times')));
      await t.pumpWidget(GetMaterialApp(
        initialRoute: Routes.home,
        getPages: Routes.pages,
        navigatorObservers: [FullScreenPageObserver()],
        translations: LocaleText(),
        locale: const Locale('en', 'US'),
        supportedLocales: const [Locale('en', 'US')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
      ));
      await pumpUntil(t, () => total(_book, '—').evaluate().isNotEmpty);
      final scroll = Get.find<PopularPageLogic>().state.scrollController;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await frames();
      scroll.jumpTo(0);
      await frames();
      expect(site.requests, [('GET', '/popular')]);

      // A cached detail with no original timestamp can't supply a dated count.
      final old = await open('Older page');
      expect(old.state.galleryDetails!.favoriteCount, 27);
      expect(total(legacy, '—'), findsOneWidget);
      expect(site.details, isEmpty);

      // A non-UI read can only publish once a real detail route accepts
      // the cached response, without resetting the original capture time.
      await pumpOperation(t, ehRequest.requestDetailPage(galleryUrl: _book.url, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey));
      expect(index.lookup(_book.url), isNull);
      final cache = await pumpOperation(t, EHCacheManager.readCachedGet(_book.url, {'p': 0, 'hc': 0}));
      final captured = cache!.extra[CacheResponse.lifetimeKey] as PageLifetime;
      expect(cache.headers.map, isNot(contains(CacheResponse.lifetimeKey)));
      final page = await open('Mirror');
      expect(page.state.contentUrl.url, _book.url);
      expect(index.lookup(_book.url), (count: 0, fetchedAt: captured.fetchedAt));
      expect(total(mirror, '—'), findsOneWidget);
      expect(total(_book, '0'), findsOneWidget);
      expect(site.details, hasLength(1));
      expect(find.byWidgetPredicate((w) => w is Tooltip && (w.message?.contains('${captured.fetchedAt.year}-') ?? false), skipOffstage: false), findsOneWidget);
      for (final mode in ListMode.values) {
        styleSetting.listMode.value = mode;
        await frames();
        expect(total(_book, '0'), findsOneWidget, reason: mode.name);
        expect(total(mirror, '—'), findsOneWidget, reason: mode.name);
      }
      expect(site.details, hasLength(1));
      expect(site.metadata, isEmpty);
      count = '1,283 times';
      await pumpOperation(t, page.handleRefresh());
      await frames();
      expect(total(_book, '1283'), findsOneWidget);
      count = null;
      await pumpOperation(t, page.handleRefresh());
      await frames();
      expect(total(_book, '—'), findsOneWidget);
      count = 'Once';
      await pumpOperation(t, page.handleRefresh());
      await frames();
      expect(total(_book, '1'), findsOneWidget);
      networkSetting.pageCacheMaxAge.value = Duration.zero;
      await frames();
      expect(total(_book, '—'), findsOneWidget);
      expect(site.details, hasLength(4));
      expect(site.requests, hasLength(5));
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      await pumpOperation(t, site.close());
      await pumpOperation(t, fixture.close());
    }
  }, variant: mac);
}
