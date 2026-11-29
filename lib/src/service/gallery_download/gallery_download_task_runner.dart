part of 'gallery_download_service.dart';

enum _GalleryPageStage { href, url, transfer }

/// Tracks one queued or running attempt, including its next parser/transfer stage.
class _GalleryPageAttempt {
  final int serialNo;
  bool prioritized;
  bool refreshUrl;
  bool refreshedAfterTransfer = false;
  String? reloadKey;
  AsyncTask<void>? task;
  CancelToken? _cancelToken;

  _GalleryPageAttempt(this.serialNo, {this.prioritized = false, this.refreshUrl = false, this.reloadKey});

  CancelToken get cancelToken => _cancelToken ??= CancelToken();

  void cancel() => _cancelToken?.cancel();
}

/// A stale writer can only touch its own staging file. Stage on the download
/// volume, outside the gallery directory, so late data cannot recreate a
/// gallery after deletion. Atomic rename publishes the finished page.
class _StagedGalleryImage {
  static final String _session = const Uuid().v4();
  static int _sequence = 0;
  final String root = downloadSetting.downloadPath.value;
  late final io.File file = io.File(path.join(root, '.jhentai-download-$_session-${_sequence++}.part'));
  bool _published = false;

  void publish(String destination) {
    io.File(destination).parent.createSync(recursive: true);
    file.renameSync(destination);
    _published = true;
  }

  void discard() {
    if (_published) {
      return;
    }
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } on io.FileSystemException catch (error, stack) {
      log.error('Remove temporary gallery image failed', error, stack);
    }
  }
}

class _GalleryDownloadTaskRunner {
  static const int _maxRetryTimes = 5;
  static const int _maxRetryTimes4FetchImageHashes = 3;

  final GalleryDownloadService _service;
  final GalleryDownloadInfo gallery;
  final CancelToken _galleryToken;

  _GalleryDownloadTaskRunner(this._service, this.gallery) : _galleryToken = gallery.cancelToken;

  bool get _runIsCurrent =>
      !_service._downloadClosed && !_galleryToken.isCancelled && _service._liveInfoOrSkip(gallery, DownloadStatus.downloading) != null;

  bool _isCurrent(_GalleryPageAttempt attempt) => _runIsCurrent && identical(gallery._pageAttempts?[attempt.serialNo], attempt);

  AsyncTask<void> downloadGalleryTask() {
    return () async {
      if (!_runIsCurrent) {
        return;
      }

      if (gallery.oldVersionGalleryUrl != null && downloadSetting.useJH2UpdateGallery.isTrue) {
        final imageHashes = await fetchImageHashesFromJHenTaiServer();
        if (!_runIsCurrent) {
          return;
        }
        if (imageHashes.length == gallery.pageCount) {
          await _service._upgradeMigrator.copyImageInfosFromImageHashes(this, imageHashes);
        } else {
          log.error('Image hashes count mismatch, gid: ${gallery.gid}, expected: ${gallery.pageCount}, actual: ${imageHashes.length}');
        }
      }

      if (!_runIsCurrent) {
        return;
      }
      for (int serialNo = 0; serialNo < gallery.pageCount; serialNo++) {
        final attempt = _newImageAttempt(serialNo);
        if (attempt != null) {
          _submit(attempt, _nextStage(attempt));
        }
      }
    };
  }

  Future<List<String>> fetchImageHashesFromJHenTaiServer() async {
    final cachedImageHashes = await localConfigService.read(configKey: ConfigEnum.galleryImageHash, subConfigKey: gallery.gid.toString());
    if (!_runIsCurrent) {
      return [];
    }
    if (cachedImageHashes != null) {
      return jsonDecode(cachedImageHashes).cast<String>();
    }

    try {
      final response = await retry(
        () => jhRequest.requestGalleryImageHashes(
          gid: gallery.gid,
          token: gallery.token,
          cancelToken: _galleryToken,
          parser: JHResponseParser.commonParse,
        ),
        retryIf: _canRetryRequest,
        onRetry: (e) => log.download('Failed to fetch image hashes, retry. Reason: ${(e as DioException).message}'),
        maxAttempts: _maxRetryTimes4FetchImageHashes,
      );
      if (!_runIsCurrent || !response.isSuccess) {
        return [];
      }

      final hashes = FetchImageHashesVO.fromResponse(response.data).hashes;
      localConfigService.write(configKey: ConfigEnum.galleryImageHash, subConfigKey: gallery.gid.toString(), value: jsonEncode(hashes));
      return hashes;
    } catch (e, stack) {
      log.error('Failed to fetch image hashes', e, stack);
      return [];
    }
  }

  _GalleryPageAttempt? _newImageAttempt(int serialNo) {
    if (!_runIsCurrent || gallery.imageAtSync(serialNo)?.downloadStatus == DownloadStatus.downloaded || gallery._pageAttempts?[serialNo] != null) {
      return null;
    }
    final attempt = _GalleryPageAttempt(serialNo);
    (gallery._pageAttempts ??= {})[serialNo] = attempt;
    return attempt;
  }

  void replaceImageAttempt(int serialNo, {bool prioritize = false, bool refreshUrl = false, String? reloadKey}) {
    final previous = gallery._pageAttempts?[serialNo];
    final attempt = _GalleryPageAttempt(
      serialNo,
      prioritized: prioritize,
      refreshUrl: refreshUrl || (previous?.refreshUrl ?? false),
      reloadKey: reloadKey ?? previous?.reloadKey ?? gallery.imageAtSync(serialNo)?.reloadKey,
    );
    (gallery._pageAttempts ??= {})[serialNo] = attempt;
    previous?.cancel();
    if (previous?.task case final task?) {
      _service.executor.cancelTask(task);
    }
    gallery._speedComputer?.resetProgress(serialNo);
    _submit(attempt, null);
  }

  void _finish(_GalleryPageAttempt attempt) {
    final attempts = gallery._pageAttempts;
    if (!identical(attempts?[attempt.serialNo], attempt)) {
      return;
    }
    attempts!.remove(attempt.serialNo);
    if (attempts.isEmpty) {
      gallery._pageAttempts = null;
    }
    if (attempt.prioritized && !_service._downloadClosed) {
      _service.update(['${_service.downloadImageId}::${gallery.gid}::${attempt.serialNo}']);
    }
  }

  void _submit(_GalleryPageAttempt attempt, _GalleryPageStage? stage) {
    if (!_isCurrent(attempt)) {
      _finish(attempt);
      return;
    }
    Future<void> task() async {
      if (!_isCurrent(attempt)) {
        return;
      }
      if (stage == null) {
        // A write admitted before the retry finishes updating memory and SQLite
        // first. Choose the stage using that committed state.
        final pending = _service._queueMutations[gallery.gid];
        if (pending != null) {
          await pending;
        }
        await gallery.ensureImagesLoaded();
        if (!_isCurrent(attempt) || gallery.imageAtSync(attempt.serialNo)?.downloadStatus == DownloadStatus.downloaded) {
          return;
        }
      }

      final next = await switch (stage ?? _nextStage(attempt)) {
        _GalleryPageStage.href => _parseHref(attempt),
        _GalleryPageStage.url => _parseUrl(attempt),
        _GalleryPageStage.transfer => _transfer(attempt),
      };
      if (next != null && _isCurrent(attempt)) {
        _submit(attempt, next);
      }
    }

    attempt.task = task;
    _service._submitTask(
      gid: gallery.gid,
      priority: _service._computeGalleryTaskPriority(gallery) + (attempt.prioritized ? -1 : attempt.serialNo),
      task: task,
      onDone: () {
        if (identical(attempt.task, task)) {
          _finish(attempt);
        }
      },
    );
  }

  _GalleryPageStage _nextStage(_GalleryPageAttempt attempt) {
    final serialNo = attempt.serialNo;
    final image = gallery.imageAtSync(serialNo);
    if (!attempt.refreshUrl && image != null && _downloadUrlFor(gallery.toGalleryDownloadedData(), image).isNotEmpty) {
      return _GalleryPageStage.transfer;
    }
    return gallery.imageHrefs[serialNo] == null ? _GalleryPageStage.href : _GalleryPageStage.url;
  }

  static bool _canRetryRequest(Object error) => error is DioException && error.type != DioExceptionType.cancel;

  _GalleryPageStage _continueInBackground(_GalleryPageAttempt attempt, _GalleryPageStage stage) {
    if (attempt.prioritized && _isCurrent(attempt)) {
      attempt.prioritized = false;
      _service.update(['${_service.downloadImageId}::${gallery.gid}::${attempt.serialNo}']);
    }
    return stage;
  }

  Future<_GalleryPageStage?> _parseHref(_GalleryPageAttempt attempt) async {
    final serialNo = attempt.serialNo;
    final requestPageIndex = serialNo ~/ gallery.thumbnailsCountPerPage;
    final DetailPageInfo detail;
    try {
      detail = await retry(
        () => ehRequest.requestDetailPage(
          galleryUrl: gallery.galleryUrl,
          thumbnailsPageIndex: requestPageIndex,
          cancelToken: attempt.cancelToken,
          parser: EHSpiderParser.detailPage2RangeAndThumbnails,
        ),
        retryIf: (e) => _isCurrent(attempt) && _canRetryRequest(e),
        onRetry: (e) => log.download('Parse image hrefs failed, retry. Reason: ${(e as DioException).errorMsg}'),
        maxAttempts: _maxRetryTimes,
      );
    } on DioException catch (e) {
      return _canRetryRequest(e) ? _continueInBackground(attempt, _GalleryPageStage.href) : null;
    } on EHSiteException catch (e) {
      return _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message);
    }

    if (!_isCurrent(attempt)) {
      return null;
    }

    // A gallery can use a different thumbnail page size than the default.
    final previousPageSize = gallery.thumbnailsCountPerPage;
    final pageSize = detail.thumbnailsCountPerPage;
    if (pageSize > 0) {
      gallery.thumbnailsCountPerPage = pageSize;
    }
    for (int offset = 0; offset < detail.thumbnails.length; offset++) {
      final index = detail.imageNoFrom + offset;
      if (index >= 0 && index < gallery.pageCount && index <= detail.imageNoTo && (!attempt.prioritized || index == serialNo)) {
        gallery.imageHrefs[index] = detail.thumbnails[offset];
      }
    }
    if (gallery.imageHrefs[serialNo] == null) {
      await ehRequest.removeCacheByGalleryUrlAndPage(gallery.galleryUrl, requestPageIndex);
      return previousPageSize != gallery.thumbnailsCountPerPage ? _GalleryPageStage.href : _continueInBackground(attempt, _GalleryPageStage.href);
    }
    return _GalleryPageStage.url;
  }

  Future<_GalleryPageStage?> _parseUrl(_GalleryPageAttempt attempt) async {
    final serialNo = attempt.serialNo;
    final thumbnail = gallery.imageHrefs[serialNo]!;
    if (gallery.oldVersionGalleryUrl != null && await _service._upgradeMigrator.tryCopyImage(this, attempt, thumbnail.originImageHash)) {
      return null;
    }
    if (!_isCurrent(attempt)) {
      return null;
    }

    final GalleryImage image;
    try {
      image = await retry(
        () => _requestImageForDownload(
          thumbnail,
          serialNo,
          reloadKey: attempt.reloadKey,
          cancelToken: attempt.cancelToken,
          useCacheIfAvailable: !(attempt.refreshUrl || attempt.prioritized),
        ),
        retryIf: (e) => _isCurrent(attempt) && _canRetryRequest(e),
        onRetry: (e) => log.download('Parse image URL failed, retry. Reason: ${(e as DioException).errorMsg}'),
        maxAttempts: _maxRetryTimes,
      );
    } on DioException catch (e) {
      attempt.refreshUrl = true;
      return _canRetryRequest(e) ? _continueInBackground(attempt, _GalleryPageStage.url) : null;
    } on EHParseException catch (e) {
      if (_isCurrent(attempt)) {
        unawaited(ehRequest.removeCacheByUrl(thumbnail.replacedMPVHref(serialNo + 1)));
      }
      return _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message.tr);
    } on EHSiteException catch (e) {
      return _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message.tr);
    }

    if (!_isCurrent(attempt)) {
      return null;
    }
    final data = gallery.toGalleryDownloadedData();
    final downloadUrl = _downloadUrlFor(data, image);
    image.path = DownloadPathResolver.computeImageDownloadRelativePath(data, downloadUrl, serialNo);
    image.downloadStatus = DownloadStatus.downloading;

    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt)) {
        return null;
      }
      await _service._putImageInDatabase(image, serialNo, gallery.gid);
      gallery.upsertImage(serialNo, image);
      _service._publishImageChange(gallery, serialNo);
      attempt.refreshUrl = false;
      attempt.reloadKey = null;
      log.download('Parse image URL success, index: $serialNo, URL: $downloadUrl');
      return _GalleryPageStage.transfer;
    });
  }

  static Future<GalleryImage> _requestImageForDownload(
    GalleryThumbnail thumbnail,
    int serialNo, {
    required CancelToken cancelToken,
    required bool useCacheIfAvailable,
    String? reloadKey,
  }) =>
      ehRequest.requestImagePage(
        thumbnail.replacedMPVHref(serialNo + 1),
        reloadKey: reloadKey,
        cancelToken: cancelToken,
        useCacheIfAvailable: useCacheIfAvailable,
        parser: EHSpiderParser.imagePage2GalleryImage,
      );

  Future<_GalleryPageStage?> _transfer(_GalleryPageAttempt attempt) async {
    final serialNo = attempt.serialNo;
    final image = gallery.imageAtSync(serialNo)!;
    if (gallery.oldVersionGalleryUrl != null && await _service._upgradeMigrator.tryCopyImage(this, attempt, image.imageHash)) {
      return null;
    }
    if (!_isCurrent(attempt)) {
      return null;
    }
    if (image.downloadStatus != DownloadStatus.downloading) {
      final updated = await _service._mutateQueue(gallery.gid, pageWrite: true, () async {
        return _isCurrent(attempt) && await _service._updateImageStatus(gallery, image, serialNo, DownloadStatus.downloading);
      });
      if (!updated || !_isCurrent(attempt)) {
        return null;
      }
    }

    final data = gallery.toGalleryDownloadedData();
    final downloadUrl = _downloadUrlFor(data, image);
    final destination = DownloadPathResolver.computeImageDownloadAbsolutePath(data, downloadUrl, serialNo);
    final cachedImage = await getCachedImageFile(downloadUrl);
    if (!_isCurrent(attempt)) {
      return null;
    }
    if (cachedImage != null && cachedImage.existsSync()) {
      log.debug('Download image from cache, gallery: ${gallery.gid}, serialNo: $serialNo');
      if (await _copyImage(attempt, image, cachedImage, destination)) {
        return null;
      }
      if (!_isCurrent(attempt)) {
        return null;
      }
    }

    final staged = _StagedGalleryImage();
    final token = attempt.cancelToken;
    final speed = gallery.speedComputer;
    try {
      final Response response;
      try {
        response = await retry(
          () => ehRequest.download(
            url: downloadUrl,
            path: staged.file.path,
            receiveTimeout: 3 * 60 * 1000,
            cancelToken: token,
            onReceiveProgress: (count, total) {
              if (!token.isCancelled) {
                speed.updateProgress(count, total, serialNo);
              }
            },
          ),
          maxAttempts: _maxRetryTimes,
          // A 403 or a transfer without any bytes is a sign to re-parse the URL.
          retryIf: (e) =>
              _isCurrent(attempt) &&
              _canRetryRequest(e) &&
              (e as DioException).response?.statusCode != 403 &&
              speed.getImageDownloadedBytes(serialNo) > 0,
          onRetry: (e) {
            log.download('Download ${gallery.title} image: $serialNo failed, retry. Reason: ${(e as DioException).errorMsg}. URL: $downloadUrl');
            speed.resetProgress(serialNo);
          },
        );
      } on DioException catch (e) {
        if (!_canRetryRequest(e) || !_isCurrent(attempt)) {
          return null;
        }
        log.download('Download ${gallery.title} image: $serialNo failed, try re-parse. Reason: ${e.errorMsg}. URL: $downloadUrl');
        return await _reParse(attempt, image);
      } on EHSiteException catch (e) {
        return await _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message);
      }

      if (!_isCurrent(attempt)) {
        return null;
      }
      final htmlResponse = response.headers[Headers.contentTypeHeader]?.any((type) => type.toLowerCase().startsWith('text/html')) ?? false;
      if (!response.isRedirect && htmlResponse) {
        final exception = EHImageExceptionMatcher.match(staged.file.readAsStringSync());
        log.error('Download ${gallery.title} image: $serialNo failed: $exception');
        if (exception?.operation == EHImageExceptionAfterOperation.reParse) {
          return await _reParse(attempt, image);
        }
        return await _pause(
          attempt,
          pauseAll: exception?.operation == EHImageExceptionAfterOperation.pauseAll,
          message: exception?.message ?? 'downloadFailed'.tr,
        );
      }

      if (await _commitImage(attempt, image, staged, destination)) {
        log.download('Download ${gallery.title} image: $serialNo success');
      }
      return null;
    } finally {
      staged.discard();
    }
  }

  Future<_GalleryPageStage?> _reParse(_GalleryPageAttempt attempt, GalleryImage image) {
    final serialNo = attempt.serialNo;
    attempt.refreshUrl = true;
    attempt.reloadKey = image.reloadKey;
    gallery.speedComputer.resetProgress(serialNo);
    final wasRefreshed = attempt.refreshedAfterTransfer;
    attempt.refreshedAfterTransfer = true;
    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt)) {
        return null;
      }
      await GalleryImageDao.deleteImage(gallery.gid, serialNo);
      gallery.clearImage(serialNo);
      _service._publishImageChange(gallery, serialNo);
      final next = _nextStage(attempt);
      return wasRefreshed ? _continueInBackground(attempt, next) : next;
    });
  }

  Future<_GalleryPageStage?> _pause(_GalleryPageAttempt attempt, {required bool pauseAll, required String message}) async {
    if (_isCurrent(attempt)) {
      await _service._pauseOnSiteError(gallery: gallery, pauseAll: pauseAll, message: message);
    }
    return null;
  }

  Future<bool> _copyImage(
    _GalleryPageAttempt attempt,
    GalleryImage image,
    io.File source,
    String destination, {
    bool insert = false,
    Future<void> Function()? onStored,
  }) async {
    final staged = _StagedGalleryImage();
    try {
      try {
        await source.copy(staged.file.path);
      } on io.FileSystemException catch (error, stack) {
        log.error('Copy gallery image failed', error, stack);
        return false;
      }
      return await _commitImage(attempt, image, staged, destination, insert: insert, onStored: onStored);
    } finally {
      staged.discard();
    }
  }

  Future<bool> _commitImage(
    _GalleryPageAttempt attempt,
    GalleryImage image,
    _StagedGalleryImage staged,
    String destination, {
    bool insert = false,
    Future<void> Function()? onStored,
  }) {
    if (!_isCurrent(attempt)) {
      return Future.value(false);
    }
    final serialNo = attempt.serialNo;
    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt) || gallery.downloadProgress.hasDownloaded[serialNo] || staged.root != downloadSetting.downloadPath.value) {
        return false;
      }

      staged.publish(destination);
      if (insert) {
        image.downloadStatus = DownloadStatus.downloaded;
        await _service._putImageInDatabase(image, serialNo, gallery.gid);
        gallery.upsertImage(serialNo, image);
        _service._publishImageChange(gallery, serialNo);
      } else if (!await _service._updateImageStatus(gallery, image, serialNo, DownloadStatus.downloaded)) {
        return false;
      }
      try {
        if (onStored != null) {
          await onStored();
        }
      } finally {
        await _service._updateProgressAfterImageDownloaded(gallery, serialNo);
      }
      return true;
    });
  }
}
