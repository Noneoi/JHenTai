import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'gallery_download_selection.dart';

mixin GalleryDownloadPageStateMixin on MultiSelectDownloadPageStateMixin implements Scroll2TopStateMixin {
  DownloadStatus? statusFilter;
  GalleryReadStatus? readStatusFilter;
  final GalleryDownloadSelection selection = GalleryDownloadSelection();
  final _galleryReadProgress = <int, ({GalleryDownloadInfo gallery, GalleryReadProgress progress})>{};

  bool get hasActiveGalleryFilter => statusFilter != null || readStatusFilter != null;

  @override
  Set<int> get selectedGids => usesMacosDownloadSelection ? selection.gids : super.selectedGids;

  bool matchesStatus(GalleryDownloadInfo gallery) => statusFilter == null || gallery.downloadProgress.downloadStatus == statusFilter;

  bool matchesFilters(GalleryDownloadInfo gallery) =>
      matchesStatus(gallery) && (readStatusFilter == null || galleryReadProgress(gallery)?.status == readStatusFilter);

  GalleryReadProgress? galleryReadProgress(GalleryDownloadInfo gallery) {
    final entry = _galleryReadProgress[gallery.gid];
    return identical(entry?.gallery, gallery) && gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded ? entry?.progress : null;
  }

  GalleryReadProgress? removeGalleryReadProgress(int gid) => _galleryReadProgress.remove(gid)?.progress;

  GalleryReadProgress? storeGalleryReadProgress(GalleryDownloadInfo gallery, GalleryReadProgress progress) {
    final previous = _galleryReadProgress[gallery.gid];
    _galleryReadProgress[gallery.gid] = (gallery: gallery, progress: progress);
    return previous?.progress;
  }

  void clearGalleryReadProgress() => _galleryReadProgress.clear();
}
