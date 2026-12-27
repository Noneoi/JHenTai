import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:retry/retry.dart';
import 'package:sqlite3/sqlite3.dart' show SqlError, SqliteException;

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
      "configKey": configKey.key,
      "subConfigKey": subConfigKey,
      "value": value,
      "utime": utime,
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

typedef LocalConfigSnapshot = ({String value, String utime});

enum PreferenceSaveFailure implements Exception { sessionChanged, storage }

class LocalConfigService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  LocalConfigService([this._database]);

  final AppDb? _database;
  AppDb get _db => _database ?? appDb;
  bool usesDatabase(AppDb db) => identical(_db, db);

  static const String defaultSubConfigKey = '';

  final _readIndexChanges = StreamController<Map<String, String?>>.broadcast(sync: true);
  final _pendingEdits = <ConfigEnum, Future<void>>{};
  int _identityWrites = 0;
  final _failedIdentityWrites = <ConfigEnum>{};
  // Inside the cookie queue, later edits have not started. Direct identity
  // writes can still be pending or have failed independently of that queue.
  bool get identityWritesSettled => _failedIdentityWrites.isEmpty && _identityWrites == 0;
  bool get identityReady => identityWritesSettled && pendingCookieEdits == null;

  // Deliberately separate from write(): explicit re-login and site changes
  // can persist identical values and must still revoke cached permissions.
  Future<void> Function(ConfigEnum, Map<String, Object?> changes, void Function() apply)? preservePagePreferences;
  Future<void>? get pendingCookieEdits => _pendingEdits[ConfigEnum.ehCookie];

  // Some login callers deliberately do not await their writes. Never infer a
  // stable anonymous account from a partially committed login or logout.
  Future<T> _track<T>(ConfigEnum key, Future<T> operation) {
    if (key != ConfigEnum.ehCookie && key != ConfigEnum.userSetting && key != ConfigEnum.EHSetting) {
      return operation;
    }
    _identityWrites++;
    return operation.then((value) {
      _identityWrites--;
      _failedIdentityWrites.remove(key);
      return value;
    }, onError: (Object error, StackTrace stack) {
      _identityWrites--;
      _failedIdentityWrites.add(key);
      Error.throwWithStackTrace(error, stack);
    });
  }

  /// The keys and values committed by this instance. A null value means a deleted row.
  Stream<Map<String, String?>> get readIndexChanges => _readIndexChanges.stream;

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<int> write({required ConfigEnum configKey, String subConfigKey = defaultSubConfigKey, required String value}) {
    final write = _db.managers.localConfig.create(
      (l) => l(configKey: configKey.key, subConfigKey: subConfigKey, value: value, utime: DateTime.now().toString()),
      mode: InsertMode.insertOrReplace,
    );
    if (configKey != ConfigEnum.readIndexRecord) {
      return _track(configKey, write);
    }
    return write.then((result) {
      _readIndexChanges.add({subConfigKey: value});
      return result;
    });
  }

  /// Copy legacy settings in one transaction. A retry on a modern installation
  /// can fill gaps, but must leave subsequent edits intact.
  Future<void> importLegacyValues(Map<ConfigEnum, Map<String, String>> groups, {required bool onlyIfMissing}) async {
    if (groups.isEmpty) {
      return;
    }
    final db = _db;
    final changed = <ConfigEnum, Map<String, String>>{};
    final time = DateTime.now().toString();
    await db.transaction(() async {
      final rows = <LocalConfigData>[];
      for (final group in groups.entries) {
        final values = Map.of(group.value);
        if (onlyIfMissing) {
          final existing = await readValues(db, group.key, values.keys);
          values.removeWhere((key, _) => existing.containsKey(key));
        }
        if (values.isEmpty) {
          continue;
        }
        changed[group.key] = values;
        for (final entry in values.entries) {
          rows.add(LocalConfigData(configKey: group.key.key, subConfigKey: entry.key, value: entry.value, utime: time));
        }
      }
      for (final (index, chunk) in rows.slices(500).indexed) {
        if (index > 0) {
          await Future<void>.delayed(Duration.zero);
        }
        await db.batch((batch) => batch.insertAll(db.localConfig, chunk, mode: onlyIfMissing ? InsertMode.insertOrIgnore : InsertMode.insertOrReplace));
      }
      for (final group in changed.entries) {
        final saved = await readValues(db, group.key, group.value.keys);
        if (group.value.entries.any((entry) => saved[entry.key] != entry.value)) {
          throw StateError('Legacy setting did not persist: ${group.key.name}');
        }
      }
    });
    if (changed[ConfigEnum.readIndexRecord] case final positions?) {
      _readIndexChanges.add(positions);
    }
  }

  /// Move the row itself so a failed write cannot discard the old search.
  Future<void> renameSearchKey(String previous, String next) async {
    final db = _db;
    const search = ConfigEnum.searchConfig;
    await db.transaction(() async {
      final records = await readValues(db, search, [previous, next]);
      if (!records.containsKey(previous) || records.containsKey(next)) {
        return;
      }
      final query = db.update(db.localConfig)..where((row) => row.configKey.equals(search.key) & row.subConfigKey.equals(previous));
      if (await query.write(LocalConfigCompanion(subConfigKey: Value(next))) != 1 ||
          await read(configKey: search, subConfigKey: next) != records[previous]) {
        throw StateError('Could not migrate the saved search');
      }
    });
  }

  Future<void> batchWrite(List<LocalConfigCompanion> localConfigs) async {
    await _db.managers.localConfig.bulkCreate(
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
    return readSnapshot(configKey: configKey, subConfigKey: subConfigKey).then((snapshot) => snapshot?.value);
  }

  Future<LocalConfigSnapshot?> readSnapshot({required ConfigEnum configKey, String subConfigKey = defaultSubConfigKey}) async {
    final db = _db;
    final row = await (db.select(db.localConfig)
          ..where((config) => config.configKey.equals(configKey.key) & config.subConfigKey.equals(subConfigKey)))
        .getSingleOrNull();
    return row == null ? null : (value: row.value, utime: row.utime);
  }

  /// Orders edits and refreshes sharing this store. Compare-and-set still protects edits made through other connections.
  Future<T> withConfigEdit<T>(ConfigEnum configKey, Future<T> Function() edit) {
    final pending = _pendingEdits[configKey] ?? Future<void>.value();
    final queued = pending.then(
      (_) => retry(
        edit,
        delayFactor: const Duration(milliseconds: 25),
        maxAttempts: 4,
        retryIf: (error) => error is SqliteException && (error.resultCode == SqlError.SQLITE_BUSY || error.resultCode == SqlError.SQLITE_LOCKED),
      ),
    );
    late final Future<void> tail;
    final result = queued.whenComplete(() {
      if (identical(_pendingEdits[configKey], tail)) {
        _pendingEdits.remove(configKey);
      }
    });
    tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _pendingEdits[configKey] = tail;
    return result;
  }

  Future<LocalConfigSnapshot?> replaceSnapshot(ConfigEnum configKey, LocalConfigSnapshot? expected, String value) async {
    final db = _db;
    final now = DateTime.now();
    final previousTime = DateTime.tryParse(expected?.utime ?? '');
    final nextTime = previousTime != null && !now.isAfter(previousTime) ? previousTime.add(const Duration(microseconds: 1)) : now;
    final utime = nextTime.toString();
    final int affected;
    if (expected == null) {
      affected = await db.customUpdate(
        'INSERT OR IGNORE INTO local_config (config_key, sub_config_key, value, utime) VALUES (?, ?, ?, ?)',
        variables: [Variable(configKey.key), const Variable(defaultSubConfigKey), Variable(value), Variable(utime)],
        updates: {db.localConfig},
        updateKind: UpdateKind.insert,
      );
    } else {
      affected = await (db.update(db.localConfig)..where((row) => _matchesSnapshot(row, configKey, expected)))
          .write(LocalConfigCompanion(value: Value(value), utime: Value(utime)));
    }
    return affected == 0 ? null : (value: value, utime: utime);
  }

  /// Restores a full configuration value within a [withConfigEdit] operation.
  Future<LocalConfigSnapshot> restoreSnapshot(
    ConfigEnum configKey,
    String value, {
    required FutureOr<void> Function() validate,
    required bool onlyIfMissing,
  }) async {
    var validated = false;
    for (var attempt = 0; attempt < 5; ++attempt) {
      final snapshot = await readSnapshot(configKey: configKey);
      if (snapshot != null && (onlyIfMissing || snapshot.value == value)) {
        return snapshot;
      }
      if (!validated) {
        await validate();
        validated = true;
      }
      final saved = await replaceSnapshot(configKey, snapshot, value);
      if (saved != null) {
        return saved;
      }
    }
    throw StateError('Configuration changed while applying a backup');
  }

  Future<bool> deleteSnapshot(ConfigEnum configKey, LocalConfigSnapshot expected) async {
    final db = _db;
    return await (db.delete(db.localConfig)..where((row) => _matchesSnapshot(row, configKey, expected))).go() != 0;
  }

  Expression<bool> _matchesSnapshot($LocalConfigTable row, ConfigEnum configKey, LocalConfigSnapshot expected) {
    return row.configKey.equals(configKey.key) &
        row.subConfigKey.equals(defaultSubConfigKey) &
        row.value.equals(expected.value) &
        row.utime.equals(expected.utime);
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
    return _db.managers.localConfig.filter((config) => config.configKey.equals(configKey.key)).get().then((value) {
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
    final delete = _db.managers.localConfig
        .filter((config) => config.configKey.equals(configKey.key) & config.subConfigKey.equals(subConfigKey))
        .delete()
        .then((value) => value > 0);
    if (configKey != ConfigEnum.readIndexRecord) {
      return _track(configKey, delete);
    }
    return delete.then((result) {
      _readIndexChanges.add({subConfigKey: null});
      return result;
    });
  }
}
