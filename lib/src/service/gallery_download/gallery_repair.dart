part of 'gallery_download_service.dart';

enum GalleryRepairCheckStatus { checked, directoryUnavailable, ioError, taskChanged, busy }

enum GalleryRepairIssueKind { missing, empty, interrupted }

class GalleryRepairIssue {
  /// The original page number, starting at one.
  final int pageNumber;
  final GalleryRepairIssueKind kind;

  const GalleryRepairIssue._(this.pageNumber, this.kind);
}

class GalleryRepairCheck {
  final int gid;
  final int pageCount;
  final GalleryRepairCheckStatus status;
  final List<GalleryRepairIssue> issues;
  final _RepairConfirmation? _confirmation;

  GalleryRepairCheck._(GalleryDownloadInfo gallery, this.status, {List<GalleryRepairIssue> issues = const [], _RepairConfirmation? confirmation})
      : gid = gallery.gid,
        pageCount = gallery.pageCount,
        issues = List.unmodifiable(issues),
        _confirmation = confirmation;
}

class GalleryRepairProgress {
  final int processedPages;
  final int totalPages;
  final int? pageNumber;

  const GalleryRepairProgress._(this.processedPages, this.totalPages, this.pageNumber);
}

enum GalleryRepairResultStatus { completed, cancelled, directoryUnavailable, ioError, taskChanged, busy, alreadyUsed }

class GalleryRepairResult {
  final GalleryRepairResultStatus status;
  final List<int> restoredPageNumbers;
  final List<int> alreadyPresentPageNumbers;
  final List<int> failedPageNumbers;
  final GalleryRepairCheck? verification;

  GalleryRepairResult._(
    this.status, {
    Iterable<int> restored = const [],
    Iterable<int> present = const [],
    Iterable<int> failed = const [],
    this.verification,
  })  : restoredPageNumbers = List.unmodifiable(restored),
        alreadyPresentPageNumbers = List.unmodifiable(present),
        failedPageNumbers = List.unmodifiable(failed);
}

class _RepairTaskChanged implements Exception {
  const _RepairTaskChanged();
}

class _RepairPageAlreadyPresent implements Exception {
  const _RepairPageAlreadyPresent();
}

class _RepairScope {
  final GalleryDownloadInfo gallery;
  final String root;
  final int pathRevision;
  final int galleryRevision;
  final bool originals;

  _RepairScope(this.gallery, this.root, this.pathRevision)
      : galleryRevision = gallery._repairRevision,
        originals = gallery.downloadOriginalImage;

  String get book => jsonEncode([gallery.gid, gallery.token, gallery.pageCount, gallery.insertTime, originals]);
}

class _RepairConfirmation {
  final _GalleryRepair owner;
  final _RepairScope scope;
  final _RepairDirectoryId directory;
  final Map<int, _RepairCopyIntent> interrupted;
  bool used = false;

  _RepairConfirmation(this.owner, this.scope, this.directory, this.interrupted);
}

typedef _RepairScan = ({_RepairDiskScan disk, Map<int, ImageData> rows});
typedef _RepairMetadataEncoding = ({_RepairFile file, Uint8List bytes});

/// Retains the last committed encoding during a single multi-page repair.
class _RepairMetadataMemo {
  ({GalleryDownloadedData gallery, List<ImageData> rows, _RepairMetadataEncoding encoding})? _last;

  _RepairMetadataEncoding? encodingFor(GalleryDownloadedData gallery, List<ImageData> rows) {
    final last = _last;
    if (last == null || last.gallery != gallery || !const ListEquality<ImageData>().equals(last.rows, rows)) {
      return null;
    }
    return last.encoding;
  }

  void remember(GalleryDownloadedData gallery, List<ImageData> rows, _RepairMetadataEncoding encoding) {
    _last = (gallery: gallery, rows: rows, encoding: encoding);
  }

  void clear() => _last = null;
}

class _GalleryRepair {
  final GalleryDownloadService _service;
  final Map<int, CancelToken> _active = {};
  final Set<Future<void>> _commits = {};
  Worker? _pathWatcher;
  int _pathRevision = 0;
  int _pathChanges = 0;

  _GalleryRepair(this._service);

  void dispose() {
    _pathWatcher?.dispose();
    _invalidatePath();
  }

  void invalidate(GalleryDownloadInfo gallery) {
    if (identical(_service.galleryDownloadInfos[gallery.gid], gallery)) {
      gallery._repairRevision++;
      _active[gallery.gid]?.cancel();
    }
  }

  void _invalidatePath() {
    _pathRevision++;
    for (final token in _active.values) {
      token.cancel();
    }
  }

  Future<void> duringPathChange(Future<void> Function() change) async {
    _pathChanges++;
    _invalidatePath();
    try {
      // Stop starting commits immediately. Copying the old path must wait for
      // the disk/DB transaction currently in progress, never a network request.
      await Future.wait(_commits.toList());
      await change();
    } finally {
      _pathChanges--;
    }
  }

  bool _eligible(GalleryDownloadInfo gallery) =>
      io.Platform.isMacOS &&
      gallery.pageCount > 0 &&
      identical(_service.galleryDownloadInfos[gallery.gid], gallery) &&
      gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded;

  bool _isBusy(GalleryDownloadInfo gallery) =>
      _pathChanges != 0 || _active.containsKey(gallery.gid) || _service._queueMutations.containsKey(gallery.gid) || gallery.tasks.isNotEmpty;

  void _requireCurrent(_RepairScope scope) {
    final gallery = scope.gallery;
    if (!_eligible(gallery) ||
        _pathChanges != 0 ||
        downloadSetting.downloadPath.value != scope.root ||
        _pathRevision != scope.pathRevision ||
        gallery._repairRevision != scope.galleryRevision ||
        gallery.downloadOriginalImage != scope.originals ||
        gallery.tasks.isNotEmpty) {
      throw const _RepairTaskChanged();
    }
  }

  void _requireCurrentRow(_RepairScope scope, GalleryDownloadedData? row) {
    _requireCurrent(scope);
    final gallery = scope.gallery;
    if (row == null ||
        row.downloadStatusIndex != DownloadStatus.downloaded.index ||
        row.insertTime != gallery.insertTime ||
        row.galleryUrl != gallery.galleryUrl ||
        row.token != gallery.token ||
        row.pageCount != gallery.pageCount ||
        row.downloadOriginalImage != scope.originals ||
        row.sanitizedTitle != gallery.sanitizedTitle) {
      throw const _RepairTaskChanged();
    }
  }

  Future<GalleryRepairCheck> check(GalleryDownloadInfo gallery) async {
    if (!_eligible(gallery)) {
      return GalleryRepairCheck._(gallery, GalleryRepairCheckStatus.taskChanged);
    }
    if (_isBusy(gallery)) {
      return GalleryRepairCheck._(gallery, GalleryRepairCheckStatus.busy);
    }

    _pathWatcher ??= ever(downloadSetting.downloadPath, (_) => _invalidatePath());
    gallery._repairRevision++;
    final scope = _RepairScope(gallery, downloadSetting.downloadPath.value, _pathRevision);
    try {
      final result = await _scan(scope);
      return GalleryRepairCheck._(
        gallery,
        GalleryRepairCheckStatus.checked,
        issues: result.disk.issues,
        confirmation: result.disk.issues.isEmpty ? null : _RepairConfirmation(this, scope, result.disk.directory, result.disk.interrupted),
      );
    } catch (e, st) {
      return GalleryRepairCheck._(gallery, _checkError(scope, e, st));
    }
  }

  Future<_RepairScan> _scan(_RepairScope scope, {_RepairDirectoryId? expected}) async {
    _requireCurrent(scope);
    final gallery = scope.gallery;
    final row = await GalleryDao.selectGallery(gallery.gid, taskId: gallery._databaseTaskId);
    _requireCurrentRow(scope, row);
    final records = await GalleryImageDao.selectImagesByGalleryId(gallery.gid);
    _requireCurrent(scope);

    final rows = {
      for (final row in records)
        if (row.serialNo >= 0 && row.serialNo < gallery.pageCount) row.serialNo: row
    };
    final storedPaths = _storedPaths(rows);
    final paths = _paths(scope, row!, storedPaths.values);
    final disk = await _scanRepairDisk(scope.root, paths, gallery.pageCount, storedPaths, scope.book, expected: expected);
    _requireCurrent(scope);
    return (disk: disk, rows: rows);
  }

  Map<int, String> _storedPaths(Map<int, ImageData> rows) {
    final paths = <int, String>{};
    for (final row in rows.values) {
      if (row.path.isEmpty || row.path.contains('\x00')) {
        continue;
      }
      final absolute = path.normalize(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(row.path));
      if (_isPageName(path.basename(absolute), row.serialNo)) {
        paths[row.serialNo] = absolute;
      }
    }
    return paths;
  }

  List<String> _paths(_RepairScope scope, GalleryDownloadedData gallery, Iterable<String> storedPaths) {
    final root = path.normalize(scope.root);
    final resolved = path.normalize(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery));
    final prefix = '${gallery.gid} - ';
    if (!path.isAbsolute(root) || root.contains('\x00') || path.dirname(resolved) != root || !path.basename(resolved).startsWith(prefix)) {
      throw const _RepairDiskFailure('invalid download directory');
    }
    if (gallery.sanitizedTitle != null) {
      return [resolved];
    }

    // Current rows store the exact title used to name the directory. A row
    // without it may predate that field. Only try the known naming rules.
    final legacy = DownloadPathResolver.computeLegacySanitizedGalleryTitle(gallery.title);
    final current = DownloadPathResolver.computeSanitizedGalleryTitle(gallery.title, utf8.encode(prefix).length);
    return {
      path.join(root, '$prefix$legacy'),
      path.join(root, '$prefix$current'),
      if (storedPaths.any((p) => path.dirname(p) == resolved)) resolved,
    }.toList();
  }

  Future<GalleryRepairResult> repair(
    GalleryRepairCheck check,
    CancelToken cancelToken,
    void Function(GalleryRepairProgress)? onProgress,
  ) async {
    final confirmation = check._confirmation;
    if (confirmation == null || !identical(confirmation.owner, this)) {
      return GalleryRepairResult._(GalleryRepairResultStatus.taskChanged);
    }
    if (confirmation.used) {
      return GalleryRepairResult._(GalleryRepairResultStatus.alreadyUsed);
    }
    final scope = confirmation.scope;
    try {
      _requireCurrent(scope);
    } on _RepairTaskChanged {
      return GalleryRepairResult._(GalleryRepairResultStatus.taskChanged);
    }
    if (_isBusy(scope.gallery)) {
      return GalleryRepairResult._(GalleryRepairResultStatus.busy);
    }
    confirmation.used = true;

    final gid = check.gid;
    _active[gid] = cancelToken;
    io.Directory? temporary;
    final present = <int>[];
    final restored = <int>[];
    final metadataMemo = check.issues.length > 1 ? _RepairMetadataMemo() : null;
    try {
      final fresh = await _scan(scope, expected: confirmation.directory);
      final issuesNow = fresh.disk.issues.map((issue) => issue.pageNumber).toSet();
      final paths = _storedPaths(fresh.rows);
      final source = _GalleryRepairSource(scope.gallery, check.issues.map((issue) => issue.pageNumber - 1).toSet(), cancelToken);

      _reportProgress(onProgress, GalleryRepairProgress._(0, check.issues.length, null));
      int processed = 0;
      for (final issue in check.issues) {
        if (cancelToken.isCancelled) {
          break;
        }
        _requireCurrent(scope);
        final page = issue.pageNumber;
        final serial = page - 1;
        final interrupted = confirmation.interrupted[serial];
        final currentCopy = fresh.disk.interrupted[serial];
        if (interrupted == null ? currentCopy != null : !interrupted.matches(currentCopy)) {
          throw const _RepairTaskChanged();
        }
        if (!issuesNow.contains(page) ||
            (interrupted == null && !await _stillNeedsRepair(confirmation.directory, check.pageCount, serial, paths[serial]))) {
          present.add(page);
        } else {
          _requireCurrent(scope);
          if (cancelToken.isCancelled) {
            break;
          }
          temporary ??= await io.Directory.systemTemp.createTemp('jhentai-repair-');
          _requireCurrent(scope);
          final staged =
              interrupted == null ? await source.stage(serial, fresh.rows[serial], io.File(path.join(temporary.path, 'image.part'))) : null;
          if (cancelToken.isCancelled) {
            break;
          }
          if (staged != null || interrupted != null) {
            final written = await _commitPage(
              confirmation,
              serial,
              paths[serial],
              staged,
              temporary.path,
              cancelToken,
              metadataMemo,
              hasLaterPage: processed + 1 < check.issues.length,
            );
            if (!written && cancelToken.isCancelled) {
              break;
            }
            (written ? restored : present).add(page);
          }
        }
        _reportProgress(onProgress, GalleryRepairProgress._(++processed, check.issues.length, page));
      }

      metadataMemo?.clear();
      return await _verify(
        check,
        confirmation,
        cancelToken.isCancelled ? GalleryRepairResultStatus.cancelled : GalleryRepairResultStatus.completed,
        restored,
        present,
      );
    } catch (e, st) {
      metadataMemo?.clear();
      final checkStatus = _checkError(scope, e, st);
      if (checkStatus == GalleryRepairCheckStatus.ioError) {
        return await _verify(check, confirmation, GalleryRepairResultStatus.ioError, restored, present);
      }
      return GalleryRepairResult._(
        _repairError(checkStatus),
        verification: GalleryRepairCheck._(scope.gallery, checkStatus),
      );
    } finally {
      try {
        await temporary?.delete(recursive: true);
      } on io.FileSystemException catch (e, st) {
        log.error('Clean gallery repair staging directory', e, st);
      }
      _active.remove(gid);
    }
  }

  Future<GalleryRepairResult> _verify(
    GalleryRepairCheck check,
    _RepairConfirmation confirmation,
    GalleryRepairResultStatus status,
    List<int> restored,
    List<int> present,
  ) async {
    final scope = confirmation.scope;
    try {
      final result = await _scan(scope, expected: confirmation.directory);
      final remaining = result.disk.issues.map((issue) => issue.pageNumber).toSet();
      return GalleryRepairResult._(
        status,
        verification: GalleryRepairCheck._(scope.gallery, GalleryRepairCheckStatus.checked, issues: result.disk.issues),
        restored: restored.where((page) => !remaining.contains(page)),
        present: present.where((page) => !remaining.contains(page)),
        failed: check.issues.map((issue) => issue.pageNumber).where(remaining.contains),
      );
    } catch (e, st) {
      final checkStatus = _checkError(scope, e, st);
      return GalleryRepairResult._(_repairError(checkStatus), verification: GalleryRepairCheck._(scope.gallery, checkStatus));
    }
  }

  Future<bool> _commitPage(
    _RepairConfirmation confirmation,
    int serial,
    String? storedPath,
    _StagedRepairPage? staged,
    String temporaryPath,
    CancelToken cancelToken,
    _RepairMetadataMemo? metadataMemo, {
    required bool hasLaterPage,
  }) async {
    final scope = confirmation.scope;
    final gallery = scope.gallery;
    final interrupted = confirmation.interrupted[serial];
    final name = interrupted?.destination ?? staged!.name;
    final preparedImage = interrupted?.image ?? staged!.image;
    Future<bool> write() async {
      _requireCurrent(scope);
      if (cancelToken.isCancelled) {
        return false;
      }
      final row = ImageData(
        gid: gallery.gid,
        serialNo: serial,
        url: preparedImage.url,
        originalImageUrl: preparedImage.originalImageUrl,
        path: path.relative(path.join(confirmation.directory.path, name), from: pathService.getVisibleDir().path),
        imageHash: preparedImage.imageHash ?? '',
        downloadStatusIndex: DownloadStatus.downloaded.index,
      );
      final directory = _RepairDirectory.open(confirmation.directory.path, expected: confirmation.directory);
      _RepairStage? diskStage;
      _RepairStage? metadataStage;
      _RepairStage? metadataBackup;
      _RepairPublication? publication;
      bool metadataPublished = false;
      try {
        directory.lock(exclusive: true);
        final galleryRow = await GalleryDao.selectGallery(gallery.gid, taskId: gallery._databaseTaskId);
        _requireCurrentRow(scope, galleryRow);
        final rows = await GalleryImageDao.selectImagesByGalleryId(gallery.gid);
        _requireCurrent(scope);
        // SQLite guarantees unique serials per gallery. A complete set of
        // rows supplies every output slot, and an equal repair row leaves
        // that set unchanged.
        final canMemoize = metadataMemo != null &&
            rows.length == gallery.pageCount &&
            rows.every((image) => image.serialNo >= 0 && image.serialNo < gallery.pageCount) &&
            rows.contains(row);
        final previousEncoding = canMemoize ? metadataMemo.encodingFor(galleryRow!, rows) : null;
        metadataMemo?.clear();
        if (staged != null) {
          diskStage = await _stageRepairFile(directory, staged.file.path);
        }
        _requireCurrent(scope);
        final (expected: previousMetadata, staged: readyMetadata, backup: backup, bytes: encodedBytes) = await _stageRepairMetadata(
          directory,
          temporaryPath,
          galleryRow!,
          rows,
          row,
          previousEncoding,
          remember: canMemoize && hasLaterPage,
        );
        metadataStage = readyMetadata;
        metadataBackup = backup;
        _requireCurrent(scope);
        if (cancelToken.isCancelled) {
          return false;
        }
        try {
          await appDb.transaction(() async {
            final current = await GalleryDao.selectGallery(gallery.gid, taskId: gallery._databaseTaskId);
            _requireCurrentRow(scope, current);
            if (current != galleryRow) {
              throw const _RepairTaskChanged();
            }
            if (cancelToken.isCancelled) {
              throw const _RepairPageAlreadyPresent();
            }
            await GalleryImageDao.upsertImage(row);
            _requireCurrent(scope);
            if (cancelToken.isCancelled) {
              throw const _RepairPageAlreadyPresent();
            }
            if (interrupted == null) {
              publication = directory.publish(
                pageCount: gallery.pageCount,
                storedPath: storedPath,
                destination: name,
                staged: diskStage!,
                book: scope.book,
                row: row,
              );
            } else {
              publication = directory.resumeCopy(gallery.pageCount, serial, storedPath, scope.book, interrupted);
            }
            if (publication == null) {
              throw const _RepairPageAlreadyPresent();
            }
            directory.replaceMetadata(readyMetadata, previousMetadata);
            metadataPublished = true;
            directory.requireCurrent();
          });
        } on _RepairPageAlreadyPresent {
          return false;
        } catch (_) {
          try {
            if (metadataPublished) {
              final restore = metadataBackup;
              metadataBackup = null;
              directory.replaceMetadata(restore, readyMetadata.file);
            }
          } finally {
            publication?.rollback();
          }
          rethrow;
        }
        if (encodedBytes != null) {
          metadataMemo!.remember(galleryRow, rows, (file: readyMetadata.file, bytes: encodedBytes));
        }
        try {
          publication!.finish();
        } catch (e, st) {
          log.error('Clean published gallery repair staging file', e, st);
        }
      } finally {
        for (final stage in [if (publication == null) diskStage, metadataStage, metadataBackup].nonNulls) {
          try {
            directory.discardStage(stage);
          } catch (e, st) {
            log.error('Clean unpublished gallery repair staging file', e, st);
          }
        }
        directory.close();
      }

      // A reader that started loading before the commit may have read the old
      // row. Let it assign its snapshot, then update just this resident slot.
      try {
        await gallery._imagesLoadingFuture;
      } catch (e, st) {
        log.error('Refresh resident image after gallery repair', e, st);
      }
      final image = GalleryImage.fromImageData(row);
      gallery.images?[serial] = image;
      if (serial == 0) {
        gallery.coverImage = image;
      }
      _service.update(['${_service.downloadImageId}::${gallery.gid}::$serial', '${_service.downloadImageUrlId}::${gallery.gid}::$serial']);
      return true;
    }

    final commit = _service._mutateQueue(gallery.gid, () => _service._metadataStore._withWrite(gallery.gid, write));
    final barrier = commit.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _commits.add(barrier);
    try {
      return await commit;
    } finally {
      _commits.remove(barrier);
    }
  }

  static GalleryRepairResultStatus _repairError(GalleryRepairCheckStatus status) => switch (status) {
        GalleryRepairCheckStatus.directoryUnavailable => GalleryRepairResultStatus.directoryUnavailable,
        GalleryRepairCheckStatus.taskChanged => GalleryRepairResultStatus.taskChanged,
        GalleryRepairCheckStatus.busy => GalleryRepairResultStatus.busy,
        _ => GalleryRepairResultStatus.ioError,
      };

  GalleryRepairCheckStatus _checkError(_RepairScope scope, Object error, StackTrace stack) {
    if (error is _RepairTaskChanged) {
      return GalleryRepairCheckStatus.taskChanged;
    }
    try {
      _requireCurrent(scope);
    } on _RepairTaskChanged {
      return GalleryRepairCheckStatus.taskChanged;
    }
    if (error is _RepairDiskBusy) {
      return GalleryRepairCheckStatus.busy;
    }
    final int? code = error is io.FileSystemException ? error.osError?.errorCode : null;
    if (error is _RepairDiskFailure && error.unavailable || code == _Darwin.noEntry || _isDisconnected(code)) {
      return GalleryRepairCheckStatus.directoryUnavailable;
    }
    log.error('Gallery ${scope.gallery.gid} repair check failed', error, stack);
    return GalleryRepairCheckStatus.ioError;
  }

  static void _reportProgress(void Function(GalleryRepairProgress)? callback, GalleryRepairProgress progress) {
    try {
      callback?.call(progress);
    } catch (e, st) {
      log.error('Report gallery repair progress', e, st);
    }
  }
}

Future<({_RepairFile? expected, _RepairStage staged, _RepairStage? backup, Uint8List? bytes})> _stageRepairMetadata(
  _RepairDirectory directory,
  String temporaryPath,
  GalleryDownloadedData gallery,
  List<ImageData> rows,
  ImageData repaired,
  _RepairMetadataEncoding? previousEncoding, {
  required bool remember,
}) =>
    Isolate.run(() {
      directory.requireCurrent();
      final previous = directory.readMetadata();
      // Check the whole file read through the pinned directory handle, even
      // when the fresh SQLite rows match the ones from the previous commit.
      final bytes = previousEncoding != null &&
              previous != null &&
              previous.file == previousEncoding.file &&
              const ListEquality<int>().equals(previous.bytes, previousEncoding.bytes)
          ? previous.bytes
          : utf8.encode(_GalleryMetadataStore._encodeRepair(gallery, rows, repaired, previous?.bytes));
      final temporary = io.File(path.join(temporaryPath, 'metadata.part'));
      _RepairStage? backup;
      try {
        if (previous != null) {
          temporary.writeAsBytesSync(previous.bytes);
          directory.requireCurrent();
          backup = directory.stage(temporary.path);
        }
        temporary.writeAsBytesSync(bytes);
        directory.requireCurrent();
        return (expected: previous?.file, staged: directory.stage(temporary.path), backup: backup, bytes: remember ? bytes : null);
      } catch (_) {
        if (backup != null) {
          directory.discardStage(backup);
        }
        rethrow;
      }
    });

bool _isPageName(String name, int serial) =>
    name.startsWith('$serial.') && name.length > '$serial.'.length && name == path.basename(name) && !name.contains('\x00');

Future<bool> _stillNeedsRepair(_RepairDirectoryId id, int pageCount, int serial, String? storedPath) => Isolate.run(() {
      final directory = _RepairDirectory.open(id.path, expected: id);
      try {
        directory.lock(exclusive: false);
        final entries = directory.pageEntries(pageCount, {if (storedPath != null) serial: storedPath}, onlySerial: serial);
        if (entries.pending.contains(serial)) {
          throw const _RepairTaskChanged();
        }
        final issue = directory.issueFor(entries.names[serial] ?? const [], preferredPath: storedPath);
        directory.requireCurrent();
        return issue != null;
      } finally {
        directory.close();
      }
    });

typedef _StagedRepairPage = ({GalleryImage image, String name, io.File file});

/// The repair path uses the same request parsers, cache and original-image
/// selection as the ordinary runner, with an independent cancellation token.
class _GalleryRepairSource {
  final GalleryDownloadInfo gallery;
  final Set<int> _confirmed;
  final CancelToken _cancelToken;
  final Map<int, GalleryThumbnail> _thumbnails = {};
  late int _thumbnailsPerPage = gallery.thumbnailsCountPerPage;

  _GalleryRepairSource(this.gallery, this._confirmed, this._cancelToken);

  Future<_StagedRepairPage?> stage(int serial, ImageData? row, io.File temporary) async {
    String? reloadKey = gallery.imageAtSync(serial)?.reloadKey;
    for (int attempt = 0; attempt < 2; attempt++) {
      if (_cancelToken.isCancelled) {
        return null;
      }
      try {
        final image = row != null && attempt == 0 ? GalleryImage.fromImageData(row) : await _resolve(serial, reloadKey: reloadKey, refresh: attempt != 0);
        if (_cancelToken.isCancelled) {
          return null;
        }
        reloadKey = image.reloadKey ?? reloadKey;
        final url = _downloadUrlFor(gallery.toGalleryDownloadedData(), image);
        final name = DownloadPathResolver.computeImageDownloadFileName(url, serial);
        final uri = Uri.tryParse(url);
        if (!_isPageName(name, serial) || uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) {
          throw const FormatException('Invalid gallery image URL');
        }
        _rejectQuotaImage(url);
        if (await _stageBytes(url, temporary)) {
          return (image: image, name: name, file: temporary);
        }
      } catch (e, st) {
        if (_cancelToken.isCancelled) {
          return null;
        }
        log.download('Repair gallery ${gallery.gid}, page ${serial + 1} failed: $e\n$st');
        if ((e is EHImageException && e.type == EHImageExceptionType.peakHours) ||
            (e is EHParseException && e.type == EHParseExceptionType.exceedLimit)) {
          return null;
        }
      }
    }
    return null;
  }

  Future<GalleryImage> _resolve(int serial, {String? reloadKey, required bool refresh}) async {
    final thumbnail = refresh && reloadKey == null
        ? await _resolveThumbnail(serial, useCacheIfAvailable: false)
        : _thumbnails[serial] ?? gallery.imageHrefs[serial] ?? await _resolveThumbnail(serial, useCacheIfAvailable: !refresh);
    return _GalleryDownloadTaskRunner._requestImageForDownload(
      thumbnail,
      serial,
      cancelToken: _cancelToken,
      reloadKey: reloadKey,
      useCacheIfAvailable: !refresh,
    );
  }

  Future<GalleryThumbnail> _resolveThumbnail(int serial, {required bool useCacheIfAvailable}) async {
    for (int attempt = 0; attempt < 3; attempt++) {
      final index = serial ~/ _thumbnailsPerPage;
      final detail = await ehRequest.requestDetailPage(
        galleryUrl: gallery.galleryUrl,
        thumbnailsPageIndex: index,
        useCacheIfAvailable: attempt == 0 && useCacheIfAvailable,
        cancelToken: _cancelToken,
        parser: EHSpiderParser.detailPage2RangeAndThumbnails,
      );
      if (detail.imageCount != gallery.pageCount ||
          detail.imageNoFrom < 0 ||
          detail.imageNoTo >= gallery.pageCount ||
          detail.imageNoTo - detail.imageNoFrom + 1 != detail.thumbnails.length) {
        throw const FormatException('Gallery thumbnail range changed');
      }
      final int count = detail.imageNoTo < detail.imageCount - 1
          ? detail.thumbnails.length
          : (detail.currentPageNo > 1 ? detail.imageNoFrom ~/ (detail.currentPageNo - 1) : detail.thumbnails.length);
      if (count > 0) {
        _thumbnailsPerPage = count;
      }
      for (int i = 0; i < detail.thumbnails.length; i++) {
        final number = detail.imageNoFrom + i;
        if (_confirmed.contains(number)) {
          _thumbnails[number] = detail.thumbnails[i];
        }
      }
      final thumbnail = _thumbnails[serial];
      if (thumbnail != null) {
        return thumbnail;
      }
    }
    throw const FormatException('Gallery page is missing from its thumbnail range');
  }

  Future<bool> _stageBytes(String url, io.File temporary) async {
    try {
      final cache = await getCachedImageFile(url);
      if (cache != null) {
        // Validate the copy that would be published, even if the cache changes.
        await cache.copy(temporary.path);
        if (await _hasImageBytes(temporary)) {
          return true;
        }
      }
    } catch (e) {
      log.debug('Could not use a cached gallery image for repair: $e');
    }
    if (_cancelToken.isCancelled) {
      return false;
    }
    if (await temporary.exists()) {
      await temporary.delete();
    }
    final response = await ehRequest.download<Response<dynamic>>(
      url: url,
      path: temporary.path,
      receiveTimeout: 3 * 60 * 1000,
      cancelToken: _cancelToken,
    );
    final status = response.statusCode;
    if (status == null || status < 200 || status >= 300 || status == io.HttpStatus.partialContent || response.isRedirect) {
      return false;
    }
    _rejectQuotaImage(response.realUri.toString());
    return _hasImageBytes(temporary, fromNetwork: true);
  }

  static void _rejectQuotaImage(String url) {
    if (url == EHConsts.EH509ImageUrl || url == EHConsts.EX509ImageUrl) {
      throw EHParseException(type: EHParseExceptionType.exceedLimit, message: 'exceedImageLimits'.tr);
    }
  }

  static Future<bool> _hasImageBytes(io.File file, {bool fromNetwork = false}) async {
    final header = await readImageFileHeader(file);
    if (identifyImageFileType(header.bytes, fileLength: header.length) != null) {
      return true;
    }
    if (fromNetwork) {
      final error = EHImageExceptionMatcher.match(decodeImageTextPrefix(header.bytes));
      if (error?.type == EHImageExceptionType.peakHours) {
        throw error!;
      }
    }
    return false;
  }
}
