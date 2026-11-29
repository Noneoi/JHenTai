import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/ranklist_setting.dart';

void main() {
  test('seconds accept every whole millisecond without silently rounding', () {
    for (final (input, milliseconds, display) in [
      ('0.001', 1, '0.001'),
      ('0.5', 500, '0.5'),
      ('  .5000  ', 500, '0.5'),
      ('3', 3000, '3'),
      ('75.001', 75001, '75.001'),
      ('7200.250', 7200250, '7200.25'),
      ('8640000000000', RanklistSetting.maxMilliseconds, '8640000000000'),
    ]) {
      final parsed = RanklistSetting.parseSeconds(input);
      expect(parsed, Duration(milliseconds: milliseconds), reason: input);
      expect(RanklistSetting.formatSeconds(parsed!), display);
    }

    for (final input in [
      '',
      '.',
      '0',
      '-2',
      '-0,5',
      '0.0009',
      '1.0009',
      '1..5',
      '1,23,45',
      '1e4',
      'NaN',
      'Infinity',
      '8640000000000.001',
      '99999999999999999999',
    ]) {
      expect(RanklistSetting.parseSeconds(input), isNull, reason: input);
    }
  });

  test('decimal keyboards preserve milliseconds and never discard grouping separators', () {
    for (final decimal in ['.', ',']) {
      final alternate = decimal == ',' ? '.' : ',';
      for (final input in ['0.5', '0,5', ',5000', '.5000']) {
        expect(RanklistSetting.parseSeconds(input, decimalSeparator: decimal), const Duration(milliseconds: 500));
      }
      final precise = '12${decimal}125';
      expect(RanklistSetting.parseSeconds(precise, decimalSeparator: decimal), const Duration(milliseconds: 12125));
      expect(RanklistSetting.formatSeconds(const Duration(milliseconds: 12125), decimalSeparator: decimal), precise);
      for (final input in ['1${alternate}000', '12${alternate}345', '1,234.5', '1.234,5', '1 000', '1\u00a0000', '1\u202f000', "1'000", '1,000,000']) {
        expect(RanklistSetting.parseSeconds(input, decimalSeparator: decimal), isNull, reason: input);
      }
    }
  });

  group('local settings database', () {
    setUp(() async {
      final root = await Directory.systemTemp.createTemp('jhentai-ranklist-setting-');
      final previousPathService = pathService;
      final previousDb = appDb;
      final previousLog = log;
      final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      pathService = PathService()
        ..appDocDir = root
        ..tempDir = root;
      appDb = AppDb();
      log = _SilentLog();
      addTearDown(() async {
        await appDb.close();
        appDb = previousDb;
        pathService = previousPathService;
        log = previousLog;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
        await root.delete(recursive: true);
      });
    });

    test('saves both timings together across a database reopen with other settings intact', () async {
      await localConfigService.write(configKey: ConfigEnum.networkSetting, value: '{"connectTimeout":7001,"receiveTimeout":7002}');
      final setting = RanklistSetting();
      await setting.initBean();
      expect(setting.timing.value, RanklistSetting.defaults);

      const custom = (requestInterval: Duration(milliseconds: 500), fallbackCooldown: Duration(milliseconds: 45125));
      final notifications = <RanklistTiming>[];
      setting.timing.addListener(() => notifications.add(setting.timing.value));
      await setting.saveTiming(custom);
      await setting.saveTiming(custom);
      expect(notifications, [custom]);
      expect(await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.ranklistSetting), hasLength(1));
      final stored = await localConfigService.read(configKey: ConfigEnum.ranklistSetting);
      expect(jsonDecode(stored!), {'requestIntervalMs': 500, 'fallbackCooldownMs': 45125});

      await appDb.close();
      appDb = AppDb();
      final reopened = RanklistSetting();
      await reopened.initBean();
      expect(reopened.timing.value, custom);
      final network = NetworkSetting();
      await network.initBean();
      expect(network.connectTimeout.value, 7001);
      expect(network.receiveTimeout.value, 7002);

      await reopened.saveTiming(RanklistSetting.defaults);
      final reset = RanklistSetting();
      await reset.initBean();
      expect(reset.timing.value, RanklistSetting.defaults);
    });

    test('missing and invalid fields fall back independently and a damaged record uses the defaults', () async {
      final setting = RanklistSetting();
      const defaults = RanklistSetting.defaults;
      for (final (config, interval, cooling) in [
        ('{}', defaults.requestInterval, defaults.fallbackCooldown),
        ('{"fallbackCooldownMs":125}', defaults.requestInterval, const Duration(milliseconds: 125)),
        ('{"requestIntervalMs":-500,"fallbackCooldownMs":125}', defaults.requestInterval, const Duration(milliseconds: 125)),
        ('{"requestIntervalMs":500,"fallbackCooldownMs":1.5}', const Duration(milliseconds: 500), defaults.fallbackCooldown),
        ('{"requestIntervalMs":500,"fallbackCooldownMs":0}', const Duration(milliseconds: 500), defaults.fallbackCooldown),
        ('{"requestIntervalMs":8640000000000001,"fallbackCooldownMs":125}', defaults.requestInterval, const Duration(milliseconds: 125)),
        ('{"requestIntervalMs":"500","fallbackCooldownMs":true}', defaults.requestInterval, defaults.fallbackCooldown),
        ('[]', defaults.requestInterval, defaults.fallbackCooldown),
        ('{"requestIntervalMs":99', defaults.requestInterval, defaults.fallbackCooldown),
      ]) {
        await localConfigService.write(configKey: ConfigEnum.ranklistSetting, value: config);
        await setting.initBean();
        expect(setting.timing.value, (requestInterval: interval, fallbackCooldown: cooling), reason: config);
      }
    });

    test('invalid and failed saves leave live timing intact and subsequent edits are committed in order', () async {
      final setting = RanklistSetting();
      const defaults = RanklistSetting.defaults;
      await setting.initBean();
      await expectLater(
        setting.saveTiming((requestInterval: const Duration(microseconds: 1500), fallbackCooldown: defaults.fallbackCooldown)),
        throwsArgumentError,
      );
      await expectLater(
        setting.saveTiming((requestInterval: defaults.requestInterval, fallbackCooldown: const Duration(milliseconds: -1))),
        throwsArgumentError,
      );
      expect(await localConfigService.read(configKey: ConfigEnum.ranklistSetting), isNull);
      expect(setting.timing.value, defaults);

      const first = (requestInterval: Duration(milliseconds: 800), fallbackCooldown: Duration(seconds: 30));
      const last = (requestInterval: Duration(minutes: 2), fallbackCooldown: Duration(milliseconds: 500));
      await appDb.customStatement('PRAGMA query_only = ON');
      await expectLater(setting.saveTiming(first), throwsException);
      expect(setting.timing.value, defaults);
      await appDb.customStatement('PRAGMA query_only = OFF');

      final notifications = <RanklistTiming>[];
      setting.timing.addListener(() => notifications.add(setting.timing.value));
      await Future.wait([setting.saveTiming(first), setting.saveTiming(last)]);
      expect(notifications, [first, last]);
      final reopened = RanklistSetting();
      await reopened.initBean();
      expect(reopened.timing.value, last);
    });
  });
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
