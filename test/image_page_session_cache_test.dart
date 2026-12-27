import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken, DioException, RequestOptions;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart' show GallerySelectionFixture;
import 'fixtures/linked_gallery_pages.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final ex = imageLink(7, isEH: false);
  final eh = imageLink(7);
  late FavoriteBrowseSite site;
  late int requests;

  String page(String label) => imagePageHtml(ex).replaceFirst('image-7.png', '$label.png').replaceFirst("nl('sample')", "nl('$label')");

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    // The fixture maps both canonical hosts to its own IPv4 loopback server.
    site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    requests = 0;
    site.imagePage = (_) => page('reply-${++requests}');
  });

  Future<GalleryImage> lookup({String? href, bool refresh = false, String? key, CancelToken? token}) => ehRequest.requestImagePage(
        href ?? ex.url,
        reloadKey: key,
        useCacheIfAvailable: !refresh,
        cancelToken: token,
        parser: EHSpiderParser.imagePage2GalleryImage,
      );

  Future<GalleryImage?> reopen() async {
    final reader = _Reader(ex.url);
    try {
      await reader.executor.join(withWaiting: true);
      return reader.state.images[6];
    } finally {
      await reader.finish();
    }
  }

  Future<List<DioCacheData>> rows() => (appDb.select(appDb.dioCache)..where((row) => row.url.equals(ex.url))).get();

  for (final change in ['EX access', 'member', 'sign out and back in', 'site round trip', 'client']) {
    test('a held image page cannot overwrite the new cache or cookie after a $change change', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      site.imagePage = (request) async {
        if (++requests == 1) {
          started.complete();
          await release.future;
          request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=synthetic-old');
          return page('old');
        }
        return page('new');
      };
      final first = _Reader(ex.url);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        first.state.updateVisibleImageIndices([7]);
        expect(first.state.parseImageUrlStates[6], LoadingState.loading);
        switch (change) {
          case 'EX access':
            expect(ehSetting.site.value, 'EH');
            await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-current')]);
          case 'member':
            site.expectedMember = 992;
            await ehRequest.storeEHCookies([Cookie('ipb_member_id', '992')]);
            userSetting.ipbMemberId.value = 992;
          case 'sign out and back in':
            await ehRequest.removeAllCookies();
            userSetting.ipbMemberId.value = null;
            await ehRequest.storeEHCookies([Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
            userSetting.ipbMemberId.value = 991;
          case 'site round trip':
            ehSetting.site.value = 'EX';
            ehSetting.site.value = 'EH';
          case 'client':
            final loopback = HttpOverrides.current!;
            ehRequest = EHRequest();
            try {
              await HttpOverrides.runWithHttpOverrides(ehRequest.doInitBean, loopback);
            } finally {
              HttpOverrides.global = loopback;
            }
        }
        expect(ehRequest.matchesCurrentAccount, isTrue);
        expect((await lookup(refresh: true)).reloadKey, 'new');
        final before = (await rows()).single;
        release.complete();
        await first.executor.join(withWaiting: true);
        expect(first.state.images[6], isNull);
        expect(first.state.parseImageUrlStates[6], LoadingState.idle);
        expect(ehRequest.cookies.any((c) => c.name == 'igneous' && c.value == 'synthetic-old'), isFalse);
        expect((await rows()).single, before);
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await first.finish();
      }
      final image = await reopen();
      expect(image?.url, 'https://example.invalid/new.png');
      expect(image?.reloadKey, 'new');
      expect(requests, 2);
    });
  }

  test('a session change while opening the socket rejects the old GET before the server receives it', () async {
    site.afterSocketOpen = (_, __) async {
      site.afterSocketOpen = null;
      await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-changed')]);
    };
    await expectLater(lookup(), throwsA(isA<EHSiteException>()));
    expect(site.requests, isEmpty);
    expect(await rows(), isEmpty);
    expect((await lookup()).reloadKey, 'reply-1');
    expect(requests, 1);
  });

  test('an offscreen response discarded before close is not a new reader cache hit', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    site.imagePage = (_) async {
      if (++requests == 1) {
        started.complete();
        await release.future;
        return page('old');
      }
      return page('new');
    };
    final first = _Reader(ex.url);
    try {
      await started.future.timeout(const Duration(seconds: 5));
      first.state.updateVisibleImageIndices([7]);
      await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-changed')]);
      release.complete();
      await first.executor.join(withWaiting: true);
      expect(first.state.images[6], isNull);
      expect(await rows(), isEmpty);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      await first.finish();
    }
    expect((await reopen())?.reloadKey, 'new');
    expect((await reopen())?.reloadKey, 'new');
    expect(requests, 2);
  });

  test('completed lookups are reused on reopen only in the original session', () async {
    expect((await reopen())?.reloadKey, 'reply-1');
    expect((await reopen())?.reloadKey, 'reply-1');
    await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-next')]);
    expect((await reopen())?.reloadKey, 'reply-2');
    expect((await lookup()).reloadKey, 'reply-2');
    ehSetting.site.value = 'EX';
    expect((await lookup()).reloadKey, 'reply-3');
    expect((await lookup()).reloadKey, 'reply-3');
    expect(requests, 3);
  });

  test('anonymous public lookups hit without using the signed-in cache or matching EX by path', () async {
    expect((await lookup(href: eh.url)).reloadKey, 'reply-1');
    expect((await lookup()).reloadKey, 'reply-2');
    await ehRequest.removeAllCookies();
    userSetting.ipbMemberId.value = null;
    userSetting.ipbPassHash.value = null;
    site.expectSignedIn = false;
    expect((await lookup(href: eh.url)).reloadKey, 'reply-3');
    expect((await lookup(href: eh.url)).reloadKey, 'reply-3');
    expect(requests, 3);
  });

  test('ignore legacy URL rows, keep refresh and expiry semantics and never persist response credentials', () async {
    final legacy = CacheOptions.defaultCacheKeyBuilder(RequestOptions(extra: {EHCacheManager.realUriExtraKey: ex.url}));
    await DioCacheDao.upsertCache(DioCacheData(
      cacheKey: legacy,
      url: ex.url,
      content: utf8.encode(jsonEncode(page('legacy'))),
      headers: utf8.encode('{}'),
      expireDate: DateTime.now().add(const Duration(minutes: 10)),
    ));
    site.imagePage = (request) {
      request.response.headers.add(HttpHeaders.setCookieHeader, 'fixture=synthetic-marker');
      request.response.headers.add(HttpHeaders.authorizationHeader, 'synthetic-marker');
      request.response.headers.add('x-source', 'image');
      if (++requests == 2) {
        expectSync(request.uri.queryParameters['nl'], 'reply-1');
      }
      return page('reply-$requests');
    };
    expect((await lookup()).reloadKey, 'reply-1');
    expect(await EHCacheManager.readCachedGet(ex.url, {}), isNull);
    final fresh = (await rows()).singleWhere((row) => row.cacheKey != legacy);
    final headers = utf8.decode(fresh.headers).toLowerCase();
    expect(headers.contains('synthetic-marker'), isFalse);
    expect(headers.contains('set-cookie'), isFalse);
    expect(headers, contains('x-source'));
    final shorter = fresh.copyWith(expireDate: DateTime.now().add(const Duration(minutes: 1)));
    await DioCacheDao.upsertCache(shorter);
    expect((await lookup()).reloadKey, 'reply-1');
    final renewed = (await DioCacheDao.selectByCacheKey(fresh.cacheKey))!;
    expect(renewed.expireDate.isAfter(shorter.expireDate), isTrue);
    expect((await lookup(refresh: true, key: 'reply-1')).reloadKey, 'reply-2');
    expect((await lookup()).reloadKey, 'reply-2');
    await ehRequest.removeCacheByUrl(ex.url);
    expect(await rows(), isEmpty);
    expect((await lookup()).reloadKey, 'reply-3');
    await ehRequest.removeCacheByUrlPrefix(ex.url);
    expect((await lookup()).reloadKey, 'reply-4');
    await ehRequest.removeAllCache();
    expect((await lookup()).reloadKey, 'reply-5');
    expect(requests, 5);
  });

  test('an expired or malformed image row is fetched again and a failed renewal still serves a valid hit', () async {
    expect((await lookup()).reloadKey, 'reply-1');
    final first = (await rows()).single;
    await DioCacheDao.upsertCache(first.copyWith(expireDate: DateTime.now().subtract(const Duration(minutes: 1))));
    expect((await lookup()).reloadKey, 'reply-2');
    final second = (await rows()).single;
    await DioCacheDao.upsertCache(second.copyWith(headers: utf8.encode('{')));
    expect((await lookup()).reloadKey, 'reply-3');
    final third = (await rows()).single;
    await DioCacheDao.upsertCache(third.copyWith(expireDate: DateTime.now().add(const Duration(minutes: 1))));
    await appDb.customStatement("CREATE TRIGGER deny_touch BEFORE UPDATE ON dio_cache BEGIN SELECT RAISE(ABORT, 'busy'); END");
    expect((await lookup()).reloadKey, 'reply-3');
    expect(requests, 3);
  });

  test('cache write errors and HTTP errors allow a fresh request without replaying a rejected page', () async {
    await appDb.customStatement("CREATE TRIGGER deny_insert BEFORE INSERT ON dio_cache BEGIN SELECT RAISE(ABORT, 'busy'); END");
    expect((await lookup()).reloadKey, 'reply-1');
    expect(await rows(), isEmpty);
    await appDb.customStatement('DROP TRIGGER deny_insert');
    site.offline = true;
    await expectLater(lookup(), throwsA(isA<DioException>()));
    site.offline = false;
    expect((await lookup()).reloadKey, 'reply-2');
    expect((await lookup()).reloadKey, 'reply-2');
    expect(requests, 2);
  });

  test('a replaced session fails explicitly for the standalone caller and a current retry can finish', () async {
    site.imagePage = (_) async {
      if (++requests == 1) {
        await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-changed')]);
      }
      return page('reply-$requests');
    };
    final token = CancelToken();
    await expectLater(lookup(token: token), throwsA(isA<EHSiteException>().having((e) => e.shouldPauseAllDownloadTasks, 'pause all', false)));
    expect(token.isCancelled, isFalse);
    expect(await rows(), isEmpty);
    expect((await lookup(token: token)).reloadKey, 'reply-2');
    expect((await lookup()).reloadKey, 'reply-2');
    expect(requests, 2);
  });
}

class _Reader extends ReadPageLogic {
  _Reader(String href)
      : super(
          readPageInfo: ReadPageInfo(
            mode: ReadMode.online,
            gid: 42,
            token: galleryToken,
            galleryTitle: 'Synthetic',
            initialIndex: 6,
            pageCount: 20,
            galleryUrl: 'https://exhentai.org/g/42/$galleryToken/',
            readProgressRecordStorageKey: 'image-page-scope',
            useSuperResolution: false,
          ),
        ) {
    state.thumbnails[6] = GalleryThumbnail(href: href, thumbUrl: '', isLarge: true);
    onInit();
    state.updateVisibleImageIndices([6]);
    addListenerId('$onlineImageId::6', () {});
    addListenerId('$parseImageUrlStateId::6', () {});
    beginToParseImageUrl(6, false);
  }

  @override
  void onReady() {}

  Future<void> finish() async {
    closeOnlineReader();
    await executor.close();
    state.dispose();
  }
}
