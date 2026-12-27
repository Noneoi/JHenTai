import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/main.dart' as app;
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:logger/logger.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the real startup graph initializes paths, logging and the database before advanced settings', () {
    final order = app.topologicalSort(app.lifeCircleBeans);
    final beforeSettings = order.takeWhile((bean) => bean != advancedSetting);
    expect(beforeSettings, containsAllInOrder([pathService, log, localConfigService, networkSetting]));
    expect(order, containsAllInOrder([advancedSetting, appUpdateService]));
    expect(order.toSet(), hasLength(order.length));
  });

  group('application logging during cold start', () {
    late Directory root;
    late _PausedStore store;
    late _Console console;

    setUp(() async {
      final previousBeans = app.lifeCircleBeans;
      final previousPaths = pathService;
      final previousLog = log;
      final previousSettings = advancedSetting;
      final previousStore = localConfigService;
      root = await Directory.systemTemp.createTemp('log-bootstrap-');
      final db = AppDb.forTesting(NativeDatabase.memory());
      localConfigService = store = _PausedStore(db);
      pathService = _Paths()..appDocDir = root;
      advancedSetting = AdvancedSetting()..enableLogging.value = false;
      log = _Log()..devPrinter = _Console();
      addTearDown(() async {
        await log.clear();
        await db.close();
        app.lifeCircleBeans = previousBeans;
        pathService = previousPaths;
        log = previousLog;
        advancedSetting = previousSettings;
        localConfigService = previousStore;
        await root.delete(recursive: true);
      });
    });

    Future<void> start({JHLifeCircleBean? last}) {
      console = _Console();
      log = _Log()..devPrinter = console;
      advancedSetting = AdvancedSetting();
      // NetworkSetting performs the earlier local DB read without starting a client.
      app.lifeCircleBeans = [NetworkSetting(), advancedSetting, if (last != null) last];
      return app.initializeServices();
    }

    Future<void> expectSilent() async {
      expect(await log.listLogs(), isEmpty);
      expect(console.starts, 0);
      expect(console.messages, isEmpty);
      expect(root.listSync(), isEmpty);
    }

    test('a saved opt-out survives restart and even a later opt-in never replays early data', () async {
      advancedSetting.enableLogging.value = true;
      await advancedSetting.saveEnableLogging(false);
      await log.clear();
      final startup = start();
      await store.reading.future;
      log.info('private-early');
      log.download('private-transfer');
      log.error('private-error', StateError('private-detail'), StackTrace.fromString('private-stack'));
      await expectSilent();
      store.resume.complete();
      await startup;
      log.warning('private-late');
      await expectSilent();
      expect(store.reads, 1);

      await advancedSetting.saveEnableLogging(true);
      log.info('new session');
      final content = (await log.listLogs()).single.readAsStringSync();
      expect(content, contains('new session'));
      expect(content, isNot(contains('private-')));
      expect(console.messages, ['new session']);
    });

    test('opt-in reports a bounded set of early error types only, then honors the verbose switch', () async {
      await store.write(configKey: ConfigEnum.advancedSetting, value: '{"enableLogging":true,"enableVerboseLogging":false}');
      final startup = start();
      await store.reading.future;
      for (int i = 0; i < 50; i++) {
        log.error('private-$i', StateError('private-cause'), StackTrace.fromString('private-stack'));
      }
      for (final type in [FormatException, ArgumentError, RangeError, TypeError, FileSystemException, TimeoutException, Exception, UnsupportedError]) {
        log.error('private-type', type);
      }
      await expectSilent();
      store.resume.complete();
      await startup;
      log.download('private-transfer');
      log.info('normal logging');
      final content = (await log.listLogs()).single.readAsStringSync();
      expect(content, contains('StateError'));
      expect(content, contains('normal logging'));
      expect(content, isNot(contains('private-')));
      expect(console.messages, hasLength(2));
      expect(console.messages.first, contains('FormatException'));
      expect(console.messages.first, isNot(contains('UnsupportedError')));
      expect(console.messages.join(), isNot(contains('private-')));
      expect(store.reads, 1);
    });

    for (final sample in ['missing', 'rejected', '{', '{}', '{"enableLogging":true,"enableVerboseLogging":42}']) {
      test('uncertain logging preference stays off ($sample)', () async {
        if (sample.startsWith('{')) {
          await store.write(configKey: ConfigEnum.advancedSetting, value: sample);
        }
        final startup = start();
        await store.reading.future;
        if (sample == 'rejected') {
          store.resume.completeError(const FileSystemException('private-read-error'));
        } else {
          store.resume.complete();
        }
        await startup;
        log.error('private-late');
        await expectSilent();
        expect(advancedSetting.enableLogging.value, isFalse);
      });
    }

    for (final reject in [false, true]) {
      test('a startup refresh supersedes an earlier opt-in even if the new row cannot be read (reject=$reject)', () async {
        await store.write(configKey: ConfigEnum.advancedSetting, value: '{"enableLogging":true}');
        store.rejectRefresh = reject;
        store.resume.complete();
        await start(last: _Refresh());
        expect(store.reads, 2);
        expect(advancedSetting.enableLogging.value, isFalse);
        await expectSilent();
      });
    }
  });
}

class _PausedStore extends LocalConfigService {
  _PausedStore(AppDb db) : super(db);
  final reading = Completer<void>();
  final resume = Completer<void>();
  int reads = 0;
  bool rejectRefresh = false;

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async {
    if (configKey != ConfigEnum.advancedSetting) {
      return super.read(configKey: configKey, subConfigKey: subConfigKey);
    }
    if (reads++ == 0) {
      reading.complete();
      await resume.future;
    } else if (rejectRefresh) {
      throw const FileSystemException('private-refresh-error');
    }
    return super.read(configKey: configKey, subConfigKey: subConfigKey);
  }
}

class _Refresh extends Fake implements JHLifeCircleBean {
  @override
  List<JHLifeCircleBean> get initDependencies => [advancedSetting];

  @override
  Future<void> initBean() async {
    log.error('private-during-refresh');
    await localConfigService.write(configKey: ConfigEnum.advancedSetting, value: '{"enableLogging":false}');
    await advancedSetting.refreshBean();
  }
}

// Use the actual startup loop and mixins without platform paths or global error handlers.
class _Paths extends PathService {
  @override
  Future<void> doInitBean() async {}
}

class _Log extends LogService {
  @override
  Future<void> doInitBean() async {}
}

class _Console extends LogPrinter {
  final messages = <Object>[];
  int starts = 0;

  @override
  Future<void> init() async {
    starts++;
  }

  @override
  List<String> log(LogEvent event) {
    messages.add(event.message);
    return [];
  }
}
