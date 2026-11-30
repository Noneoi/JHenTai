import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import '../database.dart';
import 'gallery_dao.dart';

enum GalleryDownloadBatchOutcome { skipped, completed, failed }

/// Each member belongs to the run that was actually submitted, even if its
/// gallery is later deleted or retried before the rest of the batch finishes.
class GalleryDownloadBatchDao {
  static Future<void> openRegistration(AppDb db, String batchId) =>
      db.customStatement('INSERT INTO gallery_download_batch_registration (batch_id) VALUES (?)', [batchId]);

  static Future<void> sealRegistration(AppDb db, String batchId) =>
      db.customStatement('DELETE FROM gallery_download_batch_registration WHERE batch_id = ?', [batchId]);

  static Future<List<String>> openRegistrations(AppDb db) =>
      db.customSelect('SELECT batch_id FROM gallery_download_batch_registration').map((row) => row.read<String>('batch_id')).get();

  static Future<Set<String>> readyBatchIds(AppDb db) async {
    final rows = await db.customSelect('''
      SELECT batch_id FROM gallery_download_batch_member AS member
      GROUP BY batch_id
      HAVING count(outcome) = count(*) AND NOT EXISTS (
        SELECT 1 FROM gallery_download_batch_registration WHERE batch_id = member.batch_id
      )
    ''').get();
    return {for (final row in rows) row.read<String>('batch_id')};
  }

  static Future<void> addMembers(AppDb db, String batchId, Iterable<GalleryDownloadRun> runs) async {
    for (final chunk in runs.toList().slices(300)) {
      final tuples = List.filled(chunk.length, '(?, ?, ?)').join(', ');
      await db.customStatement(
        'INSERT INTO gallery_download_batch_member (task_id, attempt, batch_id) VALUES $tuples',
        [
          for (final run in chunk) ...[run.taskId, run.attempt, batchId]
        ],
      );
    }
  }

  static Future<Map<GalleryDownloadRun, String>> settleMembers(
    AppDb db,
    Iterable<GalleryDownloadRun> runs,
    GalleryDownloadBatchOutcome outcome,
  ) async {
    final settled = <GalleryDownloadRun, String>{};
    for (final chunk in runs.toList().slices(400)) {
      final tuples = List.filled(chunk.length, '(?, ?)').join(', ');
      final rows = await db.customWriteReturning('''
        UPDATE gallery_download_batch_member SET outcome = ?
        WHERE outcome IS NULL AND (task_id, attempt) IN (VALUES $tuples)
        RETURNING task_id, attempt, batch_id
      ''', variables: [
        Variable<int>(outcome.index),
        for (final run in chunk) ...[Variable<String>(run.taskId), Variable<int>(run.attempt)],
      ]);
      for (final row in rows) {
        settled[(taskId: row.read<String>('task_id'), attempt: row.read<int>('attempt'))] = row.read<String>('batch_id');
      }
    }
    return settled;
  }

  /// Atomically consume a sealed batch once all of its members have settled.
  static Future<({int completed, int failed})> takeReadySummary(AppDb db, String batchId) async {
    final rows = await db.customWriteReturning('''
      DELETE FROM gallery_download_batch_member
      WHERE batch_id = ? AND NOT EXISTS (
        SELECT 1 FROM gallery_download_batch_member WHERE batch_id = ? AND outcome IS NULL
      ) AND NOT EXISTS (
        SELECT 1 FROM gallery_download_batch_registration WHERE batch_id = ?
      )
      RETURNING outcome
    ''', variables: [Variable<String>(batchId), Variable<String>(batchId), Variable<String>(batchId)]);
    int completed = 0;
    int failed = 0;
    for (final row in rows) {
      final outcome = row.read<int>('outcome');
      if (outcome == GalleryDownloadBatchOutcome.completed.index) {
        completed++;
      } else if (outcome == GalleryDownloadBatchOutcome.failed.index) {
        failed++;
      }
    }
    return (completed: completed, failed: failed);
  }
}
