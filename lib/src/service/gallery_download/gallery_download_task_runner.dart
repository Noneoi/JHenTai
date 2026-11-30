part of 'gallery_download_service.dart';

enum _GalleryPageStage { href, url, transfer }

/// Rolls back the uncommitted page row when the file cannot be published.
class _PagePublicationRejected implements Exception {
  const _PagePublicationRejected();
}

class _GalleryCopySourceChanged implements Exception {
  const _GalleryCopySourceChanged();
}

/// Preserves pending work when a draining stage would start another request.
class _GalleryStageDeferred implements Exception {
  const _GalleryStageDeferred();
}

/// Tracks one queued or running attempt, including its next parser/transfer stage.
class _GalleryPageAttempt {
  final int serialNo;
  ImageData? source;
  bool prioritized;
  bool refreshUrl;
  bool refreshedAfterTransfer = false;
  String? reloadKey;
  _GalleryWorkItem? task;
  CancelToken? _cancelToken;

  _GalleryPageAttempt(this.serialNo, this.source, {this.prioritized = false, this.refreshUrl = false, this.reloadKey});

  CancelToken get cancelToken => _cancelToken ??= CancelToken();

  void cancel() => _cancelToken?.cancel();
}

class _GalleryDownloadTaskRunner {
  static const int _maxRetryTimes = 5;
  static const int _maxRetryTimes4FetchImageHashes = 3;

  final GalleryDownloadService _service;
  final GalleryDownloadInfo gallery;
  final CancelToken _galleryToken;
  final GalleryDownloadRun _downloadRun;

  _GalleryDownloadTaskRunner(this._service, this.gallery)
      : _galleryToken = gallery.cancelToken,
        _downloadRun = gallery._downloadRun;

  bool get _runIsCurrent =>
      !_service._downloadClosed &&
      !_galleryToken.isCancelled &&
      _downloadRun.attempt == gallery._downloadAttempt &&
      _service._liveInfoOrSkip(gallery, DownloadStatus.downloading) != null;

  bool _isCurrent(_GalleryPageAttempt attempt) => _runIsCurrent && identical(gallery._pageAttempts?[attempt.serialNo], attempt);

  Future<bool> _isPersistedRunActive() async =>
      await GalleryDao.selectGalleryForRun(gallery.gid, _downloadRun, status: DownloadStatus.downloading.index) != null;

  Future<({ImageData? page})?> _readCurrentPage(_GalleryPageAttempt attempt) =>
      GalleryImageDao.selectPageForRun(gallery.gid, attempt.serialNo, _downloadRun, DownloadStatus.downloading.index);

  Future<bool> _isPersistedPageCurrent(_GalleryPageAttempt attempt, {bool completed = false}) async {
    final current = await _readCurrentPage(attempt);
    if (current == null || !_isCurrent(attempt)) {
      return false;
    }
    final page = current.page;
    final expected = attempt.source;
    return expected == null
        ? page == null
        : page != null &&
            (page.downloadStatusIndex == DownloadStatus.downloaded.index) == completed &&
            GalleryImageDao.sameSource(page, expected);
  }

  Future<bool> _canRetryPageRequest(_GalleryPageAttempt attempt, Object error) async =>
      _canRetryRequest(error) && _isCurrent(attempt) && await _isPersistedPageCurrent(attempt);

  /// Protects occasional writes without a conditional image row of their own.
  Future<bool> _writeForCurrentRun(Future<void> Function() write, {_GalleryPageAttempt? attempt, bool completedPage = false}) async {
    final db = appDb;
    return db.transaction(() async {
      await _reserveGalleryQueueWriter(db);
      final current = attempt == null
          ? await _isPersistedRunActive() && _runIsCurrent
          : await _isPersistedPageCurrent(attempt, completed: completedPage);
      if (!current) {
        return false;
      }
      await write();
      return true;
    });
  }

  bool get _isDraining => gallery._downloadWork?.draining ?? false;

  void _deferIfDraining() {
    if (_isDraining) {
      throw const _GalleryStageDeferred();
    }
  }

  Future<void> downloadGallery() async {
    if (!_runIsCurrent || !await _isPersistedRunActive() || !_runIsCurrent) {
      return;
    }
    await gallery.ensureImagesLoaded();
    if (!_runIsCurrent) {
      return;
    }

    final progress = gallery.downloadProgress;
    if (gallery.pageCount > 0 && progress.curCount == gallery.pageCount && progress.hasDownloaded.every((downloaded) => downloaded)) {
      await _service._mutateQueue(gallery.gid, pageWrite: true, () async {
        if (_runIsCurrent) {
          await _service._finishGalleryIfComplete(gallery, _downloadRun);
        }
      });
      return;
    }

    try {
      if (gallery._checkComicInfoOnStart) {
        final directory = DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery.toGalleryDownloadedData());
        if (!io.File(path.join(directory, 'ComicInfo.xml')).existsSync()) {
          await _service._generateComicInfoInDisk(gallery, run: _downloadRun, cancelToken: _galleryToken);
        }
        if (!_runIsCurrent) {
          return;
        }
        gallery._checkComicInfoOnStart = false;
      }

      _deferIfDraining();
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
      _deferIfDraining();
    } on _GalleryStageDeferred {
      if (_runIsCurrent) {
        _service._submitGalleryDownloadTask(gallery);
      }
      return;
    }

    for (int serialNo = 0; serialNo < gallery.pageCount && _runIsCurrent; serialNo++) {
      final attempt = _newImageAttempt(serialNo);
      if (attempt != null) {
        _submit(attempt, _nextStage(attempt));
      }
    }
    _checkCompletionAfterPageRace();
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
        () {
          _deferIfDraining();
          return jhRequest.requestGalleryImageHashes(
            gid: gallery.gid,
            token: gallery.token,
            cancelToken: _galleryToken,
            parser: JHResponseParser.commonParse,
          );
        },
        retryIf: _canRetryRequest,
        onRetry: (e) => log.download('Failed to fetch image hashes, retry. Reason: ${(e as DioException).message}'),
        maxAttempts: _maxRetryTimes4FetchImageHashes,
      );
      if (!_runIsCurrent || !response.isSuccess) {
        return [];
      }

      final hashes = FetchImageHashesVO.fromResponse(response.data).hashes;
      final saved = await _writeForCurrentRun(() async {
        await localConfigService.write(configKey: ConfigEnum.galleryImageHash, subConfigKey: gallery.gid.toString(), value: jsonEncode(hashes));
      });
      return saved ? hashes : [];
    } on _GalleryStageDeferred {
      rethrow;
    } catch (e, stack) {
      log.error('Failed to fetch image hashes', e, stack);
      return [];
    }
  }

  _GalleryPageAttempt? _newImageAttempt(int serialNo) {
    if (!_runIsCurrent || gallery.imageAtSync(serialNo)?.downloadStatus == DownloadStatus.downloaded || gallery._pageAttempts?[serialNo] != null) {
      return null;
    }
    final attempt = _GalleryPageAttempt(serialNo, gallery._pageRow(serialNo));
    (gallery._pageAttempts ??= {})[serialNo] = attempt;
    return attempt;
  }

  void replaceImageAttempt(int serialNo, {bool prioritize = false, bool refreshUrl = false, String? reloadKey}) {
    final previous = gallery._pageAttempts?[serialNo];
    final attempt = _GalleryPageAttempt(
      serialNo,
      null,
      prioritized: prioritize,
      refreshUrl: refreshUrl || (previous?.refreshUrl ?? false),
      reloadKey: reloadKey ?? previous?.reloadKey ?? gallery.imageAtSync(serialNo)?.reloadKey,
    );
    (gallery._pageAttempts ??= {})[serialNo] = attempt;
    previous?.cancel();
    gallery._speedComputer?.resetProgress(serialNo);
    _submit(attempt, null);
    if (previous?.task case final task?) {
      _service._downloadQueue.cancelItem(gallery, task);
    }
  }

  void _finish(_GalleryPageAttempt attempt) {
    final attempts = gallery._pageAttempts;
    if (!identical(attempts?[attempt.serialNo], attempt)) {
      return;
    }
    attempts!.remove(attempt.serialNo);
    if (attempts.isEmpty) {
      gallery._pageAttempts = null;
      if (attempt.task != null) {
        _checkCompletionAfterPageRace();
      }
    }
    if (attempt.prioritized && !_service._downloadClosed) {
      _service.update(['${_service.downloadImageId}::${gallery.gid}::${attempt.serialNo}']);
    }
  }

  void _checkCompletionAfterPageRace() {
    if (!_runIsCurrent || gallery._pageAttempts != null || !gallery._checkCompletionAfterPageRace) {
      return;
    }
    gallery._checkCompletionAfterPageRace = false;
    // Two instances can each have finished different pages in the same run.
    // Only a rejected page write needs a final check beyond the local count.
    _service._downloadQueue.submit(gallery, 0, () => _service._mutateQueue(gallery.gid, pageWrite: true, () async {
          if (_runIsCurrent) {
            await _service._finishGalleryIfComplete(gallery, _downloadRun, reconcilePages: true);
          }
        }));
  }

  Future<void> _refreshAfterRejectedPage(_GalleryPageAttempt attempt) async {
    if (!_isCurrent(attempt)) {
      return;
    }
    await _service._refreshDownloadFromDatabase(gallery, serialNo: attempt.serialNo);
    if (_isCurrent(attempt)) {
      gallery._checkCompletionAfterPageRace = true;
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
        if (!_isCurrent(attempt)) {
          return;
        }
        await gallery.ensureImagesLoaded();
        if (!_isCurrent(attempt)) {
          return;
        }
        final serialNo = attempt.serialNo;
        if (attempt.prioritized) {
          final current = await _readCurrentPage(attempt);
          if (!_isCurrent(attempt)) {
            return;
          }
          if (current == null || current.page != gallery._pageRow(serialNo)) {
            await _service._mutateQueue(gallery.gid, pageWrite: true, () => _refreshAfterRejectedPage(attempt));
            if (!_isCurrent(attempt)) {
              return;
            }
          }
        }
        if (gallery.imageAtSync(serialNo)?.downloadStatus == DownloadStatus.downloaded) {
          return;
        }
        attempt.source = gallery._pageRow(serialNo);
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

    attempt.task = _service._downloadQueue.submit(
      gallery,
      attempt.prioritized ? -1 : attempt.serialNo,
      task,
      onDone: (item) {
        if (identical(attempt.task, item)) {
          _finish(attempt);
        }
      },
    );
    if (attempt.task == null) {
      _finish(attempt);
    }
  }

  _GalleryPageStage _nextStage(_GalleryPageAttempt attempt) {
    final serialNo = attempt.serialNo;
    final source = attempt.source;
    if (!attempt.refreshUrl && source != null && _transferUrl(source).isNotEmpty) {
      return _GalleryPageStage.transfer;
    }
    if (source?.url.isEmpty == true && source?.originalImageUrl == null) {
      attempt.refreshUrl = true;
    }
    return gallery.imageHrefs[serialNo] == null ? _GalleryPageStage.href : _GalleryPageStage.url;
  }

  String _transferUrl(ImageData source) => gallery.downloadOriginalImage ? source.originalImageUrl ?? source.url : source.url;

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
    if (gallery._thumbnailAt(serialNo) != null) {
      return _GalleryPageStage.url;
    }
    int? requestedGroup;
    GalleryThumbnail? thumbnail;
    try {
      thumbnail = await GalleryThumbnailGroups(gallery.gid, gallery.pageCount).resolve(
        serialNo,
        gallery.thumbnailsCountPerPage,
        (index, {required refresh}) async {
          if (!_isCurrent(attempt)) {
            return null;
          }
          requestedGroup = index;
          final info = await retry(
            () {
              _deferIfDraining();
              return ehRequest.requestDetailPage(
                galleryUrl: gallery.galleryUrl,
                thumbnailsPageIndex: index,
                useCacheIfAvailable: !refresh,
                cancelToken: attempt.cancelToken,
                parser: EHSpiderParser.detailPage2RangeAndThumbnails,
              );
            },
            retryIf: (e) => _canRetryPageRequest(attempt, e),
            onRetry: (e) => log.download('Parse image hrefs failed, retry. Reason: ${(e as DioException).errorMsg}'),
            maxAttempts: _maxRetryTimes,
          );
          return _isCurrent(attempt) ? info : null;
        },
        refreshMissing: attempt.prioritized || attempt.refreshUrl,
        onLoaded: (group, info) {
          if (!_isCurrent(attempt)) {
            return;
          }
          final size = info.thumbnailsCountPerPage;
          if (size > 0) {
            gallery.thumbnailsCountPerPage = size;
          }
          for (final image in group.images) {
            if (image.imageIndex == serialNo) {
              gallery.imageHrefs[serialNo] = image.thumbnail;
            } else if (!attempt.prioritized) {
              gallery.imageHrefs[image.imageIndex] ??= image.thumbnail;
            }
          }
        },
      );
    } on _GalleryStageDeferred {
      return _GalleryPageStage.href;
    } on DioException catch (e) {
      return await _canRetryPageRequest(attempt, e) ? _continueInBackground(attempt, _GalleryPageStage.href) : null;
    } on EHSiteException catch (e) {
      return _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message);
    } on FormatException catch (error) {
      if (_isCurrent(attempt)) {
        log.download('Parse image href failed for gallery ${gallery.gid}, page ${serialNo + 1}: $error');
      }
    }

    if (!_isCurrent(attempt)) {
      return null;
    }
    if (thumbnail != null || gallery._thumbnailAt(serialNo) != null) {
      return _GalleryPageStage.url;
    }
    if (requestedGroup case final index?) {
      final current = await _writeForCurrentRun(
        () => ehRequest.removeCacheByGalleryUrlAndPage(gallery.galleryUrl, index),
        attempt: attempt,
      );
      if (!current) {
        return null;
      }
    }
    // A valid response can omit this original page. A later retry can fetch it again.
    if (_isCurrent(attempt) && attempt.prioritized) {
      toast('downloadPageUnavailable'.tr);
    }
    return null;
  }

  Future<_GalleryPageStage?> _parseUrl(_GalleryPageAttempt attempt) async {
    final serialNo = attempt.serialNo;
    final thumbnail = gallery._thumbnailAt(serialNo);
    if (thumbnail == null) {
      gallery.imageHrefs[serialNo] = null;
      return _GalleryPageStage.href;
    }
    if (!attempt.refreshUrl &&
        gallery.oldVersionGalleryUrl != null &&
        await _service._upgradeMigrator.tryCopyImage(this, attempt, thumbnail.originImageHash)) {
      return null;
    }
    if (!_isCurrent(attempt)) {
      return null;
    }

    final GalleryImage image;
    try {
      image = await retry(
        () {
          _deferIfDraining();
          return _requestImageForDownload(
            thumbnail,
            serialNo,
            galleryUrl: gallery.galleryUrl,
            reloadKey: attempt.reloadKey,
            cancelToken: attempt.cancelToken,
            useCacheIfAvailable: !(attempt.refreshUrl || attempt.prioritized),
          );
        },
        retryIf: (e) => _canRetryPageRequest(attempt, e),
        onRetry: (e) => log.download('Parse image URL failed, retry. Reason: ${(e as DioException).errorMsg}'),
        maxAttempts: _maxRetryTimes,
      );
    } on _GalleryStageDeferred {
      return _GalleryPageStage.url;
    } on DioException catch (e) {
      if (!await _canRetryPageRequest(attempt, e)) {
        return null;
      }
      attempt.refreshUrl = true;
      return _continueInBackground(attempt, _GalleryPageStage.url);
    } on EHParseException catch (e) {
      if (_isCurrent(attempt)) {
        await _writeForCurrentRun(
          () => ehRequest.removeCacheByUrl(thumbnail.replacedMPVHref(serialNo + 1, galleryUrl: gallery.galleryUrl)),
          attempt: attempt,
        );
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
    final expected = attempt.source;
    final parsed = image.copyWith(
      path: DownloadPathResolver.computeImageDownloadRelativePath(data, downloadUrl, serialNo),
      downloadStatus: DownloadStatus.downloading,
      downloadSourceRevision: expected == null ? null : (expected.sourceRevision ?? 0) + 1,
    );
    final page = gallery._rowForImage(serialNo, parsed);

    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt)) {
        return null;
      }
      if (!await _service._putImageInDatabase(page, expected, _downloadRun)) {
        await _refreshAfterRejectedPage(attempt);
        return null;
      }
      attempt.source = page;
      gallery.upsertImage(serialNo, parsed);
      _service._publishImageChange(gallery, serialNo, _downloadRun);
      attempt.refreshUrl = false;
      attempt.reloadKey = null;
      log.download('Parse image URL success, index: $serialNo, URL: $downloadUrl');
      return _GalleryPageStage.transfer;
    });
  }

  static Future<GalleryImage> _requestImageForDownload(
    GalleryThumbnail thumbnail,
    int serialNo, {
    required String galleryUrl,
    required CancelToken cancelToken,
    required bool useCacheIfAvailable,
    String? reloadKey,
  }) =>
      ehRequest.requestImagePage(
        thumbnail.replacedMPVHref(serialNo + 1, galleryUrl: galleryUrl),
        reloadKey: reloadKey,
        cancelToken: cancelToken,
        useCacheIfAvailable: useCacheIfAvailable,
        parser: EHSpiderParser.imagePage2GalleryImage,
      );

  Future<_GalleryPageStage?> _transfer(_GalleryPageAttempt attempt) async {
    final serialNo = attempt.serialNo;
    final source = attempt.source;
    final image = gallery.imageAtSync(serialNo);
    if (source == null || image == null) {
      return null;
    }
    if (source.sourceRevision == null &&
        gallery.oldVersionGalleryUrl != null &&
        await _service._upgradeMigrator.tryCopyImage(this, attempt, image.imageHash)) {
      return null;
    }
    if (!_isCurrent(attempt)) {
      return null;
    }
    if (image.downloadStatus != DownloadStatus.downloading) {
      final updated = await _service._mutateQueue(gallery.gid, pageWrite: true, () async {
        if (!_isCurrent(attempt)) {
          return false;
        }
        if (!await _service._saveImageStatusForTask(source, _downloadRun, DownloadStatus.downloading)) {
          await _refreshAfterRejectedPage(attempt);
          return false;
        }
        attempt.source = source.copyWith(downloadStatusIndex: DownloadStatus.downloading.index);
        image.downloadStatus = DownloadStatus.downloading;
        _service._publishImageChange(gallery, serialNo, _downloadRun);
        return true;
      });
      if (!updated || !_isCurrent(attempt)) {
        return null;
      }
    }

    final downloadUrl = _transferUrl(source);
    final root = downloadSetting.downloadPath.value;
    final destination = DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(source.path);
    if (!path.isWithin(path.normalize(root), path.normalize(destination))) {
      return null;
    }
    // A server can renew a URL without changing its text. Its old cached
    // response cannot stand in for the newly parsed source.
    final cachedImage = source.sourceRevision == null ? await getCachedImageFile(downloadUrl) : null;
    if (!_isCurrent(attempt) || root != downloadSetting.downloadPath.value) {
      return null;
    }
    if (cachedImage != null && cachedImage.existsSync()) {
      log.debug('Download image from cache, gallery: ${gallery.gid}, serialNo: $serialNo');
      if (await _reuseImage(attempt, image, cachedImage, destination)) {
        return null;
      }
      if (!_isCurrent(attempt) || root != downloadSetting.downloadPath.value) {
        return null;
      }
    }

    if (_isDraining) {
      return _GalleryPageStage.transfer;
    }
    final staged = _StagedGalleryImage.open(root, destination);
    final token = attempt.cancelToken;
    final speed = gallery.speedComputer;
    try {
      final Response response;
      var retrying = false;
      try {
        response = await retry(
          () {
            if (!_isCurrent(attempt) || root != downloadSetting.downloadPath.value || (retrying && !staged.isInCurrentAlbum)) {
              throw CancelException();
            }
            _deferIfDraining();
            if (retrying) {
              staged.reset();
            }
            retrying = true;
            return ehRequest.download<Response>(
              url: downloadUrl,
              path: staged.downloadPath,
              receiveTimeout: 3 * 60 * 1000,
              cancelToken: token,
              deleteOnError: false,
              onReceiveProgress: (count, total) {
                if (!token.isCancelled) {
                  speed.updateProgress(count, total, serialNo);
                }
              },
            );
          },
          maxAttempts: _maxRetryTimes,
          // A 403 or a failed transfer without any bytes should re-parse the URL.
          retryIf: (e) async =>
              _isCurrent(attempt) &&
              _canRetryRequest(e) &&
              (e as DioException).response?.statusCode != 403 &&
              speed.getImageDownloadedBytes(serialNo) > 0 &&
              await _isPersistedPageCurrent(attempt),
          onRetry: (e) {
            if (!_isCurrent(attempt)) {
              throw CancelException();
            }
            log.download('Download ${gallery.title} image: $serialNo failed, retry. Reason: ${(e as DioException).errorMsg}. URL: $downloadUrl');
            speed.resetProgress(serialNo);
          },
        );
      } on _GalleryStageDeferred {
        return _GalleryPageStage.transfer;
      } on DioException catch (e) {
        if (!_canRetryRequest(e) || !_isCurrent(attempt) || !staged.isInCurrentAlbum) {
          return null;
        }
        log.download('Download ${gallery.title} image: $serialNo failed, try re-parse. Reason: ${e.errorMsg}. URL: $downloadUrl');
        return await _reParse(attempt, image);
      } on EHSiteException catch (e) {
        return staged.isInCurrentAlbum ? await _pause(attempt, pauseAll: e.shouldPauseAllDownloadTasks, message: e.message) : null;
      }

      if (!_isCurrent(attempt)) {
        return null;
      }
      // A successful response must contain an entire page. Leave incomplete
      // transfers open for a later retry.
      if (response.statusCode == io.HttpStatus.partialContent || !staged.hasContents) {
        speed.resetProgress(serialNo);
        log.download('Download ${gallery.title} image: $serialNo has no complete response. URL: $downloadUrl');
        return null;
      }
      final htmlResponse = response.headers[Headers.contentTypeHeader]?.any((type) => type.toLowerCase().startsWith('text/html')) ?? false;
      if (!response.isRedirect && htmlResponse) {
        if (!staged.isInCurrentAlbum) {
          return null;
        }
        final exception = EHImageExceptionMatcher.match(staged.readAsString());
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

      if (await _commitImage(attempt, image, staged)) {
        log.download('Download ${gallery.title} image: $serialNo success');
      }
      return null;
    } finally {
      staged.discard();
    }
  }

  Future<_GalleryPageStage?> _reParse(_GalleryPageAttempt attempt, GalleryImage image) {
    final serialNo = attempt.serialNo;
    final source = attempt.source!;
    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt)) {
        return null;
      }
      final invalidated = await _service._invalidatePageSource(source, _downloadRun);
      if (invalidated == null) {
        await _refreshAfterRejectedPage(attempt);
        return null;
      }
      attempt.refreshUrl = true;
      attempt.reloadKey = image.reloadKey;
      gallery.speedComputer.resetProgress(serialNo);
      final wasRefreshed = attempt.refreshedAfterTransfer;
      attempt.refreshedAfterTransfer = true;
      attempt.source = invalidated;
      gallery._rememberInvalidatedPage(invalidated);
      _service._publishImageChange(gallery, serialNo, _downloadRun);
      final next = _nextStage(attempt);
      return wasRefreshed ? _continueInBackground(attempt, next) : next;
    });
  }

  Future<_GalleryPageStage?> _pause(_GalleryPageAttempt attempt, {required bool pauseAll, required String message}) async {
    if (!_isCurrent(attempt)) {
      return null;
    }
    await _service._pauseOnSiteError(
      gallery: gallery,
      run: _downloadRun,
      pauseAll: pauseAll,
      message: message,
      isCurrent: () => _isCurrent(attempt),
      isPageCurrent: () => _isPersistedPageCurrent(attempt),
    );
    return null;
  }

  /// Returns false when the copy failed and this attempt can use HTTP instead.
  Future<bool> _reuseImage(
    _GalleryPageAttempt attempt,
    GalleryImage image,
    io.File source,
    String destination, {
    bool insert = false,
    Future<bool> Function()? copySourceIsCurrent,
    Future<void> Function()? onStored,
  }) async {
    if (!_isCurrent(attempt)) {
      return true;
    }
    if (_isDraining) {
      return false;
    }
    final staged = _StagedGalleryImage.open(downloadSetting.downloadPath.value, destination);
    // Give a concurrent replacement the same protection during fallback as
    // during publication of a good copy.
    bool canUseHttp() => _isCurrent(attempt) && staged.isInCurrentAlbum && staged.destinationIsUnchanged;
    try {
      try {
        await staged.copyFrom(source);
      } on Object catch (error, stack) {
        if (error is! io.FileSystemException && error is! _RepairDiskFailure) {
          rethrow;
        }
        log.error('Copy gallery image failed', error, stack);
        return !canUseHttp();
      }
      if (!_isCurrent(attempt) || !staged.isInCurrentAlbum || !staged.hasContents || !await staged.hasReadableFrame(() => _isCurrent(attempt))) {
        return !canUseHttp();
      }
      try {
        await _commitImage(attempt, image, staged, insert: insert, copySourceIsCurrent: copySourceIsCurrent, onStored: onStored);
        return true;
      } on _GalleryCopySourceChanged {
        return !canUseHttp();
      }
    } finally {
      staged.discard();
    }
  }

  Future<bool> _commitImage(
    _GalleryPageAttempt attempt,
    GalleryImage image,
    _StagedGalleryImage staged, {
    bool insert = false,
    Future<bool> Function()? copySourceIsCurrent,
    Future<void> Function()? onStored,
  }) {
    if (!_isCurrent(attempt)) {
      return Future.value(false);
    }
    final serialNo = attempt.serialNo;
    final expected = attempt.source;
    final page = (insert ? gallery._rowForImage(serialNo, image) : expected!).copyWith(downloadStatusIndex: DownloadStatus.downloaded.index);
    if (!path.equals(staged.destination, DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(page.path))) {
      return Future.value(false);
    }
    return _service._mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!_isCurrent(attempt) || gallery.downloadProgress.hasDownloaded[serialNo] || staged.root != downloadSetting.downloadPath.value) {
        return false;
      }

      try {
        // Keep the conditional row write and rename under SQLite's writer
        // lock. A rejected publication rolls back the row.
        final committed = await _retryGalleryQueueWrite(
          () => appDb.transaction(() async {
            if (!_isCurrent(attempt)) {
              return false;
            }
            if (copySourceIsCurrent != null) {
              await _reserveGalleryQueueWriter(appDb);
              if (!await copySourceIsCurrent()) {
                throw const _GalleryCopySourceChanged();
              }
            }
            final rowSaved = insert
                ? await _service._putImageInDatabase(page, expected, _downloadRun)
                : await _service._saveImageStatusForTask(page, _downloadRun, DownloadStatus.downloaded);
            if (!rowSaved) {
              return false;
            }
            if (!_isCurrent(attempt) || staged.root != downloadSetting.downloadPath.value || !staged.publish()) {
              throw const _PagePublicationRejected();
            }
            return true;
          }),
          canRetry: () => !staged._published && _isCurrent(attempt),
        );
        if (!committed) {
          await _refreshAfterRejectedPage(attempt);
          return false;
        }
      } on _PagePublicationRejected {
        log.download('Gallery image destination or attempt changed, gid: ${gallery.gid}, page index: $serialNo');
        return false;
      }
      attempt.source = page;
      image.downloadStatus = DownloadStatus.downloaded;
      if (insert) {
        gallery.upsertImage(serialNo, image);
      }
      _service._publishImageChange(gallery, serialNo, _downloadRun);
      try {
        if (onStored != null) {
          await _writeForCurrentRun(() async {
            if (staged.isInCurrentAlbum && await copySourceIsCurrent!()) {
              await onStored();
            }
          }, attempt: attempt, completedPage: true);
        }
      } finally {
        await _service._updateProgressAfterImageDownloaded(gallery, serialNo, _downloadRun);
      }
      return true;
    });
  }
}
