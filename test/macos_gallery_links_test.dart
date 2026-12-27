import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_cache_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/mac_gallery_links.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/mac_gallery_links.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only one fully encoded, complete HTTPS gallery address is accepted', () async {
    await installGalleryLinks();
    const address = 'https://e-hentai.org/g/1234567/abcdef1234/';
    const example = 'jhentai://open?url=https%3A%2F%2Fe-hentai.org%2Fg%2F1234567%2Fabcdef1234%2F';
    String wrap(String url) => 'jhentai://open?url=${Uri.encodeComponent(url)}';
    expect(MacGalleryLinks.parseLink(example)?.url, address);
    expect(MacGalleryLinks.parseLink(wrap('$address?p=2&hc=1#comments'))?.url, address);
    expect(MacGalleryLinks.parseLink(systemGalleryLink(2, ex: true))?.isEH, isFalse);
    for (final invalid in [
      null,
      42,
      address,
      'jhentai://open?url=$address',
      '$example&url=$example',
      '$example#x',
      'jhentai://open?url=%ff',
      'jhentai://open?url=%',
      'jhentai://open?url=${'a' * 4096}',
      example.replaceFirst('open', 'other'),
      example.replaceFirst('open', 'user@open'),
      example.replaceFirst('open', 'open:42'),
      example.replaceFirst('open', 'open/'),
      example.replaceFirst('jhentai', 'https'),
      example.replaceFirst('url', 'x'),
      for (final bad in [
        'http://e-hentai.org/g/1234567/abcdef1234/',
        'https://exhentai.org/s/abcdef1234/42-1',
        'prefix $address',
        'https://example.invalid/?url=$address',
        '${address}extra',
        '$address\n',
        '$address?x=\x00',
        '$address../abcdef1234/',
        'https://e-hentai.org/g/0/abcdef1234/',
        'https://e-hentai.org/g/9999999999999999999999/abcdef1234/',
        'https://e-hentai.org/g/42/abcdef12345/',
        'https://e-hentai.org/g/42/abc/',
        'https://%65-hentai.org/g/42/abcdef1234/',
        'https://e-hentai.org/g/42/abcdef123%34/',
        'https://e-hentai.org:443/g/42/abcdef1234/',
        'https://e-hentai.org@evil.invalid/g/42/abcdef1234/',
        'https://@exhentai.org/g/42/abcdef1234/',
        'https://exhentai.org.evil.invalid/g/42/abcdef1234/',
        'https://e-hentai.org/g/42/abcdef1234\\',
        Uri.encodeComponent(address),
      ])
        wrap(bad),
    ]) {
      expect(await sendGalleryLinks([invalid]), isFalse, reason: '$invalid');
    }
    expect(await sendGalleryLinks(example), isFalse);
    expect(macGalleryLinks.hasPending, isFalse);
    expect(await sendGalleryLinks([example, systemGalleryLink(1), wrap('$address?p=3')]), isTrue);
    final opened = <int>[];
    macGalleryLinks.deliver(
        open: (request) {
          opened.add(request.gallery.gid);
          return true;
        },
        loginRequired: () => fail('EH does not require login'));
    expect(opened, [1, 1234567]);
    expect(macGalleryLinks.hasPending, isFalse);
  });

  test('an older external result cannot replace a newer observation or cross a cookie change', () async {
    final fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    const book = GalleryUrl(isEH: false, gid: 81, token: 'fixture081');
    final incoming = MacGalleryRequest(book);
    expect(incoming.allowed, isTrue);
    final totals = ehRequest.favoriteTotals;
    var count = 8;
    site.detail = (url) => '${detailPageHtml(url)}<div id="favcount">$count times</div>';
    final old = await ehRequest.requestExternalDetailPage(gallery: book, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey);
    expect(totals.lookup(book.url), isNull);
    count = 13;
    final newer = await ehRequest.requestExternalDetailPage(gallery: book, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey);
    totals.opened(newer.galleryDetails);
    totals.opened(old.galleryDetails);
    expect(totals.lookup(book.url)?.count, 13);
    expect(totals.lookup(book.copyWith(isEH: true).url), isNull);
    await ehRequest.storeEHCookies([Cookie('ipb_pass_hash', 'other-synthetic-hash')]);
    expect(incoming.allowed, isFalse);
    expect(MacGalleryRequest(book).allowed, isFalse);
    await expectLater(
      ehRequest.requestExternalDetailPage(gallery: book, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
      throwsA(isA<EHSiteException>()),
    );
    await ehRequest.storeEHCookies([Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
    expect(incoming.allowed, isFalse);
    expect(MacGalleryRequest(book).allowed, isTrue);
    expect(site.details, hasLength(2));
  });

  test('Mac ordinary EX detail cache respects the login across both lookup paths and never supplies external GETs', () async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = oldPlatform);
    final fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    const book = GalleryUrl(isEH: false, gid: 82, token: 'fixture082');
    final public = book.copyWith(isEH: true);
    String title(Headers headers, dynamic data) => EHSpiderParser.detailPage2GalleryAndDetailAndApikey(headers, data).galleryDetails.rawTitle;
    Future<String> open() => ehRequest.requestDetailPage(galleryUrl: book.url, parser: title);
    Future<String?> cached(GalleryUrl url) => ehRequest.readCachedDetailPage(galleryUrl: url.url, parser: title);

    await fixture.cacheDetail(book, detailPageHtml(book));
    await fixture.cacheDetail(public, detailPageHtml(public));
    expect(await cached(book), isNull);
    expect(await cached(public), 'Study 82');
    String label = 'First session';
    site.detail = (url) => detailPageHtml(url).replaceFirst('Study 82', label);
    expect(await open(), label);
    label = 'Outside link';
    expect(await open(), 'First session');
    expect(await cached(book), 'First session');
    expect(site.details, hasLength(1));
    expect(await ehRequest.requestExternalDetailPage(gallery: book, parser: title), label);
    expect(await cached(book), 'First session');
    expect(site.details, hasLength(2));

    await ehRequest.removeAllCookies();
    expect(await cached(book), isNull);
    await expectLater(open(), throwsA(isA<EHSiteException>()));
    userSetting.ipbMemberId.value = site.expectedMember = 992;
    await ehRequest.storeEHCookies([Cookie('ipb_member_id', '992'), Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
    label = 'Second session';
    expect(await cached(book), isNull);
    expect(await open(), label);
    expect(await cached(book), label);
    expect(await open(), label);
    expect(site.details, hasLength(3));
    expect(await cached(public), 'Study 82');
  }, skip: !Platform.isMacOS);

  test('external detail GET uses the exact site without creating a persisted page cache', () async {
    final fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final site = await FavoriteBrowseSite.start(allowEx: true);
    addTearDown(site.close);
    const book = GalleryUrl(isEH: false, gid: 80, token: 'fixture080');
    site.prepareDetailResponse = (request) => request.response.cookies.add(Cookie('ipb_member_id', '454'));
    final info = await ehRequest.requestExternalDetailPage(gallery: book, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey);
    expect(ehRequest.matchesCurrentAccount, isTrue);
    expect(info.galleryDetails.galleryUrl.url, book.url);
    expect(site.requests, [('GET', '/g/80/fixture080/')]);
    expect(await EHCacheManager.readCachedGet(book.url, {'p': 0, 'hc': 0}), isNull);
    site.prepareDetailResponse = (request) {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(HttpHeaders.locationHeader, '/g/81/fixture081/');
    };
    await expectLater(
      ehRequest.requestExternalDetailPage(gallery: book, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
      throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', HttpStatus.found)),
    );
    expect(site.requests, [('GET', '/g/80/fixture080/'), ('GET', '/g/80/fixture080/')]);
  });
}
