part of 'gallery_download_service.dart';

extension on GalleryDownloadService {
  String? _newNotificationBatch(int count) => io.Platform.isMacOS && count > 1 ? const Uuid().v4() : null;

  Future<Map<GalleryDownloadRun, String>> _settleNotificationMembers(
    Iterable<GalleryDownloadRun> runs,
    GalleryDownloadBatchOutcome outcome,
  ) async {
    if (!io.Platform.isMacOS) {
      return {};
    }
    return GalleryDownloadBatchDao.settleMembers(appDb, runs, outcome);
  }

  void _publishGalleryTerminal(int gid, GalleryDownloadRun run, GalleryDownloadTerminalResult result, String? batchId) {
    if (_downloadClosed) {
      return;
    }
    _terminalEvents.add((gid: gid, taskId: run.taskId, attempt: run.attempt, result: result));
    if (io.Platform.isMacOS && batchId == null) {
      _notificationSummaries.add((
        id: 'gallery-${run.taskId}-${run.attempt}',
        completed: result == GalleryDownloadTerminalResult.completed ? 1 : 0,
        failed: result == GalleryDownloadTerminalResult.failed ? 1 : 0,
      ));
    }
  }

  Future<void> _publishReadyNotificationBatches(Set<String> ids) async {
    for (final id in ids) {
      if (_enqueuingNotificationBatches.contains(id)) {
        continue;
      }
      try {
        final counts = await GalleryDownloadBatchDao.takeReadySummary(appDb, id);
        if (!_downloadClosed && (counts.completed > 0 || counts.failed > 0)) {
          _notificationSummaries.add((id: 'batch-$id', completed: counts.completed, failed: counts.failed));
        }
      } catch (error, stack) {
        log.error('Could not take the gallery download summary', error, stack);
      }
    }
  }
}
