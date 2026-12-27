part of 'gallery_download_service.dart';

/// Reuses matching images from an earlier gallery version. Copies use the
/// current page attempt so they cannot race a retry or a replacement gallery.
class _GalleryUpgradeMigrator {
  final GalleryDownloadService _service;

  _GalleryUpgradeMigrator(this._service);

  Future<void> copyImageInfosFromImageHashes(_GalleryDownloadTaskRunner runner, List<String> imageHashes) async {
    final oldGallery = await _loadPreviousGallery(runner.gallery);
    if (oldGallery == null) {
      return;
    }

    for (int serialNo = 0; serialNo < runner.gallery.pageCount && runner._runIsCurrent && !runner._isDraining; serialNo++) {
      final attempt = runner._newImageAttempt(serialNo);
      if (attempt == null) {
        continue;
      }
      try {
        await _copyMatchingImage(runner, attempt, oldGallery, imageHashes[serialNo]);
      } finally {
        runner._finish(attempt);
      }
    }
  }

  Future<bool> tryCopyImage(_GalleryDownloadTaskRunner runner, _GalleryPageAttempt attempt, String? imageHash) async {
    if (imageHash == null) {
      return false;
    }
    final oldGallery = await _loadPreviousGallery(runner.gallery);
    return oldGallery != null && runner._isCurrent(attempt) && await _copyMatchingImage(runner, attempt, oldGallery, imageHash);
  }

  Future<GalleryDownloadInfo?> _loadPreviousGallery(GalleryDownloadInfo gallery) async {
    // All page copies share the source until this work finishes or is cancelled.
    final work = gallery._downloadWork;
    if (work == null) {
      return null;
    }
    final source = work.upgradeSource;
    if (source != null && !_service._taskHasBeenRemoved(source)) {
      if (source.images == null) {
        await source.ensureImagesLoaded(retained: true);
      }
      return source;
    }
    work.releaseUpgradeSource();
    final previous = work.upgradeSource = _service.galleries.firstWhereOrNull((candidate) => candidate.galleryUrl == gallery.oldVersionGalleryUrl);
    await previous?.retainImages(owner: 'GalleryUpgrade');
    return previous;
  }

  Future<bool> _copyMatchingImage(
    _GalleryDownloadTaskRunner runner,
    _GalleryPageAttempt attempt,
    GalleryDownloadInfo oldGallery,
    String imageHash,
  ) async {
    final oldSerialNo = oldGallery.images?.firstIndexWhereOrNull((image) => image?.imageHash == imageHash);
    if (oldSerialNo == null) {
      return false;
    }
    final oldImage = oldGallery.imageAtSync(oldSerialNo);
    if (oldImage?.downloadStatus != DownloadStatus.downloaded || oldImage?.path == null) {
      return false;
    }
    final gallery = runner.gallery;
    final serialNo = attempt.serialNo;
    final source = attempt.source;
    if (source?.sourceRevision != null || oldGallery.downloadOriginalImage != gallery.downloadOriginalImage) {
      return false;
    }
    final oldData = oldGallery.toGalleryDownloadedData();
    final newData = gallery.toGalleryDownloadedData();
    final oldPage = oldGallery._rowForImage(oldSerialNo, oldImage!);
    final oldExtension = path.extension(oldPage.path).toLowerCase();
    if (source != null && (source.imageHash != imageHash || path.extension(source.path).toLowerCase() != oldExtension)) {
      return false;
    }
    final existing = source == null ? null : gallery.imageAtSync(serialNo);
    final image = existing ?? oldImage.copyWith(
      path: path.relative(
        path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(newData), '$serialNo$oldExtension'),
        from: pathService.getVisibleDir().path,
      ),
    );
    log.download('Copy old image, new serialNo: $serialNo');
    return runner._reuseImage(
      attempt,
      image,
      io.File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(oldPage.path)),
      DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(image.path!),
      insert: existing == null,
      copySourceIsCurrent: () async =>
          await GalleryDao.selectGallery(oldPage.gid, taskId: oldGallery.taskId) != null &&
          await GalleryImageDao.selectImage(oldPage.gid, oldSerialNo) == oldPage,
      onStored: () => superResolutionService.copyImageInfo(oldData, newData, oldSerialNo, serialNo),
    );
  }
}
