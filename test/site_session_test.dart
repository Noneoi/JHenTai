import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
// Substitute only the platform interface used by WebViewCookieManager.
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fixtures/favorite_pages.dart';

class _Cookies extends PlatformWebViewCookieManager {
  _Cookies(super.params) : super.implementation();

  @override
  Future<bool> clearCookies() async => true;
}

class _Browser extends WebViewPlatform {
  @override
  PlatformWebViewCookieManager createPlatformCookieManager(PlatformWebViewCookieManagerCreationParams params) => _Cookies(params);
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

String _settings(int rows) {
  const display = '<div class="optouter"><p><label><input checked="checked"> Compact</label></p></div>';
  return '<form id="profile_form"><select><option value="1" selected="selected">Sample</option></select></form>'
      '${display * 9}<div id="trsel"><div><label><input checked="checked">$rows</label></div></div>';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    return;
  }

  test('site listeners discard a late EX response on logout and refresh only the next login', () async {
    final original = (appDb, log, isolateService, siteSetting, WebViewPlatform.instance, driftRuntimeOptions.dontWarnAboutMultipleDatabases);
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    WebViewPlatform.instance = _Browser();
    log = _Quiet();
    isolateService = IsolateService();
    await isolateService.doInitBean();
    appDb = AppDb.forTesting(NativeDatabase.memory());
    addTearDown(() async {
      await appDb.close();
      appDb = original.$1;
      log = original.$2;
      isolateService = original.$3;
      siteSetting = original.$4;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = original.$6;
      if (original.$5 != null) {
        WebViewPlatform.instance = original.$5;
      }
    });
    final site = await FavoriteBrowseSite.startApplicationClient(allowEx: true);
    addTearDown(site.close);

    Future<void> login() {
      final attempt = AccountLogin(ehRequest)..importCookies([
        Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'fixture'), Cookie('igneous', 'current'),
      ]);
      return attempt.save(name: 'Fixture', member: 991, hash: 'fixture', useEx: true);
    }

    await login();
    siteSetting = SiteSetting();
    await siteSetting.initBean();
    site.settingsPage = (_) => _settings(6);
    await siteSetting.doAfterBeanReady();
    expect(SiteSetting.thumbnailRows.value, 6);

    final pending = Completer<void>();
    final release = Completer<void>();
    final signed = <bool>[];
    site.settingsPage = (request) async {
      signed.add(request.cookies.any((c) => c.name == 'ipb_member_id'));
      if (signed.length == 1) {
        pending.complete();
        await release.future;
        request.response.headers.add('set-cookie', 'sk=old');
        return _settings(13);
      }
      return _settings(8);
    };
    final previous = siteSetting.fetchDataFromEH();
    await pending.future.timeout(const Duration(seconds: 5));
    try {
      await ehRequest.requestLogout();
      expect((userSetting.hasLoggedIn(), ehSetting.site.value, SiteSetting.thumbnailRows.value), (false, 'EH', 4));
      for (final key in [ConfigEnum.siteSetting, ConfigEnum.userSetting, ConfigEnum.ehCookie]) {
        expect(await localConfigService.read(configKey: key) == null, isTrue);
      }
      final updated = SiteSetting.thumbnailRows.stream.firstWhere((v) => v == 8);
      await login();
      await updated.timeout(const Duration(seconds: 5));
    } finally {
      release.complete();
    }
    await previous;
    expect(signed, [true, true]);
    expect(SiteSetting.thumbnailRows.value, 8);
    final latest = await localConfigService.read(configKey: ConfigEnum.siteSetting);
    expect(jsonDecode(latest!)['thumbnailRows'], 8);
    expect(ehRequest.cookies.any((c) => c.name == 'sk'), isFalse);

    // A locally received credential rotation invalidates reads, but the
    // same login still owns the rows it needs to clear.
    final stale = ehRequest.captureSession();
    site.settingsPage = (request) {
      request.response.headers.add('set-cookie', 'ipb_pass_hash=rotated');
      return _settings(11);
    };
    await siteSetting.fetchDataFromEH();
    expect((ehRequest.matchesCurrentAccount, stale(), SiteSetting.thumbnailRows.value), (false, false, 8));
    await expectLater(ehRequest.requestSettingPage(EHSpiderParser.settingPage2SiteSetting), throwsA(isA<EHSiteException>()));
    await appDb.customStatement("CREATE TRIGGER keep_settings BEFORE DELETE ON local_config WHEN OLD.config_key='siteSetting' "
        "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    try {
      await expectLater(ehRequest.requestLogout(), throwsStateError);
      expect((userSetting.hasLoggedIn(), ehSetting.site.value, SiteSetting.thumbnailRows.value), (true, 'EX', 8));
      for (final key in [ConfigEnum.siteSetting, ConfigEnum.userSetting, ConfigEnum.ehCookie]) {
        expect(await localConfigService.read(configKey: key) != null, isTrue);
      }
    } finally {
      await appDb.customStatement('DROP TRIGGER keep_settings');
    }
    await ehRequest.requestLogout();
    expect(userSetting.hasLoggedIn(), isFalse);
    expect(SiteSetting.thumbnailRows.value, 4);
    expect(site.requests, hasLength(4));
    expect(await localConfigService.read(configKey: ConfigEnum.ehCookie) == null, isTrue);
  });
}
