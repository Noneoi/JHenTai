import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken, DioException;
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integral_isolates/integral_isolates.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/database/dao/image_page_scope.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/online_reader_limits.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/linked_gallery_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    return;
  }

  final link = imageLink(7);
  final html = imagePageHtml(link);
  late FavoriteBrowseSite site;
  late AppDb peer;
  final gate = _Gate();
  final original = (appDb, log, isolateService, driftRuntimeOptions.dontWarnAboutMultipleDatabases);

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('page-continuity-');
    final file = File('${root.path}/fixture.sqlite');
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = _Quiet();
    isolateService = _Inline();
    appDb = AppDb.forTesting(NativeDatabase(file).interceptWith(gate));
    peer = AppDb.forTesting(NativeDatabase(file));
    addTearDown(() async {
      await peer.close();
      await appDb.close();
      appDb = original.$1;
      log = original.$2;
      isolateService = original.$3;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = original.$4;
      await root.delete(recursive: true);
    });
    site = await FavoriteBrowseSite.startApplicationClient();
    addTearDown(site.close);
  });

  Future<void> login() async {
    await ehRequest.removeAllCookies();
    await ehRequest.storeEHCookies([Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
    await userSetting.saveUserInfo(userName: 'Fixture', ipbMemberId: 991, ipbPassHash: 'synthetic-fixture-hash');
  }

  setUp(() async {
    await login();
    await ehSetting.clearBeanConfig();
    await DioCacheDao.deleteAllCache();
    site.requests.clear();
    site.imagePage = (_) => html;
  });

  Future<GalleryImage> read({bool refresh = false, CancelToken? token, String? reload}) => ehRequest.requestImagePage(
        link.url,
        parser: EHSpiderParser.imagePage2GalleryImage,
        reloadKey: reload,
        cancelToken: token,
        useCacheIfAvailable: !refresh,
      );

  Future<List<DioCacheData>> rows() => (appDb.select(appDb.dioCache)..where((row) => row.url.equals(link.url))).get();

  Future<ImagePageLease> takeOver() async {
    final start = await ImagePageScope.observe(peer, onCookies: (_) {});
    final next = await start!.claim((cookies, account, site) => cookies != null && account != null && site == null);
    return next!;
  }

  test('concurrent first readers share one claim even when one is cancelled', () async {
    final token = CancelToken();
    final first = expectLater(read(token: token), throwsA(isA<DioException>().having(CancelToken.isCancel, 'cancelled', isTrue)));
    final second = read();
    token.cancel();
    await first;
    expect((await second).reloadKey, 'sample');
    final entry = (await rows()).single;
    expect(entry.cacheKey.startsWith('ehp1.'), isTrue);
    expect((await read()).reloadKey, 'sample');
    expect(site.requests, hasLength(1));
  });

  test('a paused reader reuses an owned EH page without sending on expiry or a cache miss', () async {
    expect((await read()).reloadKey, 'sample');
    final row = (await rows()).single;
    expect(row.cacheKey.startsWith('ehp1.'), isTrue);
    var now = DateTime.utc(2026);
    final limits = OnlineReaderLimits(now: () => now)..observeHeaders(429, ['30']);
    Future<GalleryImage> pausedRead() async {
      final token = OnlineReaderToken(limits, ehRequest.captureSession(), () => true, address: link.url);
      try {
        return await token.run(() => read(token: token), allowCache: ehRequest.supportsReaderCacheOnly());
      } finally {
        token.finishRead();
      }
    }

    expect((await pausedRead()).reloadKey, 'sample');
    await ehRequest.removeCacheByUrl(link.url);
    final miss = pausedRead();
    now = now.add(const Duration(minutes: 1));
    await expectLater(miss, throwsA(isA<DioException>().having(CancelToken.isCancel, 'cancelled', isTrue)));
    expect(site.requests, hasLength(1));
    expect(await rows(), isEmpty);
  });

  for (final display in [true, false]) {
    test('an edit behind the first claim keeps the page shareable, site display=$display', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      gate.beforeIdentityRead = () async {
        entered.complete();
        await release.future;
      };
      final first = read();
      await entered.future.timeout(const Duration(seconds: 5));
      final previous = localConfigService.pendingCookieEdits;
      final second = read();
      final edit = display
          ? ehRequest.saveSiteSettings('{"thumbnailRows":6}', () => true)
          : ehRequest.saveRefreshedAccess([Cookie('sk', 'updated')], () => true, () {}).then((_) => true);
      final queued = localConfigService.pendingCookieEdits;
      release.complete();
      expect(queued != null && !identical(queued, previous), isTrue);
      expect((await first).reloadKey, 'sample');
      expect((await second).reloadKey, 'sample');
      expect(await edit, isTrue);
      final requests = site.requests.length;
      expect((await read()).reloadKey, 'sample');
      expect(site.requests.length, requests);
      expect((await rows()).single.cacheKey.startsWith('ehp1.'), isTrue);
      expect(await (await takeOver()).isCurrent(), isTrue);
    });
  }

  test('a delayed settings response cannot undo a committed local profile choice', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    await ehRequest.storeEHCookies([Cookie('sp', '3')]);
    site.settingsPage = (request) async {
      entered.complete();
      await release.future;
      request.response.headers.add('set-cookie', 'sp=3');
      return '<html>old</html>';
    };
    addTearDown(() => site.settingsPage = null);
    final result = expectLater(ehRequest.requestSettingPage((_, body) => body as String), throwsA(isA<EHSiteException>()));
    await entered.future.timeout(const Duration(seconds: 5));
    try {
      await ehRequest.storeEHCookies([Cookie('sp', '4')]);
    } finally {
      release.complete();
    }
    await result;
    expect(ehRequest.cookies.singleWhere((c) => c.name == 'sp').value, '4');
    final stored = jsonDecode((await LocalConfigService(peer).read(configKey: ConfigEnum.ehCookie))!) as List;
    final profiles = stored.cast<String>().map(Cookie.fromSetCookieValue).where((c) => c.name == 'sp');
    expect(profiles.single.value, '4');
    expect(site.requests, hasLength(1));
  });

  final barrier = _ParsedPage();
  for (final action in ['guest', 'guest clear neighbor', 'guest clear detail', 'member', 'takeover', 'reload', 'clear neighbor']) {
    test('a paused cached parse respects the current page and account after $action', () async {
      final guest = action.startsWith('guest');
      if (guest) {
        await ehRequest.removeAllCookies();
        await userSetting.clearBeanConfig();
        await ehSetting.clearBeanConfig();
        site.expectSignedIn = false;
      }
      final previous = isolateService;
      await barrier.start();
      addTearDown(() {
        site.expectSignedIn = true;
        isolateService = previous;
        if (!barrier.release.isCompleted) {
          barrier.release.complete();
        }
      });
      final next = imageLink(8);
      var requests = 0;
      site.imagePage = (request) {
        if (request.uri.path == imagePagePath(7)) {
          return ++requests == 1 ? html : html.replaceFirst("nl('sample')", "nl('fresh')");
        }
        request.response.headers.add('set-cookie', 'sk=updated');
        if (action == 'member') {
          request.response.headers.add('set-cookie', 'ipb_member_id=991');
        }
        return imagePageHtml(next);
      };
      expect((await read()).reloadKey, 'sample');
      isolateService = barrier;
      final held = read();
      await barrier.parsed.future.timeout(const Duration(seconds: 5));
      switch (action) {
        case 'guest':
        case 'guest clear neighbor':
        case 'guest clear detail':
        case 'member':
          await ehRequest.requestImagePage(next.url, parser: EHSpiderParser.imagePage2GalleryImage);
          if (action == 'guest clear neighbor') {
            await ehRequest.removeCacheByUrl(next.url);
          } else if (action == 'guest clear detail') {
            await ehRequest.removeCacheByUrl('https://e-hentai.org/g/42/abcdef0123/');
          }
        case 'takeover':
          await takeOver();
        case 'reload':
          expect((await read(refresh: true)).reloadKey, 'fresh');
        case 'clear neighbor':
          await ehRequest.removeCacheByUrl(next.url);
      }
      barrier.release.complete();
      if (action == 'takeover' || action == 'reload') {
        await expectLater(held, throwsA(isA<EHSiteException>()));
      } else {
        expect((await held).reloadKey, guest ? 'fresh' : 'sample');
      }
      expect(requests, guest || action == 'reload' ? 2 : 1);
    });
  }

  for (final samePage in [false, true]) {
    test('an exact clear during the first claim supersedes only its target, same page=$samePage', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      gate.beforeIdentityRead = () async {
        entered.complete();
        await release.future;
      };
      final pending = read();
      await entered.future.timeout(const Duration(seconds: 5));
      // Queue the clear without waiting for the claim's transaction.
      final target = samePage ? link : imageLink(8);
      final clearing = ehRequest.removeCacheByUrl('${target.url}?nl=manual');
      release.complete();
      await clearing;
      expect((await pending).reloadKey, 'sample');
      expect(await rows(), hasLength(samePage ? 0 : 1));
      expect((await read()).reloadKey, 'sample');
      expect(site.requests, hasLength(samePage ? 2 : 1));
    });
  }

  test('a cleared temporary page cannot replace a new response after another client takes ownership', () async {
    await read();
    await takeOver();
    await expectLater(read(), throwsA(isA<EHSiteException>()));
    await ehRequest.removeCacheByUrl(link.url);
    final started = Completer<void>();
    final release = Completer<void>();
    site.imagePage = (_) async {
      if (!started.isCompleted) {
        started.complete();
        await release.future;
        return html;
      }
      return html.replaceFirst("nl('sample')", "nl('fresh')");
    };
    final pending = read();
    await started.future.timeout(const Duration(seconds: 5));
    try {
      await ehRequest.removeCacheByUrl(link.url);
      expect((await read()).reloadKey, 'fresh');
    } finally {
      release.complete();
    }
    expect((await pending).reloadKey, 'sample');
    expect((await read()).reloadKey, 'fresh');
    expect(site.requests, hasLength(3));
    expect((await rows()).single.cacheKey.startsWith('ehp1.'), isFalse);
  });

  test('a new reload supersedes an older reply, and an explicit clear supersedes both', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    site.imagePage = (request) async {
      if (!started.isCompleted) {
        started.complete();
        await finish.future;
        return html;
      }
      return html.replaceFirst("nl('sample')", "nl('fresh')");
    };
    final old = read();
    await started.future.timeout(const Duration(seconds: 5));
    try {
      expect((await read(reload: 'fresh')).reloadKey, 'fresh');
    } finally {
      finish.complete();
    }
    await old;
    expect((await read()).reloadKey, 'fresh');
    expect(site.requests, hasLength(2));
    await ehRequest.removeCacheByUrl('${link.url}?nl=fresh');
    expect(await rows(), isEmpty);
  });

  for (final action in ['clear', 'new login', 'other process', 'late cookies']) {
    test('in-flight publication is conditional after $action', () async {
      await read();
      final started = Completer<void>();
      final finish = Completer<void>();
      final initial = await localConfigService.read(configKey: ConfigEnum.ehCookie);
      site.imagePage = (request) async {
        started.complete();
        await finish.future;
        if (action == 'late cookies') {
          request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=fixture-replaced');
        }
        return html.replaceFirst("nl('sample')", "nl('late')");
      };
      final pending = read(refresh: true);
      await started.future.timeout(const Duration(seconds: 5));
      ImagePageLease? other;
      try {
        if (action == 'clear') {
          await DioCacheDao.deleteAllCache();
        } else if (action == 'new login') {
          await login();
        } else {
          other = await takeOver();
        }
      } finally {
        finish.complete();
      }
      if (action == 'clear') {
        await pending;
        expect(await rows(), isEmpty);
      } else {
        await expectLater(pending, throwsA(anyOf(isA<EHSiteException>(), isA<DioException>())));
        if (other != null) {
          expect(await other.isCurrent(), isTrue);
          expect(ehRequest.cookies.any((c) => c.name == 'igneous'), isFalse);
          expect((await localConfigService.read(configKey: ConfigEnum.ehCookie)) == initial, isTrue);
        }
        expect((await rows()).single.cacheKey.startsWith('ehp1.'), isTrue);
      }
    });
  }

  test('a failed parse never replaces the last good page, then a real refresh can recover', () async {
    await read();
    site.imagePage = (_) => '<div id="pane_images"></div>';
    await expectLater(read(refresh: true), throwsA(isA<EHParseException>()));
    expect((await read()).reloadKey, 'sample');
    site.imagePage = (_) => html.replaceFirst("nl('sample')", "nl('recovered')");
    expect((await read(refresh: true)).reloadKey, 'recovered');
    expect((await read()).reloadKey, 'recovered');
    expect(site.requests, hasLength(3));
  });

  test('a displaced lease cannot renew, delete, replace or even read a newer snapshot', () async {
    await read();
    final key = (await rows()).single.cacheKey;
    final old = await takeOver();
    final entry = (await DioCacheDao.readOwned(old, key))!.entry!;
    final current = await takeOver();
    expect(await DioCacheDao.readOwned(old, key), isNull);
    expect(await DioCacheDao.renew(entry, DateTime.now().add(const Duration(days: 1)), lease: old), 0);
    expect(await DioCacheDao.saveOwned(old, entry.data), isFalse);
    expect(await DioCacheDao.deleteOwned(old, entry), 0);
    expect((await DioCacheDao.readOwned(current, key))!.entry!.rowId, entry.rowId);
  });

  test('ordinary preferences keep the page but an explicit same-value login revokes it', () async {
    await read();
    await userSetting.saveDefaultTagSetNo(3);
    await userSetting.saveDefaultFavoriteIndex(2);
    await userSetting.saveUserNameAndAvatarAndNickName(userName: 'Fixture', nickName: 'Example');
    await ehSetting.saveRedirect2Eh(false);
    expect((await read()).reloadKey, 'sample');
    expect(site.requests, hasLength(1));
    await userSetting.saveUserInfo(userName: 'Fixture', ipbMemberId: 991, ipbPassHash: 'synthetic-fixture-hash');
    await read();
    expect(site.requests, hasLength(2));
    expect(await rows(), hasLength(2));
  });

  test('a live permission change is saved but the previous reply is never published', () async {
    site.imagePage = (request) {
      request.response.headers.add(HttpHeaders.setCookieHeader, 'igneous=fixture-replaced');
      return html;
    };
    await expectLater(read(), throwsA(isA<EHSiteException>()));
    expect(await rows(), isEmpty);
    expect(ehRequest.cookies.any((c) => c.name == 'igneous'), isTrue);
    expect((await localConfigService.read(configKey: ConfigEnum.ehCookie))!.contains('igneous'), isTrue);
    // A duplicate live response is a no-op.
    await read();
    await read();
    expect(site.requests, hasLength(2));
    expect((await rows()).single.cacheKey.startsWith('ehp1.'), isTrue);
  });

  test('a displaced client never sends its credentials after the account changes', () async {
    await read();
    await LocalConfigService(peer).delete(configKey: ConfigEnum.userSetting);
    for (final refresh in [true, false]) {
      await expectLater(read(refresh: refresh), throwsA(isA<EHSiteException>()));
    }
    expect(site.requests, hasLength(1));
  });

  test('a failed cache insert does not prevent delivery or the next retry', () async {
    await appDb.customStatement("CREATE TRIGGER reject_page BEFORE INSERT ON dio_cache BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    try {
      expect((await read()).reloadKey, 'sample');
      expect(await rows(), isEmpty);
    } finally {
      await appDb.customStatement('DROP TRIGGER reject_page');
    }
    await read();
    await read();
    expect(site.requests, hasLength(2));
  });

  test('cancelling during the final conditional insert rolls back only that page', () async {
    final token = CancelToken();
    gate.afterPageInsert = token.cancel;
    await expectLater(read(token: token), throwsA(isA<DioException>().having(CancelToken.isCancel, 'cancelled', isTrue)));
    expect(await rows(), isEmpty);
    expect((await read()).reloadKey, 'sample');
    expect(site.requests, hasLength(2));
  });

  test('a failed identity write cannot promote its response to a persistent partition', () async {
    await read();
    await appDb.customStatement("CREATE TRIGGER reject_login BEFORE INSERT ON local_config WHEN NEW.config_key='userSetting' "
        "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    try {
      await expectLater(userSetting.saveUserInfo(userName: 'Changed', ipbMemberId: 991, ipbPassHash: 'synthetic-fixture-hash'), throwsA(anything));
    } finally {
      await appDb.customStatement('DROP TRIGGER reject_login');
    }
    await read();
    expect(site.requests, hasLength(2));
    expect((await rows()).where((row) => row.cacheKey.startsWith('ehp1.')), hasLength(1));
    await login();
    await read();
    expect((await rows()).where((row) => row.cacheKey.startsWith('ehp1.')), hasLength(2));
  });

  const userKey = ConfigEnum.userSetting;
  Future<Map<String, dynamic>> profile() async =>
      jsonDecode((await LocalConfigService(peer).read(configKey: userKey))!) as Map<String, dynamic>;

  for (final lock in ['IMMEDIATE', 'EXCLUSIVE']) {
    test('a $lock lock reports a failed preference and permits a later retry', () async {
      await read();
      final previous = userSetting.defaultTagSetNo.value;
      final next = previous == 4 ? 6 : 4;
      await peer.customStatement('BEGIN $lock');
      try {
        await expectLater(userSetting.saveDefaultTagSetNo(next), throwsA(PreferenceSaveFailure.storage));
        expect(userSetting.defaultTagSetNo.value, previous);
      } finally {
        await peer.customStatement('ROLLBACK');
      }
      expect((await profile())['defaultTagSetNo'], previous);
      await userSetting.saveDefaultTagSetNo(next);
      expect((await profile())['defaultTagSetNo'], next);
      await read();
      expect(site.requests, hasLength(1));
    });
  }

  test('an error after writing a preference rolls back both the setting and the lease', () async {
    await read();
    final original = await profile();
    gate.afterPreference = () async => throw StateError('fixture');
    await expectLater(userSetting.saveDefaultFavoriteIndex(5), throwsA(PreferenceSaveFailure.storage));
    expect((await profile())['defaultFavoriteIndex'], original['defaultFavoriteIndex']);
    expect(userSetting.defaultFavoriteIndex.value, original['defaultFavoriteIndex']);
    await read();
    expect(site.requests, hasLength(1));
  });

  test('a new holder is not displaced by edits sent through the old client', () async {
    await read();
    final next = await takeOver();
    final before = await profile();
    await expectLater(userSetting.saveDefaultTagSetNo(5), throwsA(PreferenceSaveFailure.sessionChanged));
    expect((await profile())['defaultTagSetNo'], before['defaultTagSetNo']);
    expect(await next.isCurrent(), isTrue);
  });

  test('without a ticket, merge an unrelated field but reject a newer edit to the same field', () async {
    final latest = await profile();
    final index = userSetting.defaultFavoriteIndex.value == 4 ? 1 : 4;
    latest['defaultFavoriteIndex'] = index;
    await LocalConfigService(peer).write(configKey: userKey, value: jsonEncode(latest));
    await userSetting.saveDefaultTagSetNo(6);
    expect((await profile())['defaultFavoriteIndex'], index);
    expect((await profile())['defaultTagSetNo'], 6);
    await expectLater(userSetting.saveDefaultFavoriteIndex(3), throwsA(PreferenceSaveFailure.sessionChanged));
    expect((await profile())['defaultFavoriteIndex'], index);
  });

  test('local preference writes keep their order even across different fields', () async {
    final loading = read();
    await Future.wait([
      userSetting.saveDefaultFavoriteIndex(1),
      userSetting.saveUserNameAndAvatarAndNickName(userName: 'Fixture', nickName: 'Updated'),
      userSetting.saveDefaultTagSetNo(6),
      userSetting.saveDefaultFavoriteIndex(8),
    ]);
    await loading;
    final saved = await profile();
    expect(saved['nickName'] == 'Updated', isTrue);
    expect((saved['defaultTagSetNo'], saved['defaultFavoriteIndex']), (6, 8));
    expect((userSetting.defaultTagSetNo.value, userSetting.defaultFavoriteIndex.value), (6, 8));
    await read();
    expect(site.requests, hasLength(1));
  });

  test('a same-account login during a write cannot inherit an uncommitted edit', () async {
    await read();
    final previous = userSetting.defaultFavoriteIndex.value;
    final started = Completer<void>();
    final finish = Completer<void>();
    gate.afterPreference = () async {
      started.complete();
      await finish.future;
    };
    final edited = expectLater(userSetting.saveDefaultFavoriteIndex(previous == 4 ? 3 : 4), throwsA(PreferenceSaveFailure.sessionChanged));
    await started.future.timeout(const Duration(seconds: 5));
    final next = userSetting.saveUserInfo(userName: 'Second', ipbMemberId: 991, ipbPassHash: 'synthetic-fixture-hash');
    finish.complete();
    await edited;
    await next;
    final saved = await profile();
    expect(saved['userName'] == 'Second', isTrue);
    expect(saved['defaultFavoriteIndex'], previous);
  });

  test('the EX login selection accepts a live update before saving the redirect switch', () async {
    await ehSetting.saveSite('EH');
    ehSetting.site.value = 'EX';
    try {
      await localConfigService.withConfigEdit(ConfigEnum.ehCookie, () async {});
      site.imagePage = (request) {
        request.response.headers.add(HttpHeaders.setCookieHeader, 'sk=fixture');
        return html;
      };
      await read(refresh: true);
      expect(ehRequest.cookies.any((c) => c.name == 'sk'), isTrue);
      expect((await rows()).any((r) => r.cacheKey.startsWith('ehp1.')), isFalse);
      await ehSetting.saveRedirect2Eh(false);
      final selected = jsonDecode((await localConfigService.read(configKey: ConfigEnum.EHSetting))!);
      expect((selected['site'], selected['redirect2Eh']), ('EX', false));
    } finally {
      await ehSetting.saveSite('EH');
    }
  });

  for (final key in [ConfigEnum.EHSetting, ConfigEnum.ehCookie]) {
    test('a rejected ${key.name} write preserves the active site, profile and offline page', () async {
      await ehRequest.storeEHCookies([Cookie('sp', '3')]);
      await read();
      final before = await localConfigService.read(configKey: ConfigEnum.ehCookie);
      await appDb.customStatement("CREATE TRIGGER block_site BEFORE INSERT ON local_config WHEN NEW.config_key='${key.key}' "
          "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
      try {
        await expectLater(ehSetting.saveSite('EX'), throwsA(isA<StateError>()));
      } finally {
        await appDb.customStatement('DROP TRIGGER block_site');
      }
      expect(ehSetting.site.value, 'EH');
      expect(ehRequest.cookies.any((cookie) => cookie.name == 'sp'), isTrue);
      expect((await localConfigService.read(configKey: ConfigEnum.ehCookie)) == before, isTrue);
      expect(await localConfigService.read(configKey: ConfigEnum.EHSetting), isNull);
      await read();
      expect(site.requests, hasLength(1));
      await ehSetting.saveSite('EX');
      expect(ehRequest.cookies.any((cookie) => cookie.name == 'sp'), isFalse);
      expect(jsonDecode((await localConfigService.read(configKey: ConfigEnum.EHSetting))!)['site'], 'EX');
      await ehSetting.saveSite('EH');
    });
  }

  AccountLogin startLogin() => AccountLogin(ehRequest)
    ..importCookies([Cookie('ipb_member_id', '992'), Cookie('ipb_pass_hash', 'fixture')]);

  Future<void> saveLogin(AccountLogin login) => login.save(name: 'Later', member: 992, hash: 'fixture', useEx: true);

  for (final key in [ConfigEnum.userSetting, ConfigEnum.ehCookie]) {
    test('rejecting ${key.name} cannot leave a partial account or replace an active page', () async {
      await read();
      final before = await localConfigService.read(configKey: ConfigEnum.ehCookie);
      final original = await localConfigService.read(configKey: ConfigEnum.userSetting);
      await appDb.customStatement("CREATE TRIGGER block_login BEFORE INSERT ON local_config WHEN NEW.config_key='${key.key}' "
          "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
      try {
        await expectLater(saveLogin(startLogin()), throwsA(isA<StateError>()));
      } finally {
        await appDb.customStatement('DROP TRIGGER block_login');
      }
      expect((await localConfigService.read(configKey: ConfigEnum.ehCookie)) == before, isTrue);
      expect((await localConfigService.read(configKey: ConfigEnum.userSetting)) == original, isTrue);
      expect(ehRequest.matchesCurrentAccount, isTrue);
      expect(userSetting.ipbMemberId.value == 991, isTrue);
      expect(ehSetting.site.value, 'EH');
      await read();
      expect(site.requests, hasLength(1));
      await saveLogin(startLogin());
      expect(ehSetting.site.value, 'EX');
      expect(ehRequest.matchesCurrentAccount, isTrue);
      expect(userSetting.ipbMemberId.value == 992, isTrue);
      expect((await profile())['ipbMemberId'] == 992, isTrue);
      await ehSetting.saveSite('EH');
    });
  }

  test('a superseded write cannot publish or undo a newer login', () async {
    final reached = Completer<void>();
    final finish = Completer<void>();
    gate.afterPreference = () async {
      reached.complete();
      await finish.future;
    };
    final first = startLogin();
    final pending = expectLater(saveLogin(first), throwsA(isA<StateError>()));
    await reached.future.timeout(const Duration(seconds: 5));
    expect(userSetting.ipbMemberId.value == 991 && ehRequest.matchesCurrentAccount, isTrue);
    final second = AccountLogin(ehRequest)
      ..importCookies([Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
    final accepted = second.save(name: 'Current', member: 991, hash: 'synthetic-fixture-hash');
    finish.complete();
    await pending;
    await accepted;
    first.cancel();
    expect(ehRequest.matchesCurrentAccount, isTrue);
    expect((await profile())['userName'] == 'Current', isTrue);
    expect(userSetting.userName.value == 'Current', isTrue);
    expect(ehSetting.site.value, 'EH');
  });

  test('a cancelled login never writes its cookie jar', () async {
    final before = await localConfigService.read(configKey: ConfigEnum.ehCookie);
    final login = startLogin()..cancel();
    await expectLater(() => saveLogin(login), throwsA(PreferenceSaveFailure.sessionChanged));
    expect((await localConfigService.read(configKey: ConfigEnum.ehCookie)) == before, isTrue);
    expect(ehRequest.matchesCurrentAccount, isTrue);
  });

  test('rapid site selection keeps the submitted redirect preference and the last choice', () async {
    await ehSetting.saveSite('EX');
    await ehSetting.saveRedirect2Eh(true);
    final started = Completer<void>();
    final release = Completer<void>();
    gate.afterSite = () async {
      started.complete();
      await release.future;
    };
    final redirect = ehSetting.saveRedirect2Eh(false);
    await started.future.timeout(const Duration(seconds: 5));
    final first = expectLater(ehSetting.saveSite('EX'), throwsA(PreferenceSaveFailure.sessionChanged));
    final last = ehSetting.saveSite('EH');
    release.complete();
    await Future.wait([redirect, first, last]);
    final saved = jsonDecode((await localConfigService.read(configKey: ConfigEnum.EHSetting))!);
    expect((saved['site'], saved['redirect2Eh']), ('EH', false));
    expect((ehSetting.site.value, ehSetting.redirect2Eh.value), ('EH', false));
  });

  test('selecting the same profile keeps the page, preferences and site switch usable', () async {
    await ehRequest.storeEHCookies([Cookie('sp', '3')]);
    await read();
    Future<int> writes() async => (await appDb.customSelect('SELECT total_changes() AS n').getSingle()).read<int>('n');
    final before = await writes();
    await ehRequest.storeEHCookies([Cookie('sp', '3')]);
    expect(await writes(), before);
    await read();
    expect(site.requests, hasLength(1));
    await userSetting.saveDefaultTagSetNo(3);
    await ehSetting.saveSite('EX');
    await ehSetting.saveSite('EH');
  });

  test('a failed or displaced profile choice cannot publish the proposed cookie', () async {
    await read();
    final before = await localConfigService.read(configKey: ConfigEnum.ehCookie);
    Future<void> select() => ehRequest.storeEHCookies([Cookie('sp', '4')]);
    await appDb.customStatement("CREATE TRIGGER deny_profile BEFORE INSERT ON local_config WHEN NEW.config_key='eh_cookies' "
        "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    try {
      await expectLater(select(), throwsStateError);
    } finally {
      await appDb.customStatement('DROP TRIGGER deny_profile');
    }
    final replacement = await takeOver();
    await expectLater(select(), throwsA(PreferenceSaveFailure.sessionChanged));
    await expectLater(ehRequest.requestLogout(), throwsA(PreferenceSaveFailure.sessionChanged));
    expect(await replacement.isCurrent(), isTrue);
    expect(ehRequest.cookies.any((c) => c.name == 'sp'), isFalse);
    expect(await localConfigService.read(configKey: ConfigEnum.ehCookie) == before, isTrue);
  });

  test('a routine key refresh preserves both the live response and an adjacent in-flight page', () async {
    await read();
    final opened = Completer<void>();
    final release = Completer<void>();
    final other = imageLink(8);
    site.imagePage = (request) async {
      if (request.uri.path == imagePagePath(8)) {
        opened.complete();
        await release.future;
        return imagePageHtml(other);
      }
      request.response.headers.add(HttpHeaders.setCookieHeader, 'sk=fixture');
      return html;
    };
    final adjacent = ehRequest.requestImagePage(other.url, parser: EHSpiderParser.imagePage2GalleryImage);
    await opened.future.timeout(const Duration(seconds: 5));
    try {
      expect((await read(reload: 'sample')).reloadKey, 'sample');
    } finally {
      release.complete();
    }
    expect((await adjacent).imageHash, imageHash(8));
    expect(ehRequest.cookies.any((c) => c.name == 'sk'), isTrue);
    await read();
    await ehRequest.requestImagePage(other.url, parser: EHSpiderParser.imagePage2GalleryImage);
    expect(site.requests, hasLength(3));
  });

  for (final linkFirst in [true, false]) {
    test('the link and body parsers reuse one verified page, link first $linkFirst', () async {
      Future<void> resolve() async {
        final target = await ehRequest.requestImagePage(link.url, parser: EHSpiderParser.imagePage2LinkTarget);
        expect((target?.gallery.gid, target?.pageNo, target?.imageHash), (link.gid, link.pageNo, imageHash(7)));
      }

      if (linkFirst) {
        await resolve();
      } else {
        await read();
      }
      site.offline = true;
      try {
        await resolve();
        expect((await read()).imageHash, imageHash(7));
      } finally {
        site.offline = false;
      }
      expect(site.requests, hasLength(1));
      expect((await rows()).single.cacheKey.startsWith('ehp1.'), isTrue);
    });
  }

  test('a mismatched target or a caller-supplied parser cannot seed a verified body', () async {
    for (final wrong in [imagePageHtml(link, galleryGid: 44), imagePageHtml(link, shownPage: 4), imagePageHtml(link, hashPage: 9)]) {
      site.imagePage = (_) => wrong;
      await ehRequest.requestImagePage(link.url, parser: EHSpiderParser.imagePage2LinkTarget);
      expect(await rows(), isEmpty);
    }
    site.imagePage = (_) => html;
    final custom = await ehRequest.requestImagePage(link.url, parser: (headers, data) {
      final result = EHSpiderParser.imagePage2LinkTarget(headers, data);
      return result?.pageNo == link.pageNo ? result : null;
    });
    expect(custom?.pageNo, link.pageNo);
    expect((await rows()).any((row) => row.cacheKey.startsWith('ehp1.')), isFalse);
    await read();
    expect(site.requests, hasLength(5));
  });

  test('a blocked refresh does not retire the lease or permit an unverified GET', () async {
    await read();
    await peer.customStatement('BEGIN EXCLUSIVE');
    try {
      await expectLater(read(refresh: true), throwsA(isA<EHSiteException>()));
    } finally {
      await peer.customStatement('ROLLBACK');
    }
    await userSetting.saveDefaultFavoriteIndex(2);
    await userSetting.saveDefaultTagSetNo(4);
    await read();
    expect(site.requests, hasLength(1));
    final next = await takeOver();
    await expectLater(read(refresh: true), throwsA(isA<EHSiteException>()));
    await expectLater(userSetting.saveDefaultFavoriteIndex(3), throwsA(PreferenceSaveFailure.sessionChanged));
    expect(await next.isCurrent(), isTrue);
  });

  for (final key in [ConfigEnum.ehCookie, ConfigEnum.userSetting, ConfigEnum.EHSetting]) {
    test('a rejected logout deletion of ${key.name} preserves the whole session', () async {
      await ehSetting.saveSite('EX');
      final store = LocalConfigService(peer);
      Future<List<String?>> snapshot() async => [
        for (final k in [ConfigEnum.ehCookie, ConfigEnum.userSetting, ConfigEnum.EHSetting]) await store.read(configKey: k),
      ];
      final before = await snapshot();
      await appDb.customStatement("CREATE TRIGGER deny_logout BEFORE DELETE ON local_config WHEN OLD.config_key='${key.key}' "
          "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
      try {
        await expectLater(ehRequest.requestLogout(), throwsStateError);
      } finally {
        await appDb.customStatement('DROP TRIGGER deny_logout');
      }
      final after = await snapshot();
      expect([for (var i = 0; i < before.length; i++) before[i] == after[i]], everyElement(isTrue));
      expect(ehRequest.matchesCurrentAccount, isTrue);
      expect(ehSetting.site.value, 'EX');
      await ehSetting.saveSite('EH');
    });
  }

  test('a cancellation after the response committed preserves the local jar for the next preference', () async {
    await read();
    final token = CancelToken();
    site.imagePage = (request) {
      gate.afterCommit = token.cancel;
      request.response.headers.add('set-cookie', 'sk=updated');
      return html;
    };
    await expectLater(read(refresh: true, token: token), throwsA(isA<DioException>().having(CancelToken.isCancel, 'cancelled', isTrue)));
    await userSetting.saveDefaultTagSetNo(8);
    expect(ehRequest.cookies.any((c) => c.name == 'sk' && c.value == 'updated'), isTrue);
    expect((await profile())['defaultTagSetNo'], 8);
    expect(site.requests, hasLength(2));
  });

  test('a close after commit cannot orphan the saved login or prevent another login', () async {
    final attempt = startLogin();
    gate.afterCommit = attempt.cancel;
    await saveLogin(attempt);
    expect(ehRequest.matchesCurrentAccount, isTrue);
    expect(userSetting.ipbMemberId.value == (await profile())['ipbMemberId'], isTrue);
    expect(attempt.current, isFalse);
    await ehSetting.saveSite('EH');
  });

  test('re-login merges newer choices for this member and discards them for a different member', () async {
    final current = AccountLogin(ehRequest)
      ..importCookies([Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'synthetic-fixture-hash')]);
    final release = Completer<void>();
    final pending = localConfigService.withConfigEdit(ConfigEnum.ehCookie, () => release.future);
    final save = current.save(name: 'Current', member: 991, hash: 'synthetic-fixture-hash');
    try {
      final latest = await profile();
      latest['defaultFavoriteIndex'] = 4;
      latest['defaultTagSetNo'] = 7;
      await LocalConfigService(peer).write(configKey: userKey, value: jsonEncode(latest));
    } finally {
      release.complete();
    }
    await pending;
    await save;
    expect((userSetting.defaultFavoriteIndex.value, userSetting.defaultTagSetNo.value), (4, 7));
    await saveLogin(startLogin());
    expect((userSetting.defaultFavoriteIndex.value, userSetting.defaultTagSetNo.value), (null, null));
    expect((await profile())['defaultFavoriteIndex'], isNull);
    await ehSetting.saveSite('EH');
  });
}

class _Gate extends QueryInterceptor {
  void Function()? afterCommit;
  Future<void> Function()? beforeIdentityRead;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.contains('FROM main.local_config') && statement.contains('config_key IN')) {
      final hook = beforeIdentityRead;
      beforeIdentityRead = null;
      await hook?.call();
    }
    return executor.runSelect(statement, args);
  }

  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) async {
    await executor.runCustom(statement, args);
    if (statement == 'COMMIT') {
      final hook = afterCommit;
      afterCommit = null;
      hook?.call();
    }
  }

  void Function()? afterPageInsert;
  Future<void> Function()? afterPreference;
  Future<void> Function()? afterSite;

  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) async {
    final result = await executor.runUpdate(statement, args);
    if (statement.contains('local_config') && args.contains(ConfigEnum.EHSetting.key)) {
      final hook = afterSite;
      afterSite = null;
      await hook?.call();
    }
    if (statement.contains('local_config') && args.contains(ConfigEnum.userSetting.key)) {
      final hook = afterPreference;
      afterPreference = null;
      await hook?.call();
    }
    if (statement.contains('INSERT OR REPLACE INTO main.dio_cache')) {
      final hook = afterPageInsert;
      afterPageInsert = null;
      hook?.call();
    }
    return result;
  }
}

// Hold delivery, keeping the real parser identity and its isolate intact.
class _ParsedPage extends IsolateService {
  late final _initialized = doInitBean();
  late Completer<void> parsed;
  late Completer<void> release;

  Future<void> start() {
    parsed = Completer<void>();
    release = Completer<void>();
    return _initialized;
  }

  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async {
    final value = await super.run(callback, message, debugLabel: debugLabel);
    if (value is GalleryImage && !parsed.isCompleted) {
      parsed.complete();
      await release.future;
    }
    return value;
  }
}

class _Inline extends IsolateService {
  @override
  Future<R> run<Q, R>(IsolateCallback<Q, R> callback, Q message, {String? debugLabel}) async => await callback(message);
}

class _Quiet extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void trace(Object msg, [bool withStack = false]) {}
  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}
}
