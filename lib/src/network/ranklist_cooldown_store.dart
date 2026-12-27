import 'package:drift/drift.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../service/local_config_service.dart';
import '../setting/ranklist_setting.dart';

typedef CooldownSnapshot = ({DateTime? network, String? revision, DateTime? site});

/// Unacknowledged site cooldowns on this installation.
class RanklistCooldownStore {
  const RanklistCooldownStore([this._database, this._key = ConfigEnum.ranklistCooldown]);

  final ConfigEnum _key;
  // Keep IP warnings in the legacy slot. Every other slot, including a
  // provisional response without a body, is protected against network rechecks.
  static const _subKey = LocalConfigService.defaultSubConfigKey;
  static const _maxMicros = RanklistSetting.maxMilliseconds * Duration.microsecondsPerMillisecond;
  final AppDb? _database;
  AppDb get _db => _database ?? appDb;

  Future<DateTime?> read() async => _latest(await snapshot());

  DateTime? _latest(CooldownSnapshot saved) {
    final site = saved.site;
    return site == null || saved.network?.isAfter(site) == true ? saved.network : site;
  }

  Future<CooldownSnapshot> snapshot() async {
    final db = _db;
    final rows = await (db.select(db.localConfig)..where((row) => row.configKey.equals(_key.key))).get();
    DateTime? network;
    String? revision;
    DateTime? site;
    for (final row in rows) {
      final micros = int.tryParse(row.value, radix: 10);
      if (micros == null || row.value != micros.toString() || micros < -_maxMicros || micros > _maxMicros) {
        continue;
      }
      final until = DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true);
      if (_key == ConfigEnum.ranklistCooldown && row.subConfigKey == _subKey) {
        network = until;
        revision = row.utime;
      } else if (site == null || until.isAfter(site)) {
        site = until;
      }
    }
    return (network: network, revision: revision, site: site);
  }

  /// Refresh the revision even for a shorter warning so a concurrent successful
  /// check cannot acknowledge a response it never saw.
  Future<void> extend(DateTime until, {String? provisionalId, bool siteLimit = false}) => _db.customStatement(
        '''
        INSERT INTO local_config (config_key, sub_config_key, value, utime) VALUES (?, ?, ?, ?)
        ON CONFLICT (config_key, sub_config_key) DO UPDATE SET utime = excluded.utime,
          value = CASE WHEN CAST(local_config.value AS INTEGER) > CAST(excluded.value AS INTEGER)
            AND CAST(CAST(local_config.value AS INTEGER) AS TEXT) = local_config.value
            AND CAST(local_config.value AS INTEGER) BETWEEN ? AND ?
          THEN local_config.value ELSE excluded.value END
        ''',
        [
          _key.key,
          provisionalId ?? (siteLimit && _key == ConfigEnum.ranklistCooldown ? 'site' : _subKey),
          until.microsecondsSinceEpoch.toString(),
          DateTime.now().toUtc().toIso8601String(),
          -_maxMicros,
          _maxMicros,
        ],
      );

  Future<DateTime?> resolveProvisional(String id, DateTime until) async => _latest(await resolveProvisionalSnapshot(id, until));

  /// Commit the site deadline and remove only the fallback belonging to that response.
  Future<CooldownSnapshot> resolveProvisionalSnapshot(String id, DateTime until) => _db.transaction(() async {
        await extend(until, siteLimit: true);
        final db = _db;
        await (db.delete(db.localConfig)..where((row) => row.configKey.equals(_key.key) & row.subConfigKey.equals(id))).go();
        return snapshot();
      });

  Future<void> acknowledgeRecheck(CooldownSnapshot before, void Function() checkActive) => _db.transaction(() async {
        if (_key != ConfigEnum.ranklistCooldown || await snapshot() != before) {
          throw StateError('Ranklist cooldown changed during recheck');
        }
        final db = _db;
        await (db.delete(db.localConfig)..where((row) => row.configKey.equals(_key.key) & row.subConfigKey.equals(_subKey))).go();
        if (before.site case final expired?) {
          await acknowledge(expired);
        }
        checkActive(); // Roll back if cancelled while SQLite was busy.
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
