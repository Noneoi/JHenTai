import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';

import '../database/database.dart';

class LocalConfig {
  ConfigEnum configKey;
  String subConfigKey;
  String value;
  String utime;

  LocalConfig({
    required this.configKey,
    required this.subConfigKey,
    required this.value,
    required this.utime,
  });

  Map<String, dynamic> toJson() {
    return {
      "configKey": this.configKey.key,
      "subConfigKey": this.subConfigKey,
      "value": this.value,
      "utime": this.utime,
    };
  }

  factory LocalConfig.fromJson(Map<String, dynamic> json) {
    return LocalConfig(
      configKey: ConfigEnum.from(json["configKey"]),
      subConfigKey: json["subConfigKey"],
      value: json["value"],
      utime: json["utime"],
    );
  }
}

LocalConfigService localConfigService = LocalConfigService();

class LocalConfigService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String defaultSubConfigKey = '';

  final _readIndexChanges = StreamController<Map<String, String?>>.broadcast(sync: true);

  /// The keys and values committed by this instance. A null value means a deleted row.
  Stream<Map<String, String?>> get readIndexChanges => _readIndexChanges.stream;

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<int> write({required ConfigEnum configKey, String subConfigKey = defaultSubConfigKey, required String value}) {
    final write = appDb.managers.localConfig.create(
      (l) => l(configKey: configKey.key, subConfigKey: subConfigKey, value: value, utime: DateTime.now().toString()),
      mode: InsertMode.insertOrReplace,
    );
    if (configKey != ConfigEnum.readIndexRecord) {
      return write;
    }
    return write.then((result) {
      _readIndexChanges.add({subConfigKey: value});
      return result;
    });
  }

  Future<void> batchWrite(List<LocalConfigCompanion> localConfigs) async {
    await appDb.managers.localConfig.bulkCreate(
      (l) => localConfigs
          .map((i) => l(
                configKey: i.configKey.value,
                subConfigKey: i.subConfigKey.value,
                value: i.value.value,
                utime: DateTime.now().toString(),
              ))
          .toList(),
      mode: InsertMode.insertOrReplace,
    );
    final changes = {
      for (final config in localConfigs)
        if (config.configKey.value == ConfigEnum.readIndexRecord.key) config.subConfigKey.value: config.value.value,
    };
    if (changes.isNotEmpty) {
      _readIndexChanges.add(changes);
    }
  }

  Future<String?> read({required ConfigEnum configKey, String subConfigKey = defaultSubConfigKey}) {
    return appDb.managers.localConfig
        .filter((config) => config.configKey.equals(configKey.key) & config.subConfigKey.equals(subConfigKey))
        .getSingleOrNull()
        .then((value) => value?.value);
  }

  /// Read only the requested keys. The composite primary key also covers legacy rows.
  Future<Map<String, String>> readValues(AppDb db, ConfigEnum configKey, Iterable<String> subConfigKeys) async {
    final values = <String, String>{};
    for (final keys in subConfigKeys.slices(500)) {
      final placeholders = List.filled(keys.length, '?').join(', ');
      final rows = await db.customSelect(
        'SELECT sub_config_key, value FROM local_config WHERE config_key = ? AND sub_config_key IN ($placeholders)',
        variables: [Variable(configKey.key), for (final key in keys) Variable(key)],
      ).get();
      for (final row in rows) {
        final value = row.data['value'];
        // A malformed value still belongs to an existing row.
        values[row.data['sub_config_key'] as String] = value is String ? value : '';
      }
    }
    return values;
  }

  Future<List<LocalConfig>> readWithAllSubKeys({required ConfigEnum configKey}) {
    return appDb.managers.localConfig.filter((config) => config.configKey.equals(configKey.key)).get().then((value) {
      return value
          .map((e) => LocalConfig(
                configKey: ConfigEnum.from(e.configKey),
                subConfigKey: e.subConfigKey,
                value: e.value,
                utime: e.utime,
              ))
          .toList();
    });
  }

  Future<bool> delete({required ConfigEnum configKey, String subConfigKey = defaultSubConfigKey}) {
    final delete = appDb.managers.localConfig
        .filter((config) => config.configKey.equals(configKey.key) & config.subConfigKey.equals(subConfigKey))
        .delete()
        .then((value) => value > 0);
    if (configKey != ConfigEnum.readIndexRecord) {
      return delete;
    }
    return delete.then((result) {
      _readIndexChanges.add({subConfigKey: null});
      return result;
    });
  }
}
