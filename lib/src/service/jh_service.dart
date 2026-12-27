import 'dart:async';

import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';

import 'log.dart';

abstract interface class JHLifeCircleBean {
  List<JHLifeCircleBean> get initDependencies;

  Future<void> initBean();

  void afterBeanReady();
}

Future<void> _runBeanAction(String name, FutureOr<void> Function() action, void Function(Object) success) async {
  try {
    // Keep synchronous hooks in the current turn, including their success log.
    final result = action();
    if (result is Future<void>) {
      await result;
    }
    success('$name success');
  } catch (e, stack) {
    log.error('$name failed', e, stack);
  }
}

mixin JHLifeCircleBeanErrorCatch {
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  Future<void> initBean() => _runBeanAction('Init $runtimeType', doInitBean, log.debug);

  Future<void> afterBeanReady() => _runBeanAction('$runtimeType afterBeanReady', doAfterBeanReady, log.trace);

  Future<void> doInitBean();

  Future<void> doAfterBeanReady();
}

mixin JHLifeCircleBeanWithConfigStorage {
  bool _configurationLoaded = false;
  bool get configurationLoaded => _configurationLoaded;

  List<JHLifeCircleBean> get initDependencies => [pathService, log, localConfigService];

  ConfigEnum get configEnum;

  Future<void> initBean() => _loadConfig(initialize: true);

  void afterBeanReady() => unawaited(_runBeanAction('$runtimeType afterBeanReady', doAfterBeanReady, log.debug));

  Future<void> refreshBean() => _loadConfig(initialize: false);

  Future<void> _loadConfig({required bool initialize}) async {
    _configurationLoaded = false;
    final name = '${initialize ? 'Init' : 'Refresh'} $runtimeType config';
    try {
      if (initialize) {
        await doInitBean();
      }
      final configString = await localConfigService.read(configKey: configEnum);
      if (configString != null) {
        applyBeanConfig(configString);
      }
      _configurationLoaded = true;
      log.debug(configString == null ? '$name success with default' : '$name success');
    } catch (e, stack) {
      log.error('$name failed', e, stack);
    }
  }

  Future<int> saveBeanConfig() {
    return localConfigService.write(configKey: configEnum, value: toConfigString());
  }

  Future<bool> clearBeanConfig() {
    log.debug('Clear $runtimeType config');
    return localConfigService.delete(configKey: configEnum);
  }

  void applyBeanConfig(String configString);

  Future<void> doInitBean();

  FutureOr<void> doAfterBeanReady();

  String toConfigString();
}
