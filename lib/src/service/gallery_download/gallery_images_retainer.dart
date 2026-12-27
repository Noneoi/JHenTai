import 'package:get/get_state_manager/src/simple/get_controllers.dart';

import 'gallery_download_service.dart';

/// Each operation releases the same task it acquired, even if another task
/// takes over its GID. Closing the controller also releases pending reads.
mixin GalleryImagesRetainer on GetxController {
  final _retained = <GalleryDownloadInfo>[];

  Future<GalleryDownloadInfo?> retainGalleryImages(int gid) async {
    final gallery = galleryDownloadService.galleryDownloadInfos[gid];
    if (gallery == null || isClosed) {
      return null;
    }
    _retained.add(gallery);
    try {
      await gallery.retainImages(owner: runtimeType.toString());
      if (!isClosed && identical(galleryDownloadService.galleryDownloadInfos[gid], gallery) && gallery.images != null) {
        return gallery;
      }
    } catch (_) {
      releaseGalleryImages(gallery);
      rethrow;
    }
    releaseGalleryImages(gallery);
    return null;
  }

  void releaseGalleryImages(GalleryDownloadInfo gallery, {bool evictIfComplete = true}) {
    if (_retained.remove(gallery)) {
      gallery.releaseImages(owner: runtimeType.toString(), evictIfComplete: evictIfComplete);
    }
  }

  @override
  void onClose() {
    for (final gallery in _retained) {
      gallery.releaseImages(owner: runtimeType.toString());
    }
    _retained.clear();
    super.onClose();
  }
}
