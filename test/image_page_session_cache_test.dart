import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken, DioException, Headers, RequestOptions;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/loading_state.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/thumbnail_group.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/isolate_service.dart';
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

  for (final returningEarly in [true, false]) {
    test('unmounted EX lookup serves a return before completion = $returningEarly and a warm reopen with one HTTP GET', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      site.imagePage = (_) async {
        requests++;
        started.complete();
        await release.future;
        return page('shared');
      };
      final reader = _Reader(ex.url);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        reader.state.updateVisibleImageIndices([15]);
        reader.unmount();
        await ehRequest.removeCacheByGalleryUrlAndPage('https://e-hentai.org/g/99/$galleryToken/', 0);
        if (!returningEarly) {
          release.complete();
          await reader.executor.join(withWaiting: true);
        }
        reader.state.updateVisibleImageIndices([6]);
        reader.beginToParseImageUrl(6, false);
        if (returningEarly) {
          release.complete();
        }
        await reader.executor.join(withWaiting: true);
        expect(reader.state.images[6]?.reloadKey, 'shared');
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await reader.finish();
      }
      expect((await reopen())?.reloadKey, 'shared');
      expect(requests, 1);
      expect(site.requests, hasLength(1));
    });
  }

  for (final clear in ['address', 'all', 'close', 'newer refresh']) {
    test('a held EX response cannot populate the reader or its cache after $clear', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      site.imagePage = (request) async {
        if (++requests == 1) {
          started.complete();
          await release.future;
          request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=obsolete');
          return page('old');
        }
        return page('replacement');
      };
      final reader = _Reader(ex.url);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        reader.state.updateVisibleImageIndices([15]);
        reader.unmount();
        switch (clear) {
          case 'address':
            await ehRequest.removeCacheByUrl(ex.url);
          case 'all':
            await ehRequest.removeAllCache();
          case 'close':
            reader.closeOnlineReader();
          case 'newer refresh':
            expect((await lookup(refresh: true)).reloadKey, 'replacement');
        }
        expect((await reopen())?.reloadKey, 'replacement');
        release.complete();
        await reader.executor.join(withWaiting: true);
        expect(reader.state.images[6], isNull);
        expect(ehRequest.cookies.any((c) => c.name == 'igneous' && c.value == 'obsolete'), isFalse);
        expect((await reopen())?.reloadKey, 'replacement');
        expect(requests, 2);
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await reader.finish();
      }
    });
  }

  for (final scenario in ['ordinary', 'retry-after', 'pause while connecting', 'destination paused']) {
    test('metadata redirects respect the current permission at each hop: $scenario', () async {
      final next = imageLink(8, isEH: false);
      final limits = ehRequest.readerLimits(ex.url);
      final paused = scenario == 'destination paused';
      if (paused) {
        ehRequest.readerLimits(eh.url).observeHeaders(429, ['60']);
      }
      site.imagePage = (request) {
        if (++requests == 1) {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, paused ? eh.url : Uri.parse(next.url).path);
          if (scenario == 'retry-after') {
            request.response.headers.set(HttpHeaders.retryAfterHeader, '60');
          }
          return '';
        }
        return page('next');
      };
      site.afterSocketOpen = (uri, _) async {
        if (scenario == 'pause while connecting' && uri.toString() == next.url) {
          limits.observeHeaders(429, ['60']);
        }
      };
      final result = await reopen();
      final followed = scenario == 'ordinary';
      expect(site.requests, hasLength(followed ? 2 : 1));
      expect(result?.reloadKey, followed ? 'next' : null);
      expect(limits.until != null, !followed && !paused);
    });
  }

  for (final refusal in [false, true]) {
    test('a 403 pauses other pages only on explicit refusal: $refusal', () async {
      site.imagePage = (request) {
        if (++requests == 1) {
          request.response.statusCode = HttpStatus.forbidden;
          return refusal ? 'This IP address has been temporarily banned. Your ban expires in 60 minutes.' : 'Forbidden';
        }
        return page('second');
      };
      expect(await reopen(), isNull);
      expect((await reopen())?.reloadKey, refusal ? null : 'second');
      expect(site.requests, hasLength(refusal ? 1 : 2));
      expect(ehRequest.readerLimits(ex.url).until != null, refusal);
    });
  }

  test('an old cached warning is discarded while a quota quoted by the fresh page is harmless', () async {
    await lookup();
    final snapshot = (await rows()).single;
    await DioCacheDao.upsertCache(snapshot.copyWith(content: utf8.encode(jsonEncode('<p>You are opening pages too fast.</p>'))));
    site.imagePage = (_) => '<h1>You have exceeded your image limit</h1>' + page('valid');
    expect((await reopen())?.reloadKey, 'valid');
    expect((await reopen())?.reloadKey, 'valid');
    expect(ehRequest.readerLimits(ex.url).until, isNull);
    expect(site.requests, hasLength(2));
  });

  test('a broken offscreen document never becomes a cache hit on return', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    site.imagePage = (_) async {
      if (++requests == 1) {
        started.complete();
        await release.future;
        return '<html>Temporarily unavailable</html>';
      }
      return page('recovered');
    };
    final reader = _Reader(ex.url);
    try {
      await started.future.timeout(const Duration(seconds: 5));
      reader.state.updateVisibleImageIndices([15]);
      reader.unmount();
      release.complete();
      await reader.executor.join(withWaiting: true);
      expect(await rows(), isEmpty);
      reader.state.updateVisibleImageIndices([6]);
      reader.beginToParseImageUrl(6, false);
      await reader.executor.join(withWaiting: true);
      expect(reader.state.images[6]?.reloadKey, 'recovered');
      expect(requests, 2);
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
      await reader.finish();
    }
  });

  test('an unsupported offscreen image page cannot hide a later parsed replacement during a pause', () async {
    late final _Reader reader;
    site.imagePage = (_) {
      if (++requests == 1) {
        reader.state.updateVisibleImageIndices([15]);
        reader.unmount();
        return '<div id="pane_images"></div>';
      }
      return page('replacement');
    };
    reader = _Reader(ex.url);
    try {
      await reader.executor.join(withWaiting: true);
      expect(await rows(), isEmpty);
      expect((await lookup()).reloadKey, 'replacement');
      reader.readerLimits.observeHeaders(429, ['60']);
      reader.state.updateVisibleImageIndices([6]);
      reader.beginToParseImageUrl(6, false);
      await reader.executor.join(withWaiting: true);
      expect(reader.state.images[6]?.reloadKey, 'replacement');
      expect(requests, 2);
    } finally {
      await reader.finish();
    }
  });

  for (final clear in ['matching group', 'all', 'other gallery']) {
    test('a late thumbnail group respects a clear of $clear and the actual image site', () async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = previous);
      final allowed = clear == 'other gallery';
      late Future<void> clearing;
      site.prepareDetailResponse = (_) {
        clearing = clear == 'all'
            ? ehRequest.removeAllCache()
            : ehRequest.removeCacheByGalleryUrlAndPage('https://exhentai.org/g/${allowed ? 99 : 42}/$galleryToken/', 0);
      };
      site.detail = (gallery) => detailPageHtml(gallery, pages: 20).replaceAll('https://exhentai.org/s/', 'https://e-hentai.org/s/');
      final reader = _Reader(ex.url, discover: true);
      try {
        await reader.executor.join(withWaiting: true);
        await clearing;
        expect(reader.state.thumbnails[6]?.href, allowed ? eh.url : null);
        expect(reader.state.thumbnailGroups.loadedImages.isNotEmpty, allowed);
        expect((await appDb.select(appDb.dioCache).get()).length, allowed ? 1 : 0);
        if (allowed) {
          ehRequest.readerLimits(eh.url).observeHeaders(429, ['60']);
          reader.beginToParseImageUrl(6, false);
          await reader.executor.join(withWaiting: true);
          expect(reader.state.images[6], isNull);
          expect(reader.readerLimits.until, isNull);
        }
        expect(site.requests, hasLength(1));
      } finally {
        await reader.finish();
      }
    });
  }

  for (final status in [200, 429, 503]) {
    test('reader detects HTTP $status restrictions without replaying, caching the warning or changing non-reader GETs', () async {
      site.imagePage = (request) {
        if (++requests == 1) {
          request.response.statusCode = status;
          if (status == 503) {
            request.response.headers.set(HttpHeaders.retryAfterHeader, '45');
          }
          return status == 200 ? '<html><p>You are opening pages too fast.</p></html>' : 'Unavailable';
        }
        return page('standalone');
      };
      final reader = _Reader(ex.url);
      try {
        await reader.executor.join(withWaiting: true);
        expect(reader.readerLimits.until, isNotNull);
        expect(reader.state.parseImageUrlStates[6], LoadingState.error);
        expect(await rows(), isEmpty);
        expect(await reopen(), isNull);
        expect(site.requests, hasLength(1));
        expect((await lookup()).reloadKey, 'standalone');
        expect(requests, 2);
      } finally {
        await reader.finish();
      }
    });
  }

  test('paused EX readers can use verified detail and image page hits, and a miss or access change never opens a socket', () async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
    expect(EHCacheManager.requiresDetailSession('https://exhentai.org/g/42/$galleryToken/'), isTrue);
    site.detail = (gallery) => detailPageHtml(gallery, pages: 20);
    Future<String?> discover() async {
      final reader = _Reader(ex.url, discover: true);
      try {
        await reader.executor.join(withWaiting: true);
        return reader.state.thumbnails[6]?.href;
      } finally {
        await reader.finish();
      }
    }

    expect(await discover(), ex.url);
    expect((await reopen())?.reloadKey, 'reply-1');
    expect(site.requests, hasLength(2));
    var opened = 0;
    site.afterSocketOpen = (_, __) async {
      opened++;
    };
    ehRequest.readerLimits(ex.url).observeHeaders(429, ['60']);
    expect(await discover(), ex.url);
    expect((await reopen())?.reloadKey, 'reply-1');
    final cold = _Reader(imageLink(8, isEH: false).url);
    try {
      await cold.executor.join(withWaiting: true);
      expect(cold.state.images[6], isNull);
      expect(cold.state.parseImageUrlStates[6], LoadingState.error);
    } finally {
      await cold.finish();
    }
    await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-replacement')]);
    expect(await reopen(), isNull);
    expect(await discover(), isNull);
    expect(opened, 0);
    expect(site.requests, hasLength(2));
  });

  for (final fromEx in [true, false]) {
    test('after a cross-site 503 the retried first hop owns its 429, from EX = $fromEx', () async {
      final origin = fromEx ? ex : eh;
      final other = fromEx ? eh : ex;
      final hosts = <String>[];
      site.afterSocketOpen = (uri, _) async {
        hosts.add(uri.host);
        site.expectSignedIn = uri.host == Uri.parse(origin.url).host;
      };
      site.imagePage = (request) {
        switch (++requests) {
          case 1:
            request.response.statusCode = 302;
            request.response.headers.set(HttpHeaders.locationHeader, other.url);
          case 2:
            request.response.statusCode = 503;
          default:
            request.response.statusCode = 429;
            request.response.headers.set(HttpHeaders.retryAfterHeader, '60');
        }
        return '';
      };
      for (var attempt = 0; attempt < 2; attempt++) {
        final reader = _Reader(origin.url);
        try {
          await reader.executor.join(withWaiting: true);
          expect(reader.state.images[6], isNull);
        } finally {
          await reader.finish();
        }
      }
      expect(hosts, [origin, other, origin].map((link) => Uri.parse(link.url).host));
      expect(ehRequest.readerLimits(origin.url).until, isNotNull);
      expect(ehRequest.readerLimits(other.url).until, isNull);
    });
  }

  test('a successful redirected page with Retry-After blocks its CDN body without pausing the original site', () async {
    site.afterSocketOpen = (uri, _) async {
      site.expectSignedIn = uri.host == Uri.parse(ex.url).host;
    };
    site.imagePage = (request) {
      if (++requests == 1) {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, eh.url);
        return '';
      }
      request.response.headers.set(HttpHeaders.retryAfterHeader, '60');
      return page('redirected');
    };
    final reader = _Reader(ex.url);
    try {
      await reader.executor.join(withWaiting: true);
      final image = reader.state.images[6]!;
      final load = reader.attachOnlineBody(6, image);
      expect(load.limits, same(reader.readerLimits));
      expect(load.limits!.until, isNull);
      expect(load.redirectedSite, same(ehRequest.readerLimits(eh.url)));
      expect(reader.limitsForPage(6).until, isNotNull);
      expect(site.requests, hasLength(2));
      expect(await rows(), isEmpty);
    } finally {
      await reader.finish();
    }
  });

  test('a live refusal survives its own access rotation and extends a shorter header', () async {
    site.imagePage = (request) {
      request.response.headers
        ..add(HttpHeaders.setCookieHeader, 'igneous=synthetic-access')
        ..set(HttpHeaders.retryAfterHeader, '30');
      return 'This IP address has been temporarily banned. Your ban expires in 15 minutes.';
    };
    expect(await reopen(), isNull);
    expect(ehRequest.cookies.any((c) => c.name == 'igneous' && c.value == 'synthetic-access'), isTrue);
    expect(ehRequest.readerLimits(ex.url).until!.difference(DateTime.now()).inMinutes, greaterThanOrEqualTo(14));
    expect(await reopen(), isNull);
    expect(site.requests, hasLength(1));
    expect(await rows(), isEmpty);
  });

  test('thumbnail discovery and image lookup share one access recovery until an explicit retry', () async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
    site.prepareDetailResponse = (request) {
      if (site.details.length == 1) {
        request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=synthetic-discovery');
      }
    };
    site.detail = (gallery) => detailPageHtml(gallery, pages: 20);
    site.imagePage = (request) {
      if (++requests == 1) {
        request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=synthetic-lookup');
      }
      return page('reply-$requests');
    };
    final reader = _Reader(ex.url, discover: true);
    final state = reader.state;
    final remove = reader.addListenerId('${reader.onlineImageId}::6', () {
      if (state.thumbnails[6] == null) {
        if (state.parseImageHrefsStates[6] == LoadingState.idle) {
          reader.beginToParseImageHref(6);
        }
      } else if (state.parseImageUrlStates[6] == LoadingState.idle) {
        reader.beginToParseImageUrl(6, false);
      }
    });
    try {
      // The next stage can be queued from a listener as the previous slot finishes.
      for (var stage = 0; stage < 4 && reader.executor.scheduledCount > 0; stage++) {
        await reader.executor.join(withWaiting: true);
        await Future<void>.delayed(Duration.zero);
      }
      expect((site.details.length, requests), (2, 1));
      expect(state.images[6], isNull);
      expect(state.parseImageUrlStates[6], LoadingState.error);
      reader.setOnlineRouteCurrent(false);
      reader.setOnlineRouteCurrent(true);
      reader.beginToParseImageUrl(6, false);
      await reader.executor.join(withWaiting: true);
      expect((site.details.length, requests), (2, 1));
      expect(await rows(), isEmpty);
      reader.beginToParseImageUrl(6, true);
      await reader.executor.join(withWaiting: true);
      expect(state.images[6]?.reloadKey, 'reply-2');
      expect((site.details.length, requests), (2, 2));
    } finally {
      remove();
      await reader.finish();
    }
  });

  for (final (failure, replacement) in [
    for (final failure in ['malformed', 'wrong group', 'missing page', 'transport', 'none']) (failure, ''),
    for (final row in ['complete', 'paused', 'regrouped', 'cleared', 'expired', 'access change', 'new account', 'damaged', 'still missing', 'concurrent replacement']) ('missing page', row),
  ]) {
    test('returning to an offscreen second group resumes locally or at that group only: $failure $replacement'.trim(), () async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = previous);
      const gallery = GalleryUrl(isEH: false, gid: 42, token: galleryToken);
      final groups = GalleryThumbnailGroups(42, 40)
        ..remember(0, EHSpiderParser.detailPage2RangeAndThumbnails(Headers(), detailPageHtml(gallery, pages: 40)));
      site.expectedDetailPage = 1;
      final requested = <String>[];
      final reader = _Reader(ex.url, discover: true, groups: groups, index: 26);
      site.prepareDetailResponse = (request) {
        requested.add(request.uri.queryParameters['p']!);
        if (requested.length == 1) {
          if (failure == 'transport') {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          }
          reader.state.updateVisibleImageIndices([5]);
          reader.unmount();
        }
      };
      site.detail = (gallery) {
        if (requested.length == 1) {
          switch (failure) {
            case 'malformed':
              return '<p>Temporary error</p>';
            case 'wrong group':
              return detailPageHtml(gallery, pages: 40);
            case 'missing page':
              return detailPageHtml(gallery, pages: 40, group: 1, visiblePages: {21, 22});
          }
        }
        if (requested.length == 2 && (replacement == 'still missing' || replacement == 'concurrent replacement')) {
          return detailPageHtml(gallery, pages: 40, group: 1, visiblePages: {21, 22, 26});
        }
        return detailPageHtml(gallery, pages: 40, group: 1, groupEnds: replacement == 'regrouped' ? [20, 30, 40] : null);
      };
      try {
        await reader.executor.join(withWaiting: true);
        expect((await appDb.select(appDb.dioCache).get()).length, failure == 'none' ? 1 : 0);
        if (failure == 'transport' || replacement.isNotEmpty) {
          // Another consumer fills the gap before the reader returns.
          await ehRequest.requestDetailPage(
            galleryUrl: gallery.url,
            thumbnailsPageIndex: 1,
            parser: EHSpiderParser.detailPage2RangeAndThumbnails,
          );
        }
        if (replacement == 'cleared') {
          await ehRequest.removeCacheByGalleryUrlAndPage(gallery.url, 1);
        } else if (replacement == 'access change') {
          await ehRequest.storeEHCookies([Cookie('igneous', 'synthetic-new')]);
        } else if (replacement == 'new account') {
          site.expectedMember = 992;
          await ehRequest.storeEHCookies([Cookie('ipb_member_id', '992')]);
          userSetting.ipbMemberId.value = 992;
        } else if (replacement == 'expired' || replacement == 'damaged') {
          final row = (await appDb.select(appDb.dioCache).get()).single;
          await DioCacheDao.upsertCache(replacement == 'expired'
              ? row.copyWith(expireDate: DateTime.now().subtract(const Duration(minutes: 1)))
              : row.copyWith(content: utf8.encode(jsonEncode('<div class="gtb"><div class="gpc">Showing 21 - 40 of 40 images</div></div>'))));
        }
        if (replacement == 'concurrent replacement') {
          final original = isolateService;
          isolateService = _AfterParse(() async {
            isolateService = original;
            await ehRequest.requestDetailPage(
              galleryUrl: gallery.url,
              thumbnailsPageIndex: 1,
              useCacheIfAvailable: false,
              parser: EHSpiderParser.detailPage2RangeAndThumbnails,
            );
            reader.readerLimits.observeHeaders(429, ['60']);
          });
        }
        final unavailable = const ['cleared', 'expired', 'access change', 'new account'].contains(replacement);
        if (unavailable || replacement == 'paused') {
          reader.readerLimits.observeHeaders(429, ['60']);
        }
        reader.state.updateVisibleImageIndices([26]);
        if (reader.state.thumbnails[26] == null) {
          reader.beginToParseImageHref(26);
        }
        await reader.executor.join(withWaiting: true);
        if (unavailable) {
          expect(reader.state.thumbnails[26], isNull);
          expect(reader.state.parseImageHrefsStates[26], LoadingState.error);
        } else {
          expect(reader.state.thumbnails[26]?.href, imageLink(27, isEH: false).url);
        }
        if (replacement == 'regrouped') {
          expect(groups[1]?.range, (first: 20, last: 29));
          expect(groups.layoutRevision, 1);
        }
        if (replacement == 'concurrent replacement') {
          expect(reader.readerLimits.until, isNotNull);
        }
        final thirdRequest = replacement == 'damaged' || replacement == 'still missing' || replacement == 'concurrent replacement';
        expect(requested, failure == 'none' ? ['1'] : ['1', '1', if (thirdRequest) '1']);
      } finally {
        await reader.finish();
      }
    });
  }

  for (final recovery in ['preview', 'page turn', 'manual reload']) {
    test('a gap in the opening group can recover through $recovery', () async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = previous);
      const gallery = GalleryUrl(isEH: false, gid: 42, token: galleryToken);
      final groups = GalleryThumbnailGroups(42, 20)
        ..remember(0, EHSpiderParser.detailPage2RangeAndThumbnails(Headers(), detailPageHtml(gallery, pages: 20, visiblePages: {1, 2})));
      site.detail = (g) => detailPageHtml(g, pages: 20, replacedPage: site.details.length == 2 ? 7 : null);
      final reader = _Reader(ex.url, discover: true, groups: groups);
      final state = reader.state;
      try {
        await reader.executor.join(withWaiting: true);
        expect(state.parseImageHrefsStates[6], LoadingState.error);
        expect(site.requests, isEmpty);
        await ehRequest.requestDetailPage(galleryUrl: gallery.url, parser: EHSpiderParser.detailPage2RangeAndThumbnails);
        final manual = recovery == 'manual reload';
        var updates = 0;
        reader.addListenerId('${reader.onlineImageId}::6', () => updates++);
        if (manual) {
          reader.reloadImage(6);
        } else {
          reader.readerLimits.observeHeaders(429, ['60']);
          if (recovery == 'preview') {
            state.isMenuOpen = true;
            reader.addListenerId('${reader.onlineImageId}::7', () {});
            reader.beginToParseImageHref(7);
          } else {
            state.updateVisibleImageIndices([1]);
            state.updateVisibleImageIndices([6]);
            expect(state.parseImageHrefsStates[6], LoadingState.idle);
            reader.beginToParseImageHref(6);
          }
        }
        await reader.executor.join(withWaiting: true);
        expect(updates, greaterThan(0));
        expect(state.parseImageHrefsStates[6], LoadingState.idle);
        expect(state.thumbnails[6]?.href, manual ? ex.url.replaceFirst(imageKey(7), imageKey(8)) : ex.url);
        expect(site.requests, hasLength(manual ? 2 : 1));
      } finally {
        await reader.finish();
      }
    });
  }

  test('a pause while opening an EX socket stops the already admitted GET before it reaches the server', () async {
    site.afterSocketOpen = (_, __) async {
      site.afterSocketOpen = null;
      ehRequest.readerLimits(ex.url).observeHeaders(429, ['12']);
    };
    expect(await reopen(), isNull);
    expect(site.requests, isEmpty);
    expect(await rows(), isEmpty);
  });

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

class _AfterParse extends IsolateService {
  _AfterParse(this.after);
  final Future<void> Function() after;

  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async {
    final result = await callback(message);
    await after();
    return result;
  }
}

class _Reader extends ReadPageLogic {
  _Reader(String href, {bool discover = false, GalleryThumbnailGroups? groups, int index = 6})
      : super(
          readPageInfo: ReadPageInfo(
            mode: ReadMode.online,
            gid: 42,
            token: galleryToken,
            galleryTitle: 'Synthetic',
            initialIndex: index,
            thumbnailGroups: groups,
            pageCount: groups?.imageCount ?? 20,
            galleryUrl: 'https://exhentai.org/g/42/$galleryToken/',
            readProgressRecordStorageKey: 'image-page-scope',
            useSuperResolution: false,
          ),
        ) {
    if (!discover) {
      state.thumbnails[index] = GalleryThumbnail(href: href, thumbUrl: '', isLarge: true);
    }
    onInit();
    state.updateVisibleImageIndices([index]);
    final removePage = addListenerId('$onlineImageId::$index', () {});
    final indicator = discover ? parseImageHrefsStateId : parseImageUrlStateId;
    final removeIndicator = addListenerId('$indicator::$index', () {});
    unmount = () {
      removeIndicator();
      removePage();
    };
    if (discover) {
      beginToParseImageHref(index);
    } else {
      beginToParseImageUrl(index, false);
    }
  }

  late final VoidCallback unmount;

  @override
  void onReady() {}

  Future<void> finish() async {
    closeOnlineReader();
    await executor.close();
    state.dispose();
  }
}
