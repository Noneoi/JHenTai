import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

import 'image_page_scope.dart';

typedef DioCacheSnapshot = ({DioCacheData data, int rowId, int generation});

// Register before the first database await. Each operation has its own
// lifetime, including overlapping reads of one URL on either side of a clear.
// Only pending addresses are retained, never clients, callbacks or responses.
final class ImagePageRead {
  ImagePageRead(this._url) {
    _active.add(this);
  }

  static final _active = <ImagePageRead>{};
  final String _url;

  bool get cleared => !_active.contains(this);

  void close() => _active.remove(this);
}

class DioCacheDao {
  // SQLite can reuse the highest rowid after a deletion. Skip pending
  // maintenance across a clear, even when the key and expiry are identical.
  static int _generation = 0;
  static const imagePagePrefix = 'ehp1.';

  // No owner row means the caller lost the lease. An owner with an empty
  // page is a normal miss and can be filled by this client.
  static Future<({DioCacheSnapshot? entry})?> readOwned(ImagePageLease lease, String key) async {
    final db = lease.database;
    final generation = _generation;
    final row = await db.customSelect('''
      SELECT page.*, page.rowid AS page_rowid FROM (${ImagePageLease.ownerSql}) AS owner
      LEFT JOIN main.dio_cache AS page ON page.cacheKey = ?
    ''', variables: [lease.binding, Variable(key)]).getSingleOrNull();
    if (row == null) {
      return null;
    }
    final id = row.readNullable<int>('page_rowid');
    return (entry: id == null ? null : (data: db.dioCache.map(row.data), rowId: id, generation: generation));
  }

  // A cache hit can spend time in an isolate. Check the lease and row
  // together when a guarded renewal did not already prove both. A clear
  // can recycle rowids, so compare the body too in that uncommon case.
  static Future<({bool present})?> confirmOwned(ImagePageLease lease, DioCacheSnapshot entry) async {
    final compareContent = entry.generation != _generation;
    final row = await lease.database.customSelect('''
      SELECT page.rowid AS page_rowid FROM (${ImagePageLease.ownerSql}) AS owner
      LEFT JOIN main.dio_cache AS page ON page.rowid = ? AND page.cacheKey = ?
        ${compareContent ? 'AND page.content = ?' : ''}
    ''', variables: [
      lease.binding, Variable(entry.rowId), Variable(entry.data.cacheKey),
      if (compareContent) Variable(entry.data.content),
    ]).getSingleOrNull();
    return row == null ? null : (present: row.readNullable<int>('page_rowid') != null);
  }

  static Future<bool> saveOwned(ImagePageLease lease, DioCacheData data) async {
    final db = lease.database;
    final changed = await db.customUpdate('''
      INSERT OR REPLACE INTO main.dio_cache (cacheKey, url, expireDate, content, headers)
      SELECT ?, ?, ?, ?, ? WHERE EXISTS (${ImagePageLease.ownerSql})
    ''', variables: [
      Variable(data.cacheKey), Variable(data.url), Variable(data.expireDate),
      Variable(data.content), Variable(data.headers), lease.binding,
    ], updates: {db.dioCache}, updateKind: UpdateKind.insert);
    return changed == 1;
  }

  static Future<DioCacheData?> selectByCacheKey(String cacheKey) {
    return (appDb.select(appDb.dioCache)..where((tbl) => tbl.cacheKey.equals(cacheKey))).getSingleOrNull();
  }

  static Future<int> insertCache(DioCacheData data) {
    return appDb.into(appDb.dioCache).insert(data);
  }

  static Future<DioCacheSnapshot?> readSnapshot(String cacheKey) {
    final generation = _generation;
    final table = appDb.dioCache;
    final rowId = table.rowId;
    final query = appDb.select(table).addColumns([rowId])..where(table.cacheKey.equals(cacheKey));
    return query.map((row) => (data: row.readTable(table), rowId: row.read(rowId)!, generation: generation)).getSingleOrNull();
  }

  static Future<int> upsertCache(DioCacheData data) {
    // A new response needs its own rowid even when both expiries round to the same second.
    return appDb.into(appDb.dioCache).insert(data, mode: InsertMode.insertOrReplace);
  }

  static Expression<bool> _matches(DioCacheSnapshot entry, [ImagePageLease? lease]) {
    final table = (lease?.database ?? appDb).dioCache;
    final match = table.rowId.equals(entry.rowId) &
        table.cacheKey.equals(entry.data.cacheKey) &
        table.url.equals(entry.data.url) &
        table.expireDate.equals(entry.data.expireDate);
    return lease == null ? match : match & lease.guard;
  }

  static Future<int> renew(DioCacheSnapshot entry, DateTime expiresAt, {ImagePageLease? lease}) {
    // Drift persists these dates as whole seconds.
    if (entry.generation != _generation || entry.data.expireDate.millisecondsSinceEpoch ~/ 1000 == expiresAt.millisecondsSinceEpoch ~/ 1000) {
      return Future.value(0);
    }
    final db = lease?.database ?? appDb;
    return (db.update(db.dioCache)..where((_) => _matches(entry, lease))).write(DioCacheCompanion(expireDate: Value(expiresAt)));
  }

  static Future<int> deleteOwned(ImagePageLease lease, DioCacheSnapshot entry) {
    if (entry.generation != _generation) {
      return Future.value(0);
    }
    final db = lease.database;
    _generation++;
    return (db.delete(db.dioCache)..where((_) => _matches(entry, lease))).go();
  }

  static Future<int> deleteExpired(DioCacheSnapshot entry) {
    return entry.generation == _generation ? _delete(_matches(entry), clear: false) : Future.value(0);
  }

  static Future<int> _delete(Expression<bool>? filter, {bool clear = true, String? url, String? prefix}) {
    if (clear) {
      if (prefix != null) {
        ImagePageRead._active.removeWhere((read) => read._url.startsWith(prefix));
      } else if (url == null) {
        ImagePageRead._active.clear();
      } else {
        ImagePageRead._active.removeWhere((read) => read._url == url);
      }
    }
    _generation++;
    final statement = appDb.delete(appDb.dioCache);
    if (filter != null) {
      statement.where((_) => filter);
    }
    return statement.go();
  }

  // The regular cache passes the exact URL used to generate its key. A
  // bare key or an owned key has no proven target. Invalidate all in-flight reads.
  static Future<int> deleteByCacheKey(String cacheKey, {String? url}) =>
      _delete(appDb.dioCache.cacheKey.equals(cacheKey), url: cacheKey.startsWith(imagePagePrefix) ? null : url);

  static Future<int> deleteCacheByDate(DateTime date) => _delete(appDb.dioCache.expireDate.isSmallerThanValue(date), clear: false);

  static Future<int> deleteImagePage(String url) => _delete(appDb.dioCache.url.equals(url), url: url);

  // Match the same literal prefix in SQLite and in the pending readers.
  // Paths can contain SQL LIKE wildcards, including percent escapes.
  static Future<int> deleteCacheWithUrlPrefix(String prefix) =>
      _delete(appDb.dioCache.url.substr(1, prefix.runes.length).equals(prefix), prefix: prefix);

  static Future<int> deleteAllCache() => _delete(null);
}
