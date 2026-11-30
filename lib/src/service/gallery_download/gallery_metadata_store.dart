part of 'gallery_download_service.dart';

/// Owns gallery metadata JSON persistence: throttled writes, immediate flush,
/// and disk reads for restore.
class _GalleryMetadataStore {
  static const String metadataFileName = 'metadata';

  /// Throttle window. The first [save] after a gallery becomes dirty starts
  /// a periodic timer; subsequent saves within the window just refresh the
  /// dirty flag. The timer fires once per window, writes if dirty, and stops
  /// itself once the gallery goes clean. This guarantees that even under
  /// continuous `save` calls (e.g. an image-status change every 300ms) the
  /// metadata file is written at most once per [_throttleInterval] — never
  /// starved like a pure trailing debounce would be.
  static const Duration _throttleInterval = Duration(milliseconds: 500);

  final GalleryDownloadService _service;

  /// Per-gallery periodic timers. Set on first dirty mark; cancelled once the
  /// gallery goes clean (no writes pending, no new dirty marks since last flush).
  final Map<int, Timer> _metadataSaveTimers = {};

  /// Capture the run when a write is requested, even if a timer coalesces it.
  final Map<int, GalleryDownloadRun> _dirty = {};

  /// Serialize writes so a throttled save cannot overwrite a repair with an
  /// older image snapshot.
  final Map<int, Future<void>> _metadataWrites = {};

  _GalleryMetadataStore(this._service);

  /// Mark [gallery] dirty and ensure a throttle timer is running. Safe to call
  /// from sync contexts. The actual disk write happens at most once per
  /// [_throttleInterval]; rapid successive calls coalesce.
  void save(GalleryDownloadInfo gallery, GalleryDownloadRun run) {
    final int gid = gallery.gid;
    if (!identical(_service.galleryDownloadInfos[gid], gallery) || gallery._downloadRun != run) {
      return;
    }
    _dirty[gid] = run;
    if (_service._downloadClosed) {
      return;
    }
    _metadataSaveTimers.putIfAbsent(gid, () {
      return Timer.periodic(_throttleInterval, (_) => _flushPendingWrite(gid));
    });
  }

  /// Drain the dirty flag for [gid] and write the current in-memory state.
  /// Called by the periodic timer.
  void _flushPendingWrite(int gid) {
    if (_service._batchRemovingGids.contains(gid)) {
      return;
    }
    final run = _dirty.remove(gid);
    if (run == null) {
      /// No changes since the last write — stop the timer so the gallery
      /// doesn't keep getting polled.
      _metadataSaveTimers.remove(gid)?.cancel();
      return;
    }
    final GalleryDownloadInfo? info = _service.galleryDownloadInfos[gid];
    if (info != null) {
      unawaited(_withWrite(gid, () => _write(info, run)));
    }
  }

  /// Cancel any pending throttled write and flush the latest state to disk now.
  Future<void> flush(GalleryDownloadInfo gallery, GalleryDownloadRun run) async {
    final int gid = gallery.gid;
    if (!identical(_service.galleryDownloadInfos[gid], gallery) || gallery._downloadRun != run) {
      return;
    }
    _metadataSaveTimers.remove(gid)?.cancel();
    _dirty.remove(gid);
    await _withWrite(gid, () => _write(gallery, run));
  }

  Future<T> _withWrite<T>(int gid, Future<T> Function() write) async {
    final previous = _metadataWrites[gid];
    final done = Completer<void>();
    _metadataWrites[gid] = done.future;
    try {
      if (previous != null) {
        await previous;
      }
      return await write();
    } finally {
      if (identical(_metadataWrites[gid], done.future)) {
        _metadataWrites.remove(gid);
      }
      done.complete();
    }
  }

  /// Cancel any pending writes for a gallery that's being deleted.
  void cancel(int gid) {
    _metadataSaveTimers.remove(gid)?.cancel();
    _dirty.remove(gid);
  }

  Future<void> cancelAndWait(int gid) async {
    cancel(gid);
    await _metadataWrites[gid];
  }

  Future<void> flushIfDirty(GalleryDownloadInfo gallery) async {
    if (_dirty[gallery.gid] case final run?) {
      await flush(gallery, run);
    } else {
      await _metadataWrites[gallery.gid];
    }
  }

  void stopTimers() {
    for (final timer in _metadataSaveTimers.values) {
      timer.cancel();
    }
    _metadataSaveTimers.clear();
  }

  Future<void> flushOnClose() async {
    await Future.wait([
      for (final gid in {..._dirty.keys, ..._metadataWrites.keys})
        if (_service.galleryDownloadInfos[gid] case final gallery?) flushIfDirty(gallery),
    ]);
  }

  /// Apply a new user edit to the stable task and save its current rows in
  /// the same writer transaction. The caller may still display an older run.
  Future<bool> saveUserChange(GalleryDownloadInfo gallery, {String? group, int? priority}) async {
    final gid = gallery.gid;
    final scope = GalleryBatchDiskScope.capture(downloadSetting.downloadPath.value, _service.downloadPathRevision, [GalleryBatchTarget(gallery)]);
    try {
      return await _withWrite(gid, () async {
        final db = appDb;
        _StagedGalleryImage? staged;
        try {
          return await _retryGalleryQueueWrite(
            () => db.transaction(() async {
              await _reserveGalleryQueueWriter(db);
              final data = await GalleryDao.selectGallery(gid, taskId: gallery.taskId);
              if (data == null || _service._downloadClosed || _service._taskHasBeenRemoved(gallery)) {
                return false;
              }
              if (scope == null ||
                  scope._pathRevision != _service.downloadPathRevision ||
                  scope._root != path.normalize(downloadSetting.downloadPath.value) ||
                  scope._directories[gid]?.path != path.normalize(DownloadPathResolver.computeGalleryDownloadAbsolutePath(data)) ||
                  !await _hasCurrentDownloadRoot(db, scope._root) ||
                  !scope._isCurrent) {
                throw const _RepairDiskFailure('download folder changed or is unavailable');
              }
              if (data.downloadStatusIndex == DownloadStatus.downloaded.index && scope._rootIdentity.type != io.FileSystemEntityType.directory) {
                throw const _RepairDiskFailure('download folder is unavailable');
              }
              if (await GalleryDao.updateGallery(GalleryDownloadedCompanion(
                    gid: Value(gid),
                    groupName: group == null ? const Value.absent() : Value(group),
                    priority: priority == null ? const Value.absent() : Value(priority),
                  )) ==
                  0) {
                return false;
              }
              if (group != null) {
                await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: group, sortOrder: 0));
              }
              final snapshot = staged = await _stageSnapshot(data.copyWith(groupName: group, priority: priority), scope._root, scope: scope);
              snapshot.backUpMetadata();
              _publishSnapshot(snapshot);
              return true;
            }),
            canRetry: () => staged == null,
          );
        } catch (_) {
          staged?.rollBackMetadata();
          rethrow;
        } finally {
          staged?.discard();
        }
      });
    } catch (error, stack) {
      log.error('Save gallery settings and restore metadata failed, gid: $gid', error, stack);
      if (Get.context != null) {
        toast('saveFailed'.tr);
      }
      return false;
    }
  }

  Future<void> _write(GalleryDownloadInfo gallery, GalleryDownloadRun run) async {
    bool isCurrent() => identical(_service.galleryDownloadInfos[gallery.gid], gallery) && gallery._downloadRun == run;
    try {
      if (!isCurrent()) {
        return;
      }
      final db = appDb;
      await db.transaction(() async {
        // Read both parts of the snapshot under the same lock as publication.
        await _reserveGalleryQueueWriter(db);
        final data = await GalleryDao.selectGalleryForRun(gallery.gid, run);
        if (data == null || !isCurrent()) {
          return;
        }
        final root = downloadSetting.downloadPath.value;
        if (!await _hasCurrentDownloadRoot(db, path.normalize(root), allowUnset: true)) {
          return;
        }
        final staged = await _stageSnapshot(data, root, gallery: gallery);
        try {
          _publishSnapshot(staged);
        } finally {
          staged.discard();
        }
      });
    } catch (e, st) {
      log.error('Save gallery metadata failed, gid: ${gallery.gid}', e, st);
    }
  }

  Future<_StagedGalleryImage> _stageSnapshot(
    GalleryDownloadedData data,
    String root, {
    GalleryDownloadInfo? gallery,
    GalleryBatchDiskScope? scope,
  }) async {
    final rows = await GalleryImageDao.selectImagesByGalleryId(data.gid);
    final images = List<Map<String, dynamic>?>.filled(data.pageCount, null);
    for (final row in rows) {
      if (row.serialNo >= 0 &&
          row.serialNo < images.length &&
          (row.url.isNotEmpty || row.originalImageUrl != null || row.sourceRevision != null)) {
        final image = gallery?._imageMatchingRow(row) ?? GalleryImage.fromImageData(row);
        images[row.serialNo] = image.toJson()..['downloadStatus'] = row.downloadStatusIndex;
      }
    }
    final directory = DownloadPathResolver.computeGalleryDownloadAbsolutePath(data);
    if (!path.equals(root, downloadSetting.downloadPath.value) || scope?._isCurrent == false) {
      throw const _RepairDiskFailure('download folder changed while saving restore metadata');
    }
    final staged = _StagedGalleryImage.open(root, path.join(directory, metadataFileName));
    try {
      await io.File(staged.downloadPath).writeAsString(_encode(data, images));
      return staged;
    } catch (_) {
      staged.discard();
      rethrow;
    }
  }

  void _publishSnapshot(_StagedGalleryImage staged) {
    if (!staged.publish()) {
      throw const _RepairDiskFailure('publish restore metadata');
    }
  }

  static String _encode(GalleryDownloadedData gallery, List<Object?> images) => jsonEncode({
        'gallery': gallery.toJson(),
        'images': jsonEncode(images),
      });

  static String _encodeRepair(GalleryDownloadedData gallery, List<ImageData> rows, ImageData repaired, Uint8List? previous) {
    final images = List<Map<String, dynamic>?>.filled(gallery.pageCount, null);
    for (final row in rows) {
      if (row.serialNo >= 0 && row.serialNo < images.length) {
        images[row.serialNo] = GalleryImage.fromImageData(row).toJson();
      }
    }
    images[repaired.serialNo] = GalleryImage.fromImageData(repaired).toJson();

    // A sparse disk snapshot may contain valid records that are absent from
    // SQLite. Keep those slots alongside the current rows and the repair.
    try {
      if (previous != null) {
        final raw = jsonDecode(utf8.decode(previous)) as Map<String, dynamic>;
        final oldGallery = raw['gallery'] as Map<String, dynamic>;
        if (oldGallery['gid'] != gallery.gid || oldGallery['token'] != gallery.token) {
          throw const _RepairDiskFailure('restore metadata belongs to another gallery');
        }
        final saved = jsonDecode(raw['images'] as String) as List;
        for (int serial = 0; serial < saved.length && serial < images.length; serial++) {
          if (saved[serial] != null && images[serial] == null) {
            final image = saved[serial] as Map<String, dynamic>;
            GalleryImage.fromJson(image);
            images[serial] = image;
          }
        }
      }
    } on _RepairDiskFailure {
      rethrow;
    } catch (_) {
      throw const _RepairDiskFailure('read restore metadata');
    }
    return _encode(gallery, images);
  }

  /// Parsed metadata for a single gallery's restore. The store has applied
  /// all compatibility back-fills (missing fields, sanitizedTitle, recomputed
  /// image paths after download-location change, and the downloaded-status
  /// sanity check).
  static ({GalleryDownloadedData gallery, List<GalleryImage?> images})? readForRestore(io.Directory galleryDir) {
    final Map<String, dynamic>? raw = read(galleryDir);
    if (raw == null) {
      return null;
    }

    GalleryDownloadedData gallery = GalleryDownloadedData.fromJson(raw['gallery']);

    /// The scanned directory is where the bytes actually live. Old metadata
    /// has no sanitizedTitle, and metadata produced by an earlier buggy restore
    /// may contain a title computed with the newer byte-based rule. Reconcile
    /// both cases to the actual `{gid} - {title}` directory on disk.
    final String restoredSanitizedTitle = DownloadPathResolver.resolveSanitizedGalleryTitleForRestore(
      gid: gallery.gid,
      rawTitle: gallery.title,
      persistedSanitizedTitle: gallery.sanitizedTitle,
      galleryDirectoryPath: galleryDir.path,
    );
    if (gallery.sanitizedTitle != restoredSanitizedTitle) {
      gallery = gallery.copyWith(sanitizedTitle: Value(restoredSanitizedTitle));
    }

    List<GalleryImage?> images = (jsonDecode(raw['images']) as List).map((_map) => _map == null ? null : GalleryImage.fromJson(_map)).toList();

    /// To deal with changed download location, compute download path again.
    for (int serialNo = 0; serialNo < images.length; serialNo++) {
      if (images[serialNo] == null) {
        continue;
      }
      final image = images[serialNo]!;
      if (image.url.isEmpty && image.originalImageUrl == null && image.downloadSourceRevision == null) {
        images[serialNo] = null;
        continue;
      }
      image.path = DownloadPathResolver.computeImageDownloadRelativePath(gallery, _downloadUrlFor(gallery, image), serialNo, storedPath: image.path);
      image.imageHash ??= '';
    }

    /// For some reason, downloaded status is not updated correctly, check it again
    if (gallery.downloadStatusIndex != DownloadStatus.downloaded.index) {
      int downloadedImageCount = images.fold(0, (total, image) => total + (image?.downloadStatus == DownloadStatus.downloaded ? 1 : 0));
      if (downloadedImageCount == gallery.pageCount) {
        gallery = gallery.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index);
      }
    }

    return (gallery: gallery, images: images);
  }

  /// Read + parse the metadata file in [galleryDir]. Returns null if the file
  /// is missing or unparseable. Compatibility back-fills (for fields added in
  /// later versions) are applied to the gallery map before returning.
  static Map<String, dynamic>? read(io.Directory galleryDir) {
    io.File metadataFile = io.File(path.join(galleryDir.path, metadataFileName));
    if (!metadataFile.existsSync()) {
      return null;
    }

    try {
      Map metadata = jsonDecode(metadataFile.readAsStringSync());

      /// compatible with new field
      (metadata['gallery'] as Map).putIfAbsent('downloadOriginalImage', () => false);
      (metadata['gallery'] as Map).putIfAbsent('sortOrder', () => 0);
      if ((metadata['gallery'] as Map)['insertTime'] == null) {
        (metadata['gallery'] as Map)['insertTime'] = DateTime.now().toString();
      }
      if ((metadata['gallery'] as Map)['priority'] == null) {
        (metadata['gallery'] as Map)['priority'] = GalleryDownloadService.defaultDownloadGalleryPriority;
      }
      if ((metadata['gallery'] as Map)['groupName'] == null) {
        (metadata['gallery'] as Map)['groupName'] = 'default';
      }
      if (metadata['tags'] == null) {
        (metadata['gallery'] as Map)['tags'] = '';
      }
      if (metadata['tagRefreshTime'] == null) {
        (metadata['gallery'] as Map)['tagRefreshTime'] = DateTime.now().toString();
      }

      return {
        'gallery': metadata['gallery'],
        'images': metadata['images'],
      };
    } catch (e, st) {
      log.error('Read gallery metadata failed: ${metadataFile.path}', e, st);
      return null;
    }
  }
}
