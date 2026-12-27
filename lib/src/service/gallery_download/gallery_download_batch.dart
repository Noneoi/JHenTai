part of 'gallery_download_service.dart';

/// Capture the task shown when the user starts a batch action.
class GalleryBatchTarget {
  final GalleryDownloadInfo gallery;
  final int _localRevision;
  final int _databaseRevision;

  GalleryBatchTarget(this.gallery)
      : _localRevision = gallery.queueRevision,
        _databaseRevision = gallery._databaseScopeRevision;

  bool get isUnchanged => gallery.queueRevision == _localRevision;

  bool _matches(GalleryQueueEntry? entry) {
    final row = entry?.gallery;
    return row != null &&
        entry!.taskId == gallery._databaseTaskId &&
        row.groupName == gallery.group &&
        row.downloadStatusIndex == gallery.downloadProgress.downloadStatus.index &&
        row.galleryUrl == gallery.galleryUrl &&
        row.oldVersionGalleryUrl == gallery.oldVersionGalleryUrl &&
        row.insertTime == gallery.insertTime &&
        row.token == gallery.token &&
        row.pageCount == gallery.pageCount &&
        row.downloadOriginalImage == gallery.downloadOriginalImage &&
        row.sanitizedTitle == gallery.sanitizedTitle;
  }
}

/// A directory can be replaced at the same path without touching SQLite.
/// Keep an immutable fingerprint, including the case where it was absent.
class GalleryBatchDiskScope {
  final String _root;
  final int _pathRevision;
  final _DownloadIdentity _rootIdentity;
  final Map<int, ({String path, _DownloadIdentity identity})> _directories;

  GalleryBatchDiskScope._(this._root, this._pathRevision, this._rootIdentity, this._directories);

  static GalleryBatchDiskScope? capture(String root, int pathRevision, List<GalleryBatchTarget> targets) =>
      _capture(root, pathRevision, targets);

  static GalleryBatchDiskScope? _capture(String root, int pathRevision, List<GalleryBatchTarget> targets, {String? subdirectory}) {
    try {
      final normalizedRoot = path.normalize(root);
      if (io.Platform.isMacOS) {
        _requireMountedDownloadVolume(normalizedRoot);
      }
      final rootIdentity = _readDownloadEntry(normalizedRoot, followLink: true);
      final directories = <int, ({String path, _DownloadIdentity identity})>{};
      for (final target in targets) {
        final gallery = target.gallery;
        final original = path.normalize(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery.toGalleryDownloadedData()));
        if (path.dirname(original) != normalizedRoot || !path.basename(original).startsWith('${gallery.gid} - ')) {
          return null;
        }
        final selected = subdirectory == null ? original : path.join(original, subdirectory);
        directories[gallery.gid] = (path: selected, identity: _readDownloadEntry(selected));
      }
      return GalleryBatchDiskScope._(normalizedRoot, pathRevision, rootIdentity, directories);
    } on _RepairDiskFailure {
      return null;
    } on io.FileSystemException {
      return null;
    }
  }

  bool get _rootIsCurrent => _matchesDownloadEntry(_root, _rootIdentity, followLink: true);

  bool get _isCurrent => _rootIsCurrent && _directories.values.every((entry) => _matchesDownloadEntry(entry.path, entry.identity));
}

typedef _DownloadIdentity = ({io.FileSystemEntityType type, _RepairFileId? file});

_DownloadIdentity _readDownloadEntry(String filePath, {bool followLink = false}) {
  final type = io.FileSystemEntity.typeSync(filePath, followLinks: followLink);
  if (io.Platform.isMacOS && type == io.FileSystemEntityType.file) {
    final file = _repairPosix.fileAt(_Darwin.currentDirectory, filePath, regular: true);
    if (file == null) {
      throw const _RepairDiskFailure('download file disappeared');
    }
    return (type: type, file: file.id);
  }
  if (!io.Platform.isMacOS || type != io.FileSystemEntityType.directory) {
    return (type: type, file: null);
  }
  final directory = _RepairDirectory.open(followLink ? io.Directory(filePath).resolveSymbolicLinksSync() : filePath);
  try {
    return (type: type, file: directory.id.file);
  } finally {
    directory.close();
  }
}

bool _matchesDownloadEntry(String filePath, _DownloadIdentity expected, {bool followLink = false}) {
  try {
    // A no-follow stat checks type and identity together. Opening a second
    // directory descriptor here would only repeat the capture done at staging.
    if (!followLink && expected.file != null && io.Platform.isMacOS) {
      return DarwinFile.stamp(filePath, directory: expected.type == io.FileSystemEntityType.directory).id == expected.file;
    }
    return _readDownloadEntry(filePath, followLink: followLink) == expected;
  } on _RepairDiskFailure {
    return false;
  } on io.FileSystemException {
    return false;
  }
}

extension GalleryDownloadBatches on GalleryDownloadService {
  int get downloadPathRevision => _repair._pathRevision;

  Future<bool> applyGalleryBatch(
    GalleryBatchAction action,
    List<GalleryBatchTarget> targets, {
    required GalleryBatchDiskScope? diskScope,
    required bool hasUpdatingDependent,
    required bool Function() selectionIsCurrent,
    required void Function() onCommitted,
    GalleryReadStatus? readStatusFilter,
    String? newGroup,
  }) async {
    final gids = [for (final target in targets) target.gallery.gid];
    if (targets.isEmpty ||
        targets.any((target) =>
            _queueControlMutations.containsKey(target.gallery.gid) ||
            !identical(_findGalleryByGid(target.gallery.gid), target.gallery) ||
            !target.isUnchanged ||
            !action.accepts(target.gallery))) {
      return false;
    }
    if (action == GalleryBatchAction.changeGroup && (newGroup == null || newGroup.isEmpty || targets.any((target) => target.gallery.group == newGroup))) {
      return false;
    }
    if (action.removesFiles && diskScope == null) {
      return false;
    }

    final db = appDb;
    final staging = diskScope == null ? null : _GalleryRemovalStaging(diskScope);
    final operation = _mutateQueues(gids, () async {
      bool isCurrent() =>
          selectionIsCurrent() &&
          (diskScope == null ||
              (_repair._pathChanges == 0 &&
                  _repair._pathRevision == diskScope._pathRevision &&
                  path.normalize(downloadSetting.downloadPath.value) == diskScope._root));
      if (!isCurrent()) {
        return false;
      }
      if (staging != null) {
        _batchRemovingGids.addAll(gids);
      }
      try {
        return await _commitGalleryBatch(
          db,
          action,
          targets,
          gids,
          staging,
          hasUpdatingDependent: hasUpdatingDependent,
          isCurrent: isCurrent,
          onCommitted: onCommitted,
          readStatusFilter: readStatusFilter,
          newGroup: newGroup,
        );
      } finally {
        if (staging != null) {
          _batchRemovingGids.removeAll(gids);
        }
      }
    });
    if (staging == null) {
      return operation;
    }
    return _waitBeforeChangingPath(operation);
  }

  Future<T> _waitBeforeChangingPath<T>(Future<T> operation) async {
    final barrier = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _batchDiskWrites.add(barrier);
    try {
      return await operation;
    } finally {
      _batchDiskWrites.remove(barrier);
    }
  }

  Future<bool> _commitGalleryBatch(
    AppDb db,
    GalleryBatchAction action,
    List<GalleryBatchTarget> targets,
    List<int> gids,
    _GalleryRemovalStaging? staging, {
    required bool hasUpdatingDependent,
    required bool Function() isCurrent,
    required void Function() onCommitted,
    required GalleryReadStatus? readStatusFilter,
    required String? newGroup,
  }) async {
    // Let existing metadata writes finish before blocking this DB connection.
    if (staging != null) {
      await Future.wait([
        for (final gid in gids)
          if (_metadataStore._metadataWrites[gid] case final write?) write
      ]);
    }
    final restarted = <GalleryDownloadInfo>[];
    final batchId = action == GalleryBatchAction.resume || action == GalleryBatchAction.reDownload ? _newNotificationBatch(gids.length) : null;
    final settledBatches = <String>{};
    Map<int, GalleryQueueEntry> statusEntries = const {};
    try {
      final committed = await db.transaction(() async {
        try {
          await _reserveGalleryQueueWriter(db);
        } on SqliteException catch (e) {
          if (e.resultCode == SqlError.SQLITE_BUSY || e.resultCode == SqlError.SQLITE_LOCKED) {
            return false;
          }
          rethrow;
        }

        final entries = await _readBatchEntries(db, gids);
        if (!isCurrent() || !_validateBatchEntries(targets, entries)) {
          return false;
        }
        if (staging != null && (!await _hasCurrentDownloadRoot(db, staging.scope._root) || !staging.scope._isCurrent)) {
          return false;
        }
        final rows = [for (final gid in gids) entries[gid]!.gallery];
        if (action == GalleryBatchAction.delete && hasUpdatingDependent != await _hasDatabaseUpdatingDependent(db, rows)) {
          return false;
        }
        if (readStatusFilter != null) {
          if (rows.any((row) => row.downloadStatusIndex != DownloadStatus.downloaded.index)) {
            return false;
          }
          // Other app instances may have saved progress since the dialog opened.
          // This read shares the queue transaction's writer lock.
          final progress = await readProgressService.getGalleryReadProgress({for (final row in rows) row.gid: row.pageCount}, db: db);
          if (progress.values.any((record) => record.status != readStatusFilter) || !isCurrent()) {
            return false;
          }
        }

        await _writeBatch(db, action, gids, newGroup: newGroup);
        if (action == GalleryBatchAction.pause || action == GalleryBatchAction.resume) {
          statusEntries = entries;
        }
        if (action == GalleryBatchAction.pause || action.removesFiles) {
          final batches = await _settleNotificationMembers(
            entries.values.map((entry) => (taskId: entry.taskId, attempt: entry.attempt)),
            GalleryDownloadBatchOutcome.skipped,
          );
          settledBatches.addAll(batches.values);
        }
        if (action == GalleryBatchAction.reDownload) {
          for (final row in rows) {
            final prefixBytes = utf8.encode('${row.gid} - ').length;
            await db.into(db.galleryDownloaded).insert(row.copyWith(
                  downloadStatusIndex: DownloadStatus.downloading.index,
                  insertTime: DateTime.now().toString(),
                  sanitizedTitle: Value(DownloadPathResolver.computeSanitizedGalleryTitle(row.title, prefixBytes)),
                ));
          }
          final replacements = await _readBatchEntries(db, gids);
          restarted.addAll([for (final gid in gids) _createGalleryInfo(replacements[gid]!, images: List.filled(replacements[gid]!.gallery.pageCount, null))]);
        }
        if (batchId != null) {
          await GalleryDownloadBatchDao.addMembers(db, batchId, [
            for (final gallery in restarted) gallery._downloadRun,
            for (final entry in statusEntries.values)
              if (!entry.everDownloaded) (taskId: entry.taskId, attempt: entry.attempt + 1),
          ]);
        }
        if (!isCurrent()) {
          // The dialog's selection or download root changed while we awaited SQLite.
          throw const _GalleryBatchChanged();
        }
        if (staging != null) {
          try {
            for (final gid in gids) {
              staging.move(entries[gid]!);
            }
          } catch (_) {
            // The writer lock still protects the original paths.
            staging.restore(gids);
            rethrow;
          }
        }
        return true;
      });
      if (!committed) {
        return false;
      }
    } catch (error) {
      await staging?.restoreAfterRollback(db);
      if (error is _GalleryBatchChanged) {
        return false;
      }
      rethrow;
    }

    try {
      onCommitted();
      await _finishGalleryBatch(action, targets, restarted, statusEntries, newGroup);
    } finally {
      await _publishReadyNotificationBatches(settledBatches);
      await staging?.cleanup();
    }
    return true;
  }

  bool _validateBatchEntries(List<GalleryBatchTarget> targets, Map<int, GalleryQueueEntry> entries) {
    bool valid = true;
    for (final target in targets) {
      final gallery = target.gallery;
      final entry = entries[gallery.gid];
      if (!target._matches(entry)) {
        valid = false;
      } else if (entry!.revision != target._databaseRevision) {
        // Reject this confirmation. If the current task came back to the same
        // group and status, the next confirmation may use the latest revision.
        gallery._databaseScopeBaseline = entry.revision - gallery.queueRevision;
        valid = false;
      }
    }
    return valid;
  }

  Future<bool> _hasDatabaseUpdatingDependent(AppDb db, List<GalleryDownloadedData> targets) async {
    final urls = targets.map((row) => row.galleryUrl).toSet();
    final dependents = <GalleryDownloadedData>[
      for (final chunk in urls.toList().slices(400)) ...await (db.select(db.galleryDownloaded)..where((row) => row.oldVersionGalleryUrl.isIn(chunk))).get(),
    ]..sort((a, b) => GalleryDownloadInfo._compareQueueOrder((a.groupName, a.sortOrder, a.insertTime), (b.groupName, b.sortOrder, b.insertTime)));
    return dependents.any((row) => urls.remove(row.oldVersionGalleryUrl) && row.downloadStatusIndex != DownloadStatus.downloaded.index);
  }

  Future<void> _writeBatch(AppDb db, GalleryBatchAction action, List<int> gids, {String? newGroup}) async {
    for (final chunk in gids.slices(400)) {
      switch (action) {
        case GalleryBatchAction.pause || GalleryBatchAction.resume:
          final from = action == GalleryBatchAction.pause ? DownloadStatus.downloading.index : DownloadStatus.paused.index;
          final to = action == GalleryBatchAction.pause ? DownloadStatus.paused.index : DownloadStatus.downloading.index;
          await (db.update(db.galleryDownloaded)..where((row) => row.gid.isIn(chunk))).write(GalleryDownloadedCompanion(downloadStatusIndex: Value(to)));
          await (db.update(db.image)..where((row) => row.gid.isIn(chunk) & row.downloadStatusIndex.equals(from)))
              .write(ImageCompanion(downloadStatusIndex: Value(to)));
        case GalleryBatchAction.changeGroup:
          await (db.update(db.galleryDownloaded)..where((row) => row.gid.isIn(chunk))).write(GalleryDownloadedCompanion(groupName: Value(newGroup!)));
        case GalleryBatchAction.delete || GalleryBatchAction.reDownload:
          await (db.delete(db.image)..where((row) => row.gid.isIn(chunk))).go();
          await (db.delete(db.superResolutionInfo)..where((row) => row.gid.isIn(chunk) & row.type.equals(SuperResolutionType.gallery.index))).go();
          await (db.delete(db.galleryDownloaded)..where((row) => row.gid.isIn(chunk))).go();
      }
    }
    if (action == GalleryBatchAction.changeGroup) {
      await db.into(db.galleryGroup).insert(GalleryGroupData(groupName: newGroup!, sortOrder: 0), mode: InsertMode.insertOrIgnore);
    }
  }

  Future<void> _finishGalleryBatch(
    GalleryBatchAction action,
    List<GalleryBatchTarget> targets,
    List<GalleryDownloadInfo> restarted,
    Map<int, GalleryQueueEntry> statusEntries,
    String? newGroup,
  ) async {
    // Publish every committed status before a slow metadata write can yield
    // back to the UI and expose only part of the batch.
    final followUp = <Future<void>>[];
    for (final target in targets) {
      final gallery = target.gallery;
      if (statusEntries[gallery.gid] case final entry?) {
        gallery._downloadAttempt = entry.attempt;
        gallery._everDownloaded = entry.everDownloaded;
      }
      switch (action) {
        case GalleryBatchAction.pause:
          _pauseGalleryInMemory(gallery);
          _updateImageStatusesInMemory(gallery, DownloadStatus.downloading, DownloadStatus.paused);
          followUp.add(_flushMetadataSave(gallery));
        case GalleryBatchAction.resume:
          _resumeGalleryInMemory(gallery);
          _updateImageStatusesInMemory(gallery, DownloadStatus.paused, DownloadStatus.downloading);
          _saveGalleryMetadataInDisk(gallery);
          _submitGalleryDownloadTask(gallery);
        case GalleryBatchAction.changeGroup:
          gallery.group = newGroup!;
          _saveGalleryMetadataInDisk(gallery);
        case GalleryBatchAction.delete || GalleryBatchAction.reDownload:
          _repair.invalidate(gallery);
          superResolutionService.forgetDeletedGallery(gallery.gid);
          _retirePendingEnqueues(gallery.gid);
          _clearGalleryInfoInMemory(gallery);
      }
    }
    if (newGroup != null && action == GalleryBatchAction.changeGroup) {
      if (!allGroups.contains(newGroup)) {
        allGroups.add(newGroup);
      }
      _invalidateGalleriesCache();
      update([galleryQueueChangedId]);
    }
    for (final gallery in restarted) {
      _registerGalleryInfo(gallery);
      _queueNewGallery(gallery);
      _saveGalleryMetadataInDisk(gallery);
    }
    await Future.wait(followUp);
  }
}

// Drift starts a deferred transaction. The first statement must be a write
// to take SQLite's writer lock before any confirmation reads a snapshot.
Future<void> _reserveGalleryQueueWriter(AppDb db) => db.customStatement('UPDATE gallery_queue_identity SET scope_revision = scope_revision WHERE 0');

bool _isGalleryQueueBusy(Object error) =>
    error is SqliteException && (error.resultCode == SqlError.SQLITE_BUSY || error.resultCode == SqlError.SQLITE_LOCKED);

Future<T> _retryGalleryQueueWrite<T>(Future<T> Function() write, {bool Function()? canRetry}) => retry(
      write,
      delayFactor: const Duration(milliseconds: 50),
      maxAttempts: 3,
      retryIf: (error) => _isGalleryQueueBusy(error) && canRetry?.call() != false,
    );

Future<bool> _hasCurrentDownloadRoot(AppDb db, String expected, {bool allowUnset = false}) async {
  final config = await (db.select(db.localConfig)
        ..where((row) => row.configKey.equals(ConfigEnum.downloadSetting.key) & row.subConfigKey.equals(LocalConfigService.defaultSubConfigKey)))
      .getSingleOrNull();
  final String? stored = config == null ? null : (jsonDecode(config.value) as Map)['downloadPath'] as String?;
  return (allowUnset && stored == null) || expected == path.normalize(stored ?? downloadSetting.defaultDownloadPath);
}

Future<Map<int, GalleryQueueEntry>> _readBatchEntries(AppDb db, Iterable<int> gids) async => {
      for (final chunk in gids.toList().slices(400))
        for (final entry in await GalleryDao.selectQueueEntries(db, gids: chunk)) entry.gallery.gid: entry,
    };

class _GalleryBatchChanged implements Exception {
  const _GalleryBatchChanged();
}

class _GalleryRemovalStaging {
  final GalleryBatchDiskScope scope;
  final _taskIds = <int, String>{};
  final _DownloadRemovalStaging _files;

  _GalleryRemovalStaging(this.scope, {String? temporaryParent})
      : _files = _DownloadRemovalStaging(temporaryParent ?? scope._root, () => scope._rootIsCurrent);

  void move(GalleryQueueEntry entry) {
    final gid = entry.gallery.gid;
    final confirmed = scope._directories[gid]!;
    _taskIds[gid] = entry.taskId;
    _files.move(confirmed.path, confirmed.identity);
  }

  void restore(Iterable<int> gids) => _files.restore(gids.map((gid) => scope._directories[gid]!.path));

  Future<void> restoreAfterRollback(AppDb db) => _files.restoreAfterRollback(db, () async {
        final entries = await _readBatchEntries(db, _taskIds.keys);
        restore(_taskIds.keys.where((gid) => entries[gid]?.taskId == _taskIds[gid]));
      });

  Future<void> cleanup() => _files.cleanup();
}

/// Keep the original names free only while SQLite holds the writer lock.
/// Cleanup after commit must never resolve one of those names again.
class _DownloadRemovalStaging {
  final String parent;
  final bool Function() rootIsCurrent;
  io.Directory? _temporary;
  _DownloadIdentity? _temporaryIdentity;
  final _moves = <String, ({io.FileSystemEntity staged, _DownloadIdentity identity})>{};

  _DownloadRemovalStaging(this.parent, this.rootIsCurrent);

  void move(String original, _DownloadIdentity expected, {bool file = false, String? stagingName}) {
    if (!rootIsCurrent() || !_matchesDownloadEntry(original, expected)) {
      throw const _GalleryBatchChanged();
    }
    if (expected.type == io.FileSystemEntityType.notFound) {
      return;
    }
    if (expected.type != (file ? io.FileSystemEntityType.file : io.FileSystemEntityType.directory)) {
      throw io.FileSystemException('Unexpected download entry', original);
    }
    int? held;
    try {
      if (io.Platform.isMacOS) {
        final flags = file ? _Darwin.openPage : _Darwin.openDirectory;
        held = using<int>((arena) => _repairPosix.open(original.toNativeUtf8(allocator: arena), flags));
        if (held < 0 || _repairPosix.file(held, regular: file).id != expected.file) {
          throw const _GalleryBatchChanged();
        }
      }
      final temporary = _temporary ??= io.Directory(parent).createTempSync('.jhentai-delete-');
      _temporaryIdentity ??= _readDownloadEntry(temporary.path);
      if (!rootIsCurrent() || !_matchesDownloadEntry(temporary.path, _temporaryIdentity!)) {
        throw const _GalleryBatchChanged();
      }
      final io.FileSystemEntity source = file ? io.File(original) : io.Directory(original);
      final staged = source.renameSync(path.join(temporary.path, stagingName ?? path.basename(original)));
      _moves[original] = (staged: staged, identity: expected);
      final identity = _readDownloadEntry(staged.path);
      _moves[original] = (staged: staged, identity: identity);

      // On exFAT an inode can change on a move across parents.
      final movedFile = held == null ? null : _repairPosix.file(held).id;
      if (!rootIsCurrent() || identity.type != expected.type || identity.file != movedFile) {
        throw const _GalleryBatchChanged();
      }
    } on _RepairDiskFailure {
      throw const _GalleryBatchChanged();
    } finally {
      if (held != null && held >= 0) {
        _repairPosix.close(held);
      }
    }
  }

  void restore(Iterable<String> originals) {
    for (final original in originals) {
      final move = _moves[original];
      if (move == null) {
        continue;
      }
      try {
        if (!rootIsCurrent() ||
            !_matchesDownloadEntry(_temporary!.path, _temporaryIdentity!) ||
            !_matchesDownloadEntry(move.staged.path, move.identity) ||
            io.FileSystemEntity.typeSync(original, followLinks: false) != io.FileSystemEntityType.notFound) {
          throw io.FileSystemException('Download staging path or destination changed', original);
        }
        move.staged.renameSync(original);
        _moves.remove(original);
      } on io.FileSystemException catch (e, st) {
        log.error('Could not put back download at $original. Kept at ${move.staged.path}', e, st);
      }
    }
  }

  /// A deferred constraint or a full disk can still fail at COMMIT. Before
  /// restoring, verify that the old task still owns the original names.
  Future<void> restoreAfterRollback(AppDb db, Future<void> Function() restoreCurrent, {bool published = false}) async {
    if (published || _moves.isNotEmpty) {
      try {
        await db.transaction(() async {
          await _reserveGalleryQueueWriter(db);
          await restoreCurrent();
        });
      } catch (e, st) {
        log.error('Could not restore downloads after rollback. Kept at ${_temporary?.path}', e, st);
      }
    }
    if (_moves.isEmpty) {
      await cleanup();
    } else {
      log.warning('Unrestored downloads preserved at ${_temporary?.path}');
    }
  }

  Future<void> cleanup() async {
    try {
      final temporary = _temporary;
      final identity = _temporaryIdentity;
      if (temporary != null && identity != null && rootIsCurrent() && _matchesDownloadEntry(temporary.path, identity)) {
        for (final move in _moves.values) {
          if (_matchesDownloadEntry(move.staged.path, move.identity)) {
            await _deleteStagedDownload(move.staged);
          }
        }
        await temporary.delete();
      }
    } on io.FileSystemException catch (e, st) {
      log.error('Could not clean staged downloads at ${_temporary?.path}', e, st);
    }
  }
}

Future<void> _deleteStagedDownload(io.FileSystemEntity entry) async {
  try {
    if (entry is io.Directory) {
      await for (final child in entry.list(followLinks: false)) {
        await _deleteStagedDownload(child);
      }
    }
    await entry.delete();
  } on io.PathNotFoundException {
    // exFAT can remove an AppleDouble sidecar when its sibling is deleted.
    if (await io.FileSystemEntity.type(entry.path, followLinks: false) != io.FileSystemEntityType.notFound) {
      rethrow;
    }
  }
}
