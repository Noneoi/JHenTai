import 'dart:async';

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
    final rows = await _selectPages(_db, gid).get();
    return _visiblePages(rows, gid, pageCount);
  }

  /// Emits the current bookmarks and follows changes on this database connection.
  /// Committed changes from other connections to the same file are picked up on
  /// the next successful check. A read failure ends the subscription with an error.
  Stream<List<int>> watchPages(int gid, {required int pageCount}) {
    _validateGallery(gid, pageCount);
    final db = _db;
    return Stream<List<int>>.multi((listener) {
      late final StreamSubscription<Never> externalChanges;
      late final StreamSubscription<List<int>> pages;

      Future<void> cancel() async {
        await Future.wait([externalChanges.cancel(), pages.cancel()]);
      }

      void finish() {
        unawaited(cancel());
        unawaited(listener.close());
      }

      void fail(Object error, StackTrace stackTrace) {
        listener.addError(error, stackTrace);
        finish();
      }

      externalChanges = _BookmarkVersionMonitor.forDatabase(db).status.listen(null, onError: fail, onDone: finish);
      pages = _selectPages(db, gid)
          .watch()
          .map((rows) => _visiblePages(rows, gid, pageCount))
          .distinct(const ListEquality<int>().equals)
          .listen(listener.add, onError: fail, onDone: finish);
      listener
        ..onCancel = cancel
        ..onPause = pages.pause
        ..onResume = pages.resume;
    }, isBroadcast: true);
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

  static Selectable<LocalConfigData> _selectPages(AppDb db, int gid) {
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

/// Shares one SQLite version check across all bookmark listeners on one connection.
class _BookmarkVersionMonitor {
  _BookmarkVersionMonitor(this._db);

  static final _monitors = Expando<_BookmarkVersionMonitor>();
  static const _interval = Duration(milliseconds: 500);

  static _BookmarkVersionMonitor forDatabase(AppDb db) => _monitors[db] ??= _BookmarkVersionMonitor(db);

  final AppDb _db;
  late final _status = StreamController<Never>.broadcast(onListen: _start, onCancel: _stop);
  Timer? _timer;
  StreamSubscription<Set<TableUpdate>>? _databaseUpdates;
  int? _version;
  bool _checking = false;

  Stream<Never> get status => _status.stream;

  void _start() {
    // This subscription stays unpaused so closing Drift stops the timer even if
    // every reader's bookmark stream is paused.
    _databaseUpdates = _db.tableUpdates(TableUpdateQuery.onTable(_db.localConfig)).listen(null, onDone: _close);
    final timer = _timer = Timer.periodic(_interval, (timer) => unawaited(_check(timer)));
    unawaited(_check(timer));
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    unawaited(_databaseUpdates?.cancel());
    _databaseUpdates = null;
  }

  void _close() {
    _stop();
    unawaited(_status.close());
  }

  Future<void> _check(Timer timer) async {
    if (_checking) {
      return;
    }
    _checking = true;
    try {
      final row = await _db.customSelect('PRAGMA main.data_version').getSingle();
      if (_timer != timer) {
        return;
      }
      final version = row.read<int>('data_version');
      if (version != _version) {
        _version = version;
        // Also invalidate once after the first check in case a commit landed
        // between the initial bookmark read and the version snapshot.
        _db.markTablesUpdated([_db.localConfig]);
      }
    } catch (error, stackTrace) {
      if (_timer == timer) {
        _monitors[_db] = null;
        _status.addError(error, stackTrace);
        _close();
      }
    } finally {
      _checking = false;
    }
  }
}
