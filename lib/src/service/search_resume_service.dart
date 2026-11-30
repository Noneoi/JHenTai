import 'package:drift/drift.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../model/search_config.dart';
import '../model/search_resume_position.dart';

const searchResumeService = SearchResumeService();

class SearchResumeService {
  const SearchResumeService([this._database]);

  final AppDb? _database;
  AppDb get _db => _database ?? appDb;

  Future<void> savePosition(SearchResumePosition position) async {
    final db = _db;
    await db.into(db.localConfig).insertOnConflictUpdate(
          LocalConfigCompanion.insert(
            configKey: ConfigEnum.searchResumePosition.key,
            subConfigKey: position.id,
            value: position.encode(),
            utime: position.savedAt.microsecondsSinceEpoch.toString(),
          ),
        );
  }

  /// Removes the selected version of a position. A newer save for the same query stays available.
  Future<bool> removePosition(SearchResumePosition position) async {
    final db = _db;
    final removed = await (db.delete(db.localConfig)
          ..where(
            (row) =>
                row.configKey.equals(ConfigEnum.searchResumePosition.key) &
                row.subConfigKey.equals(position.id) &
                row.utime.equals(position.savedAt.microsecondsSinceEpoch.toString()),
          ))
        .go();
    return removed != 0;
  }

  Future<SearchResumePosition?> positionFor(SearchConfig config, {SearchResumeSite? site}) async {
    if (config.searchType != SearchType.gallery) {
      return null;
    }
    final id = SearchResumePosition.idFor(config, site ?? SearchResumeSite.current);
    final row = await (_positions()..where((row) => row.subConfigKey.equals(id))).getSingleOrNull();
    return row == null ? null : _decode(row);
  }

  Future<List<SearchResumePosition>> listPositions() => _positions().get().then(_decodeRows);

  Stream<List<SearchResumePosition>> watchPositions() => _positions().watch().map(_decodeRows);

  SimpleSelectStatement<$LocalConfigTable, LocalConfigData> _positions() {
    final db = _db;
    return db.select(db.localConfig)
      ..where((row) => row.configKey.equals(ConfigEnum.searchResumePosition.key))
      ..orderBy([(row) => OrderingTerm.desc(row.utime.cast<int>()), (row) => OrderingTerm.asc(row.subConfigKey)]);
  }

  static SearchResumePosition? _decode(LocalConfigData row) => SearchResumePosition.decode(row.value, id: row.subConfigKey, timestamp: row.utime);

  static List<SearchResumePosition> _decodeRows(List<LocalConfigData> rows) => [
        for (final row in rows)
          if (_decode(row) case final position?) position,
      ];
}
