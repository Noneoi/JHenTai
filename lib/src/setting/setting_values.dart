import 'dart:convert';

import 'package:get/get.dart';

import '../service/jh_service.dart';
import '../service/log.dart';

Map<String, Object?>? decodeSettings(String source) {
  try {
    final data = jsonDecode(source);
    return data is Map<String, Object?> ? data : null;
  } on FormatException {
    return null;
  }
}

T? indexedSetting<T extends Enum>(List<T> choices, Object? index) =>
    index is int && index >= 0 && index < choices.length ? choices[index] : null;

int? boundedSetting(Object? value, int min, int max) => value is int ? value.clamp(min, max) : null;

extension SettingValue<T> on Rx<T> {
  void restore(Object? stored, {List<T>? choices}) {
    if (stored is T && (choices == null || choices.contains(stored))) {
      value = stored;
    }
  }

  Future<void> saveFor(JHLifeCircleBeanWithConfigStorage owner, T next, {String? message, List<T>? choices}) async {
    if (choices != null && !choices.contains(next)) {
      return;
    }
    if (message != null) {
      log.debug(message);
    }
    value = next;
    await owner.saveBeanConfig();
  }
}
