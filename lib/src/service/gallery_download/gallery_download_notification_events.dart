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

  Future<void> _recoverNotificationBatches(AppDb db) async {
    try {
      for (final id in await GalleryDownloadBatchDao.openRegistrations(db)) {
        await _GalleryNotificationRegistration.recoverIfAbandoned(db, id);
      }
      await _publishReadyNotificationBatches(await GalleryDownloadBatchDao.readyBatchIds(db), database: db);
    } catch (error, stack) {
      log.error('Could not recover gallery download batches', error, stack);
    }
  }

  Future<void> _publishReadyNotificationBatches(Set<String> ids, {AppDb? database}) async {
    final db = database ?? appDb;
    for (final id in ids) {
      if (_downloadClosed) {
        return;
      }
      try {
        final counts = await _retryGalleryQueueWrite(() => GalleryDownloadBatchDao.takeReadySummary(db, id));
        if (!_downloadClosed && (counts.completed > 0 || counts.failed > 0)) {
          _notificationSummaries.add((id: 'batch-$id', completed: counts.completed, failed: counts.failed));
        }
      } catch (error, stack) {
        log.error('Could not take the gallery download summary', error, stack);
      }
    }
  }
}

/// SQLite protects membership and consumption. The directory lock identifies
/// a live registrar across connections and is released by macOS on exit.
class _GalleryNotificationRegistration {
  static final _posix = _Darwin();
  static const _lockMode = _Darwin.lockExclusive | _Darwin.lockNonblocking;

  final AppDb db;
  final String id;
  final io.Directory _directory;
  final int _fd;

  _GalleryNotificationRegistration._(this.db, this.id, this._directory, this._fd);

  static io.Directory _lockDirectory(String id) => io.Directory(path.join(pathService.getVisibleDir().path, '.gallery-download-batch-$id'));

  static int _openDirectory(io.Directory directory) =>
      using((arena) => _posix.open(directory.path.toNativeUtf8(allocator: arena), _Darwin.openDirectory));

  static Future<_GalleryNotificationRegistration> open(AppDb db, String id) async {
    final directory = _lockDirectory(id);
    final created = using((arena) => _posix.mkdirAt(_Darwin.currentDirectory, directory.path.toNativeUtf8(allocator: arena), 0x1c0));
    if (created != 0) {
      throw io.FileSystemException('Could not create the download batch lock', directory.path, io.OSError('', _posix.errno));
    }
    int fd = -1;
    try {
      fd = _openDirectory(directory);
      if (fd < 0 || _posix.flock(fd, _lockMode) != 0) {
        throw io.FileSystemException('Could not acquire the download batch lock', directory.path, io.OSError('', _posix.errno));
      }
      // Recovery must be able to observe the lock as soon as the row is visible.
      await _retryGalleryQueueWrite(() => GalleryDownloadBatchDao.openRegistration(db, id));
      return _GalleryNotificationRegistration._(db, id, directory, fd);
    } catch (_) {
      if (fd >= 0) {
        _posix.close(fd);
      }
      _removeDirectory(directory);
      rethrow;
    }
  }

  Future<void> seal() async {
    try {
      await _retryGalleryQueueWrite(() => GalleryDownloadBatchDao.sealRegistration(db, id));
    } catch (error, stack) {
      log.error('Could not seal the gallery download batch', error, stack);
    } finally {
      _posix.close(_fd);
      _removeDirectory(_directory);
    }
  }

  static Future<void> recoverIfAbandoned(AppDb db, String id) async {
    if (!Uuid.isValidUUID(fromString: id)) {
      return;
    }
    final directory = _lockDirectory(id);
    final fd = _openDirectory(directory);
    if (fd < 0 && _posix.errno != _Darwin.noEntry) {
      return;
    }
    if (fd >= 0) {
      try {
        if (_posix.flock(fd, _lockMode) != 0) {
          return;
        }
      } finally {
        _posix.close(fd);
      }
    }
    // The ID belongs to one selection and is never registered again.
    await _retryGalleryQueueWrite(() => GalleryDownloadBatchDao.sealRegistration(db, id));
    _removeDirectory(directory);
  }

  static void _removeDirectory(io.Directory directory) {
    try {
      directory.deleteSync();
    } on io.FileSystemException catch (error) {
      if (error.osError?.errorCode != _Darwin.noEntry) {
        log.error('Could not remove the gallery download batch lock', error);
      }
    }
  }
}
