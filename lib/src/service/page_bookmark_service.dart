import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../model/read_page_info.dart';

const pageBookmarkService = PageBookmarkService();

class PageBookmarkService {
  const PageBookmarkService([this._database]);

  final AppDb? _database;

  AppDb get _db => _database ?? appDb;

  /// Online, downloaded and archive readers share bookmarks by gallery ID.
  static int? galleryIdFor(ReadPageInfo info) {
    final int? gid = info.gid;
    return info.mode != ReadMode.local && gid != null && gid > 0 ? gid : null;
  }

  /// Returns the original, zero-based page indexes in ascending order.
  /// Stored pages outside the current reader's bounds stay available to other readers.
  Future<List<int>> getPages(int gid, {required int pageCount}) async {
    _validateGallery(gid, pageCount);
    final rows = await _selectPages(gid).get();
    return _visiblePages(rows, gid, pageCount);
  }

  /// Emits the current bookmarks and subsequent changes on the app's database connection.
  /// Read failures are reported as stream errors.
  Stream<List<int>> watchPages(int gid, {required int pageCount}) {
    _validateGallery(gid, pageCount);
    return _selectPages(gid).watch().map((rows) => _visiblePages(rows, gid, pageCount)).distinct(const ListEquality<int>().equals);
  }

  /// Each page has its own row, so a duplicate add cannot overwrite other bookmarks.
  /// Database write failures propagate to the caller.
  Future<void> addPage(int gid, int pageIndex, {required int pageCount}) async {
    _validateGallery(gid, pageCount);
    RangeError.checkValueInInterval(pageIndex, 0, pageCount - 1, 'pageIndex');
    final AppDb db = _db;
    await db.into(db.localConfig).insert(
          LocalConfigCompanion.insert(
            configKey: ConfigEnum.pageBookmark.key,
            subConfigKey: '${_pageKeyPrefix(gid)}$pageIndex',
            value: 'true',
            utime: DateTime.now().toString(),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// Removing a missing bookmark succeeds. Database write failures propagate to the caller.
  Future<void> removePage(int gid, int pageIndex, {required int pageCount}) async {
    _validateGallery(gid, pageCount);
    RangeError.checkValueInInterval(pageIndex, 0, pageCount - 1, 'pageIndex');
    final AppDb db = _db;
    final deletion = db.delete(db.localConfig)
      ..where((row) => row.configKey.equals(ConfigEnum.pageBookmark.key) & row.subConfigKey.equals('${_pageKeyPrefix(gid)}$pageIndex'));
    await deletion.go();
  }

  Selectable<LocalConfigData> _selectPages(int gid) {
    final AppDb db = _db;
    final String prefix = _pageKeyPrefix(gid);
    // ':' follows '9' in SQLite's binary text order. The range uses the composite primary key.
    return db.select(db.localConfig)
      ..where((row) => row.configKey.equals(ConfigEnum.pageBookmark.key) & row.subConfigKey.isBetweenValues('${prefix}0', '$prefix:'));
  }

  static String _pageKeyPrefix(int gid) => '$gid/';

  static List<int> _visiblePages(List<LocalConfigData> rows, int gid, int pageCount) {
    final int prefixLength = _pageKeyPrefix(gid).length;
    final List<int> pages = [];
    for (final LocalConfigData row in rows) {
      final String suffix = row.subConfigKey.substring(prefixLength);
      final int? index = int.tryParse(suffix);
      if (index != null && index >= 0 && index < pageCount && suffix == index.toString()) {
        pages.add(index);
      }
    }
    pages.sort();
    return List.unmodifiable(pages);
  }

  static void _validateGallery(int gid, int pageCount) {
    if (gid <= 0) {
      throw ArgumentError.value(gid, 'gid', 'Must be positive');
    }
    RangeError.checkNotNegative(pageCount, 'pageCount');
  }
}
