import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Recorder recorder;
  setUp(() {
    final previous = log;
    log = recorder = _Recorder();
    addTearDown(() => log = previous);
  });

  test('saving settings keeps account and access values out of diagnostics', () async {
    final previous = localConfigService;
    final db = AppDb.forTesting(NativeDatabase.memory());
    localConfigService = LocalConfigService(db);
    addTearDown(() async {
      localConfigService = previous;
      await db.close();
    });
    final bot = ArchiveBotSetting();
    final security = SecuritySetting();
    final user = UserSetting();
    await NetworkSetting().saveProxy(JProxyType.http, 'private-host.invalid', 'private-user', 'private-password');
    await bot.saveConfig(type: ArchiveBotType.ehArBot, address: 'https://private-host.invalid/', key: 'private-key');
    await bot.saveApiAddress('https://private-host.invalid/changed');
    await bot.saveApiKey('private-changed');
    await user.saveUserInfo(userName: 'private-account', ipbMemberId: 4977821, ipbPassHash: 'private-value');
    await user.saveUserNameAndAvatarAndNickName(userName: 'private-name', nickName: 'private-nick');
    await security.savePassword('private-sample');
    final messages = recorder.messages.join('\n');
    expect(messages, isNot(contains('private-')));
    expect(messages, isNot(contains('4977821')));
    expect(messages, isNot(contains(security.encryptedPassword.value!)));
    final saved = jsonDecode((await localConfigService.read(configKey: ConfigEnum.archiveBotSetting))!);
    expect(saved['apiKey'], 'private-changed');
    expect(user.ipbPassHash.value, 'private-value');
  });

  test('refresh recognizes separate headers and waits for storage before reporting success', () async {
    final delay = Completer<void>();
    var saved = false;
    final op = CookieUtil.saveRefreshedIgneous([
      'bad name=private-invalid',
      'unrelated=private; HttpOnly; Secure',
      'igneous=private-value==; Path=/; Secure; HttpOnly',
    ], (items) async {
      expect(items.single.name, 'igneous');
      expect(items.single.value, 'private-value==');
      await delay.future;
    }).then((success) => saved = success);
    await Future<void>.delayed(Duration.zero);
    expect(saved, isFalse);
    delay.complete();
    expect(await op, isTrue);
    expect(recorder.messages, isEmpty);
  });

  test('missing and rejected refreshes do not save, and storage errors propagate', () async {
    for (final headers in [null, ['unrelated=private; HttpOnly'], ['igneous='], ['igneous=mystery']]) {
      expect(await CookieUtil.saveRefreshedIgneous(headers, (_) => fail('unexpected write')), isFalse);
    }
    final failure = StateError('storage rejected');
    await expectLater(CookieUtil.saveRefreshedIgneous(['igneous=private'], (_) async => throw failure), throwsA(same(failure)));
    expect(recorder.messages, isEmpty);
  });

  test('values containing equals signs round-trip without being logged', () {
    const value = 'sample=private-value==; next=';
    expect(CookieUtil.parse2String(CookieUtil.parse2Cookies(value)), value);
    expect(recorder.messages, isEmpty);
  });

  test('malformed pasted data stays out of errors and diagnostic parameters', () {
    expect(CookieUtil.parse2Cookies('sample=private-data; invalid'), isEmpty);
    expect(CookieUtil.parse2Cookies('bad name=private-other'), isEmpty);
    expect(recorder.messages.join('\n'), isNot(contains('private-')));
  });
}

class _Recorder extends LogService {
  final messages = <String>[];

  @override
  void debug(Object msg, [bool withStack = false]) => messages.add('$msg');

  @override
  void info(Object msg, [bool withStack = false]) => messages.add('$msg');

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => messages.add('$msg $error');

  @override
  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {
    messages.add('$throwable $extraInfos');
  }
}
