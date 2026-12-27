import 'package:drift/drift.dart';

import '../../model/gallery_url.dart';
import '../database.dart';

typedef DownloadTagKey = ({int gid, String token});
typedef DownloadTagTarget = ({
  DownloadTagKey key,
  String url,
  String insertTime,
  String? refreshedAt,
  String? taskId,
  bool? original,
});

class DownloadTagDao {
  /// Read both queues at one point in time. The first occurrence of a shared
  /// key gives it the earlier of the two refresh times.
  static Future<Map<DownloadTagKey, List<DownloadTagTarget>>> snapshot(AppDb db) async {
    final rows = await db.customSelect('''
      SELECT g.gid AS gid, g.token, g.gallery_url, g.insert_time, g.tag_refresh_time, q.task_id, NULL AS is_original
      FROM gallery_downloaded_v2 AS g JOIN gallery_queue_identity AS q USING (gid)
      UNION ALL
      SELECT gid, token, gallery_url, insert_time, tag_refresh_time, NULL, is_original FROM archive_downloaded_v2
      ORDER BY tag_refresh_time, gid
    ''').get();
    final targets = <DownloadTagKey, List<DownloadTagTarget>>{};
    for (final row in rows) {
      final url = row.read<String>('gallery_url');
      final gallery = GalleryUrl.tryParseAddress(url);
      final key = (gid: row.read<int>('gid'), token: row.read<String>('token'));
      if (gallery == null || gallery.gid != key.gid || gallery.token != key.token) {
        continue;
      }
      targets.putIfAbsent(key, () => []).add((
        key: key,
        url: url,
        insertTime: row.read<String>('insert_time'),
        refreshedAt: row.readNullable<String>('tag_refresh_time'),
        taskId: row.readNullable<String>('task_id'),
        original: row.readNullable<bool>('is_original'),
      ));
    }
    return targets;
  }

  /// One conditional write per table and batch. A newer detail-page update
  /// wins, even if the original refresh time was null.
  static Future<Set<int>> update(AppDb db, List<DownloadTagTarget> rows, Map<int, String> tags, String refreshedAt) async {
    final archive = rows.first.taskId == null;
    assert(rows.every((row) => (row.taskId == null) == archive));
    final TableInfo table;
    final String identity;
    if (archive) {
      table = db.archiveDownloaded;
      identity = 'd.is_original = r.original';
    } else {
      table = db.galleryDownloaded;
      identity = 'EXISTS (SELECT 1 FROM gallery_queue_identity q WHERE q.gid = d.gid AND q.task_id = r.task_id)';
    }
    final values = List.filled(rows.length, '(?, ?, ?, ?, ?, ?, ?, ?)').join(', ');
    final updated = await db.customWriteReturning('''
      WITH incoming(id, token, url, inserted, previous, task_id, original, tags) AS (VALUES $values)
      UPDATE ${table.actualTableName} AS d SET tags = r.tags, tag_refresh_time = ?
      FROM incoming AS r
      WHERE d.gid = r.id AND d.token = r.token AND d.gallery_url = r.url AND d.insert_time = r.inserted
        AND d.tag_refresh_time IS r.previous AND $identity
      RETURNING gid
    ''', variables: [
      for (final row in rows) ...[
        Variable<int>(row.key.gid),
        Variable<String>(row.key.token),
        Variable<String>(row.url),
        Variable<String>(row.insertTime),
        Variable<String>(row.refreshedAt),
        Variable<String>(row.taskId),
        Variable<bool>(row.original),
        Variable<String>(tags[row.key.gid]!),
      ],
      Variable<String>(refreshedAt),
    ], updates: {table});
    return {for (final row in updated) row.read<int>('gid')};
  }
}
