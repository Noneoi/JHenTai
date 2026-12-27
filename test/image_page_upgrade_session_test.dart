import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';

import 'fixtures/favorite_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isMacOS) {
    return;
  }

  test('the upgrade session protects logins and preferences without claiming an image partition', () async {
    final original = (appDb, log, driftRuntimeOptions.dontWarnAboutMultipleDatabases);
    final root = await Directory.systemTemp.createTemp('account-upgrade-');
    final file = File('${root.path}/upgrade.sqlite');
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    log = LogService()..beginStartup();
    addTearDown(() async {
      appDb = original.$1;
      log = original.$2;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = original.$3;
      await root.delete(recursive: true);
    });

    final previous = AppDb.forTesting(NativeDatabase(file));
    try {
      await previous.customStatement('ALTER TABLE image DROP COLUMN source_revision');
      await previous.customStatement('PRAGMA user_version = 28');
    } finally {
      await previous.close();
    }
    appDb = AppDb.forTesting(NativeDatabase(file));
    addTearDown(appDb.close);
    final site = await FavoriteBrowseSite.startApplicationClient();
    addTearDown(site.close);
    final peer = AppDb.forTesting(NativeDatabase(file));
    addTearDown(peer.close);
    final store = LocalConfigService(peer);
    expect(appDb.compatibleImagePages, isFalse);
    expect(localConfigService.preservePagePreferences, isNotNull);

    Future<void> login() {
      final attempt = AccountLogin(ehRequest)
        ..importCookies([Cookie('ipb_member_id', '991'), Cookie('ipb_pass_hash', 'fixture')]);
      return attempt.save(name: 'First', member: 991, hash: 'fixture');
    }

    Future<void> refuse() => appDb.customStatement("CREATE TRIGGER block BEFORE INSERT ON local_config WHEN NEW.config_key='userSetting' "
        "BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    await refuse();
    await expectLater(login(), throwsStateError);
    expect(userSetting.hasLoggedIn(), isFalse);
    expect(await store.read(configKey: ConfigEnum.ehCookie) == null, isTrue);
    await appDb.customStatement('DROP TRIGGER block');
    await login();
    expect(ehRequest.matchesCurrentAccount, isTrue);
    await ehSetting.saveSite('EX');
    await ehSetting.saveRedirect2Eh(false);
    await refuse();
    await expectLater(userSetting.saveDefaultTagSetNo(2), throwsA(PreferenceSaveFailure.storage));
    expect(userSetting.defaultTagSetNo.value, isNull);
    await appDb.customStatement('DROP TRIGGER block');
    await userSetting.saveDefaultTagSetNo(2);

    const user = ConfigEnum.userSetting;
    final newer = jsonDecode((await store.read(configKey: user))!) as Map;
    newer['defaultTagSetNo'] = 5;
    await store.write(configKey: user, value: jsonEncode(newer));
    await expectLater(userSetting.saveDefaultTagSetNo(4), throwsA(PreferenceSaveFailure.sessionChanged));
    await userSetting.saveDefaultFavoriteIndex(7);
    final fields = jsonDecode((await store.read(configKey: user))!) as Map;
    expect((fields['defaultTagSetNo'], fields['defaultFavoriteIndex']), (5, 7));
    final replacement = jsonEncode({...fields, 'ipbMemberId': 992});
    await store.write(configKey: user, value: replacement);
    await expectLater(login(), throwsA(PreferenceSaveFailure.sessionChanged));
    await expectLater(ehSetting.saveSite('EH'), throwsA(PreferenceSaveFailure.sessionChanged));
    await expectLater(userSetting.saveDefaultFavoriteIndex(8), throwsA(PreferenceSaveFailure.sessionChanged));
    expect(await store.read(configKey: user) == replacement, isTrue);
    expect(ehSetting.site.value, 'EX');
    expect(site.requests, isEmpty);
  });
}
