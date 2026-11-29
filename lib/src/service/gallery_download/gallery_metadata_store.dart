part of 'gallery_download_service.dart';

/// Owns gallery metadata JSON persistence: throttled writes, immediate flush,
/// and disk reads for restore. The in-memory state lives in
/// [GalleryDownloadService.galleryDownloadInfos]; this class only handles
/// serializing that state to/from `metadata` files on disk.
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

  /// Per-gallery dirty flags. Set by [save], cleared by [_flushPendingWrite].
  /// Only the latest state is read at write time (from
  /// [GalleryDownloadService.galleryDownloadInfos]), so we don't need to
  /// capture the gallery object here.
  final Set<int> _dirty = {};

  /// Serialize writes so a throttled save cannot overwrite a repair with an
  /// older image snapshot.
  final Map<int, Future<void>> _metadataWrites = {};

  _GalleryMetadataStore(this._service);

  /// Mark [gallery] dirty and ensure a throttle timer is running. Safe to call
  /// from sync contexts. The actual disk write happens at most once per
  /// [_throttleInterval]; rapid successive calls coalesce.
  void save(GalleryDownloadInfo gallery) {
    final int gid = gallery.gid;
    if (!identical(_service.galleryDownloadInfos[gid], gallery)) {
      return;
    }
    _dirty.add(gid);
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
    if (!_dirty.remove(gid)) {
      /// No changes since the last write — stop the timer so the gallery
      /// doesn't keep getting polled.
      _metadataSaveTimers.remove(gid)?.cancel();
      return;
    }
    final GalleryDownloadInfo? info = _service.galleryDownloadInfos[gid];
    if (info != null) {
      unawaited(_withWrite(gid, () => _write(info)));
    }
  }

  /// Cancel any pending throttled write and flush the latest state to disk now.
  Future<void> flush(GalleryDownloadInfo gallery) async {
    final int gid = gallery.gid;
    if (!identical(_service.galleryDownloadInfos[gid], gallery)) {
      return;
    }
    _metadataSaveTimers.remove(gid)?.cancel();
    _dirty.remove(gid);
    await _withWrite(gid, () => _write(gallery));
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
    if (_dirty.contains(gallery.gid)) {
      await flush(gallery);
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
      for (final gid in {..._dirty, ..._metadataWrites.keys})
        if (_service.galleryDownloadInfos[gid] case final gallery?) flushIfDirty(gallery),
    ]);
  }

  Future<void> _write(GalleryDownloadInfo gallery) async {
    /// Serialize from [gallery.images]. If images has been evicted (gallery fully
    /// downloaded and not currently being read), reload from DB so the on-disk
    /// metadata stays complete. This is rare for completed galleries — save
    /// is triggered by image-status or config changes, which don't fire on
    /// evicted galleries except for rare events like group/priority change.
    try {
      if (!identical(_service.galleryDownloadInfos[gallery.gid], gallery)) {
        return;
      }
      await gallery.ensureImagesLoaded();
      final db = appDb;
      await db.transaction(() async {
        // Keep ownership stable through the write when another instance
        // deletes or restores the same GID.
        await _reserveGalleryQueueWriter(db);
        final data = await GalleryDao.selectGallery(gallery.gid, taskId: gallery._databaseTaskId);
        if (data == null || !identical(_service.galleryDownloadInfos[gallery.gid], gallery)) {
          return;
        }
        final images = gallery.images?.map((img) => img?.toJson()).toList() ?? const [];
        final metadata = _encode(data, images);
        if (io.Platform.isMacOS) {
          _requireMountedDownloadVolume(downloadSetting.downloadPath.value);
        }
        final file = io.File(path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(data), metadataFileName));
        if (!await file.exists()) {
          await file.create(recursive: true);
        }
        await file.writeAsString(metadata);
      });
    } catch (e, st) {
      log.error('Save gallery metadata failed, gid: ${gallery.gid}', e, st);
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
      images[serialNo]!.path = DownloadPathResolver.computeImageDownloadRelativePath(gallery, _downloadUrlFor(gallery, images[serialNo]!), serialNo);
      images[serialNo]!.imageHash ??= '';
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
