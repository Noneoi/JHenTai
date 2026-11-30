import 'package:drift/drift.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../service/local_config_service.dart';
import '../setting/ranklist_setting.dart';

/// Unacknowledged site cooldowns on this installation.
class RanklistCooldownStore {
  const RanklistCooldownStore([this._database, this._key = ConfigEnum.ranklistCooldown]);

  final ConfigEnum _key;
  static const _subKey = LocalConfigService.defaultSubConfigKey;
  static const _maxMicros = RanklistSetting.maxMilliseconds * Duration.microsecondsPerMillisecond;
  final AppDb? _database;
  AppDb get _db => _database ?? appDb;

  Future<DateTime?> read() async {
    final db = _db;
    final rows = await (db.select(db.localConfig)..where((row) => row.configKey.equals(_key.key))).get();
    int? latest;
    for (final row in rows) {
      final micros = int.tryParse(row.value, radix: 10);
      if (micros != null && row.value == micros.toString() && micros >= -_maxMicros && micros <= _maxMicros && (latest == null || micros > latest)) {
        latest = micros;
      }
    }
    return latest == null ? null : DateTime.fromMicrosecondsSinceEpoch(latest, isUtc: true);
  }

  /// A single SQLite statement keeps a stale writer from shortening the deadline.
  Future<void> extend(DateTime until, {String? provisionalId}) => _db.customStatement(
        '''
        INSERT INTO local_config (config_key, sub_config_key, value, utime) VALUES (?, ?, ?, ?)
        ON CONFLICT (config_key, sub_config_key) DO UPDATE SET value = excluded.value, utime = excluded.utime
        WHERE CAST(local_config.value AS INTEGER) < CAST(excluded.value AS INTEGER)
           OR CAST(CAST(local_config.value AS INTEGER) AS TEXT) != local_config.value
           OR CAST(local_config.value AS INTEGER) NOT BETWEEN ? AND ?
        ''',
        [_key.key, provisionalId ?? _subKey, until.microsecondsSinceEpoch.toString(), DateTime.now().toUtc().toIso8601String(), -_maxMicros, _maxMicros],
      );

  /// Commit the site deadline and remove only the fallback belonging to that response.
  Future<DateTime?> resolveProvisional(String id, DateTime until) => _db.transaction(() async {
        await extend(until);
        final db = _db;
        await (db.delete(db.localConfig)..where((row) => row.configKey.equals(_key.key) & row.subConfigKey.equals(id))).go();
        return read();
      });

  Future<void> acknowledge(DateTime until) => _db.customStatement(
        '''
        DELETE FROM local_config WHERE config_key = ?
          AND CAST(value AS INTEGER) BETWEEN ? AND ?
          AND CAST(CAST(value AS INTEGER) AS TEXT) = value
        ''',
        [_key.key, -_maxMicros, until.microsecondsSinceEpoch],
      );
}
