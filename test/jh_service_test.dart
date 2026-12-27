import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/main.dart' show topologicalSort;
import 'package:jhentai/src/service/built_in_blocked_user_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';

void main() {
  late _Log messages;

  setUp(() {
    final previous = log;
    log = messages = _Log();
    addTearDown(() => log = previous);
  });

  test('ready starts every hook immediately and reports each success only after it finishes', () async {
    final slow = Completer<void>();
    final starts = <String>[];
    final beans = <JHLifeCircleBean>[
      _Favorites(() {
        starts.add('favorites');
        return slow.future;
      }),
      _Tags(() async => starts.add('tags')),
      MouseSetting(),
    ];
    for (final bean in beans) {
      bean.afterBeanReady();
    }

    expect(starts, ['favorites', 'tags']);
    expect(messages.debugs, ['MouseSetting afterBeanReady success']);
    await pumpEventQueue(times: 1);
    expect(messages.traces, ['_Tags afterBeanReady success']);
    expect(messages.debugs, hasLength(1));

    slow.complete();
    await pumpEventQueue(times: 1);
    expect(messages.debugs, ['MouseSetting afterBeanReady success', '_Favorites afterBeanReady success']);
    expect(messages.errors, isEmpty);
  });

  test('synchronous and delayed failures keep their original errors and stacks and allow later hooks', () async {
    final syncError = StateError('synchronous');
    const delayedError = FormatException('delayed');
    final stack = StackTrace.current;
    final blockedUsers = _BlockedUsers();
    _Favorites(() => throw syncError).afterBeanReady();
    blockedUsers.afterBeanReady();
    MouseSetting().afterBeanReady();
    expect(messages.errors.single.message, '_Favorites afterBeanReady failed');
    expect(messages.errors.single.error, same(syncError));
    expect(messages.errors.single.stack, isNotNull);

    blockedUsers.pending.completeError(delayedError, stack);
    await pumpEventQueue(times: 1);
    expect(messages.errors, hasLength(2));
    expect(messages.errors.last.message, '_BlockedUsers afterBeanReady failed');
    expect(messages.errors.last.error, same(delayedError));
    expect(messages.errors.last.stack.toString(), stack.toString());
    expect(messages.debugs, ['MouseSetting afterBeanReady success']);
  });

  test('ordinary services also wait for the actual refresh and report a delayed failure once', () async {
    final pending = Completer<void>();
    final failure = StateError('refresh failed');
    final stack = StackTrace.current;
    final ready = _Tags(() => pending.future).afterBeanReady();
    await pumpEventQueue(times: 1);
    expect(messages.traces, isEmpty);
    pending.completeError(failure, stack);
    await ready;
    expect(messages.errors.single.message, '_Tags afterBeanReady failed');
    expect(messages.errors.single.error, same(failure));
    expect(messages.errors.single.stack.toString(), stack.toString());
    expect(messages.traces, isEmpty);
  });

  test('config loads after init and a refresh with no row keeps the current value', () async {
    final previous = localConfigService;
    final db = AppDb.forTesting(NativeDatabase.memory());
    localConfigService = LocalConfigService(db);
    addTearDown(() async {
      localConfigService = previous;
      await db.close();
    });

    final setting = _Mouse();
    final init = setting.initBean();
    await localConfigService.write(configKey: ConfigEnum.mouseSetting, value: '{"wheelScrollSpeed":8.5}');
    expect(messages.debugs, isEmpty);
    setting.initialized.complete();
    await init;
    expect(setting.wheelScrollSpeed.value, 8.5);

    await localConfigService.delete(configKey: ConfigEnum.mouseSetting);
    await setting.refreshBean();
    expect(setting.wheelScrollSpeed.value, 8.5);
    await localConfigService.write(configKey: ConfigEnum.mouseSetting, value: '{');
    await setting.refreshBean();
    expect(setting.initCalls, 1);
    expect(messages.debugs, ['Init _Mouse config success', 'Refresh _Mouse config success with default']);
    expect(messages.errors.single.message, 'Refresh _Mouse config failed');
    expect(messages.errors.single.error, isA<FormatException>());
    expect(messages.errors.single.stack, isNotNull);
  });

  test('diamond dependencies, repeated roots and repeated edges retain first traversal order', () {
    final common = _Node();
    final left = _Node()..dependencies.add(common);
    final right = _Node()..dependencies.addAll([common, common]);
    final root = _Node()..dependencies.addAll([left, right]);
    final independent = _Node();
    final roots = [root, right, independent, root];
    expect(topologicalSort(roots), [common, left, right, root, independent]);
    expect(roots, [root, right, independent, root]);
    expect(common.visits, 1);
    expect(topologicalSort([]), isEmpty);
  });

  test('self references and indirect cycles fail before initialization', () {
    final first = _Node();
    final second = _Node()..dependencies.add(first);
    final cycle = throwsA(isA<Exception>().having((e) => e.toString(), 'message', 'Exception: Circular dependency detected'));
    first.dependencies.add(first);
    expect(() => topologicalSort([first]), cycle);
    first.dependencies[0] = second;
    expect(() => topologicalSort([first]), cycle);
  });
}

class _BlockedUsers extends BuiltInBlockedUserService {
  final pending = Completer<void>();

  @override
  Future<void> doAfterBeanReady() => pending.future;
}

class _Favorites extends FavoriteSetting {
  _Favorites(this.fetch);
  final Future<void> Function() fetch;

  @override
  Future<void> fetchDataFromEH() => fetch();
}

class _Tags extends MyTagsSetting {
  _Tags(this.fetch);
  final Future<void> Function() fetch;

  @override
  Future<void> refreshAllOnlineTagSets() => fetch();
}

class _Mouse extends MouseSetting {
  final initialized = Completer<void>();
  int initCalls = 0;

  @override
  Future<void> doInitBean() {
    initCalls++;
    return initialized.future;
  }
}

class _Node extends Fake implements JHLifeCircleBean {
  final dependencies = <JHLifeCircleBean>[];
  int visits = 0;

  @override
  List<JHLifeCircleBean> get initDependencies {
    visits++;
    return dependencies;
  }
}

class _Log extends Fake implements LogService {
  final debugs = <Object>[];
  final traces = <Object>[];
  final errors = <({Object message, Object? error, StackTrace? stack})>[];

  @override
  void debug(Object msg, [bool withStack = false]) => debugs.add(msg);

  @override
  void trace(Object msg, [bool withStack = false]) => traces.add(msg);

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add((message: msg, error: error, stack: stackTrace));
}
