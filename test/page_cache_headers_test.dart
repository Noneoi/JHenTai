import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_cookie_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart' show GallerySelectionFixture;
import 'fixtures/linked_gallery_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const book = GalleryUrl(isEH: true, gid: 42, token: galleryToken);
  late GallerySelectionFixture fixture;
  late FavoriteBrowseSite site;

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    site = await FavoriteBrowseSite.start();
    addTearDown(site.close);
  });

  Future<DioCacheData> page() async => (await appDb.select(appDb.dioCache).get()).single;
  Future<LocalConfigSnapshot?> savedCookies() => localConfigService.readSnapshot(configKey: ConfigEnum.ehCookie);

  test('neither EH detail lookup exposes old credentials or replaces the signed-in cookie jar', () async {
    await fixture.cacheDetail(book, detailPageHtml(book));
    final row = await page();
    final headers = {
      ' SeT-CoOkIe\t': ['ipb_member_id=998', 'igneous=fixture-old'],
      'SET-COOKIE2': ['private'],
      ' Cookie ': ['private'],
      'Cookie2': ['private'],
      ' AUTHORIZATION ': ['private'],
      'Proxy-Authorization': ['private'],
      'WWW-Authenticate': ['private'],
      'Proxy-Authenticate': ['private'],
      ' Authentication-Info': ['private'],
      'Proxy-Authentication-Info ': ['private'],
      'x-source': ['detail'],
      'retry-after': ['7'],
    };
    await DioCacheDao.upsertCache(row.copyWith(headers: utf8.encode(jsonEncode(headers))));
    final original = await page();
    final saved = await savedCookies();
    final session = ehRequest.imagePageSession;
    String parse(Headers headers, dynamic body) {
      expect(headers.map.keys, unorderedEquals(['x-source', 'retry-after']));
      expect(headers.value('retry-after'), '7');
      return EHSpiderParser.detailPage2GalleryAndDetailAndApikey(headers, body).galleryDetails.rawTitle;
    }

    expect(await ehRequest.readCachedDetailPage(galleryUrl: book.url, parser: parse), 'Study 42');
    expect(await ehRequest.requestDetailPage(galleryUrl: book.url, parser: parse), 'Study 42');
    expect(site.requests, isEmpty);
    expect(ehRequest.matchesCurrentAccount, isTrue);
    expect(ehRequest.imagePageSession == session, isTrue);
    expect(await savedCookies() == saved, isTrue);
    final renewed = await page();
    expect(renewed.expireDate.isAfter(original.expireDate), isTrue);
    expect(renewed.copyWith(expireDate: original.expireDate) == original, isTrue);
  });

  test('live and forced details deliver fresh cookies once and cache only reusable headers', () async {
    int replies = 0;
    site.prepareDetailResponse = (request) {
      replies++;
      request.response.headers
        ..add('set-cookie', 'fixture=private-thing-$replies')
        ..add('authorization', 'private-thing')
        ..add('authentication-info', 'private-thing')
        ..add('x-source', 'detail');
    };
    Future<bool> open({bool refresh = false}) => ehRequest.requestDetailPage(
          galleryUrl: book.url,
          useCacheIfAvailable: !refresh,
          parser: (headers, data) {
            expect(headers.value('x-source'), 'detail');
            return headers['set-cookie'] != null;
          },
        );

    for (final refresh in [false, true]) {
      expect(await open(refresh: refresh), isTrue);
      expect(replies, refresh ? 2 : 1);
      final saved = await savedCookies();
      expect(saved!.value.contains('fixture=private-thing-$replies'), isTrue);
      expect(utf8.decode((await page()).headers).contains('private-thing'), isFalse);
      expect(await open(), isFalse);
      expect(await savedCookies() == saved, isTrue);
    }
    expect(site.requests, hasLength(2));
  });

  test('a cache marker suppresses cookie writes while an accepted live 304 can set cookies', () async {
    final manager = EHCookieManager(localConfigService, onAccountChanged: () {}, onFavoriteSessionChanged: (_) {});
    await manager.initCookies();
    final client = Dio();
    addTearDown(() => client.close(force: true));
    bool cached = true;
    // Model a header added to a hit after cache decoding.
    client.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      handler.resolve(
        Response(
          requestOptions: options,
          statusCode: cached ? 200 : 304,
          extra: {if (cached) CacheResponse.extraKey: 'saved'},
          headers: Headers.fromMap({
            'set-cookie': ['fixture=private-thing'],
          }),
        ),
        true,
      );
    }));
    client.interceptors.add(manager);
    final saved = await savedCookies();
    await client.get(book.url);
    expect(await savedCookies() == saved, isTrue);
    cached = false;
    await client.get(book.url);
    expect((await savedCookies())!.value.contains('fixture=private-thing'), isTrue);
    expect(site.requests, isEmpty);
  });

  test('an already replaced client cannot start a cached or forced image lookup', () async {
    final link = imageLink(7);
    site.imagePage = (_) => imagePageHtml(link);
    final retired = ehRequest;
    Future<String> load(EHRequest client, {bool refresh = false}) =>
        client.requestImagePage(link.url, useCacheIfAvailable: !refresh, parser: simpleParser);
    await load(retired);
    final loopback = HttpOverrides.current!;
    ehRequest = EHRequest();
    try {
      await HttpOverrides.runWithHttpOverrides(ehRequest.doInitBean, loopback);
    } finally {
      HttpOverrides.global = loopback;
    }
    await ehRequest.storeEHCookies([Cookie('igneous', 'fixture-current')]);
    final saved = await savedCookies();
    for (final refresh in [false, true]) {
      await expectLater(load(retired, refresh: refresh), throwsA(isA<EHSiteException>().having((e) => e.shouldPauseAllDownloadTasks, 'pause all', false)));
    }
    expect(site.requests, hasLength(1));
    expect(await savedCookies() == saved, isTrue);
    await load(ehRequest);
    expect(site.requests, hasLength(2));
  });
}
