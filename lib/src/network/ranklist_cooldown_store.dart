import 'package:drift/drift.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../service/local_config_service.dart';
import '../setting/ranklist_setting.dart';

/// The last unacknowledged ranking cooldown on this installation.
class RanklistCooldownStore {
  const RanklistCooldownStore([this._database]);

  static const _key = ConfigEnum.ranklistCooldown;
  static const _subKey = LocalConfigService.defaultSubConfigKey;
  static const _maxMicros = RanklistSetting.maxMilliseconds * Duration.microsecondsPerMillisecond;
  final AppDb? _database;
  AppDb get _db => _database ?? appDb;

  Future<DateTime?> read() async {
    final db = _db;
    final row = await (db.select(db.localConfig)..where((row) => row.configKey.equals(_key.key) & row.subConfigKey.equals(_subKey))).getSingleOrNull();
    final value = row?.value ?? '';
    final micros = int.tryParse(value, radix: 10);
    if (micros == null || value != micros.toString() || micros < -_maxMicros || micros > _maxMicros) {
      return null;
    }
    return DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true);
  }

  /// A single SQLite statement keeps a stale writer from shortening the deadline.
  Future<void> extend(DateTime until) => _db.customStatement(
        '''
        INSERT INTO local_config (config_key, sub_config_key, value, utime) VALUES (?, ?, ?, ?)
        ON CONFLICT (config_key, sub_config_key) DO UPDATE SET value = excluded.value, utime = excluded.utime
        WHERE CAST(local_config.value AS INTEGER) < CAST(excluded.value AS INTEGER)
           OR CAST(CAST(local_config.value AS INTEGER) AS TEXT) != local_config.value
           OR CAST(local_config.value AS INTEGER) NOT BETWEEN ? AND ?
        ''',
        [_key.key, _subKey, until.microsecondsSinceEpoch.toString(), DateTime.now().toUtc().toIso8601String(), -_maxMicros, _maxMicros],
      );

  Future<void> acknowledge(DateTime until) async {
    final db = _db;
    await (db.delete(db.localConfig)
          ..where((row) => row.configKey.equals(_key.key) & row.subConfigKey.equals(_subKey) & row.value.equals(until.microsecondsSinceEpoch.toString())))
        .go();
  }
}
