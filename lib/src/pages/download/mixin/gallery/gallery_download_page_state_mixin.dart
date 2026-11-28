import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';

import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'gallery_download_selection.dart';

mixin GalleryDownloadPageStateMixin on MultiSelectDownloadPageStateMixin implements Scroll2TopStateMixin {
  DownloadStatus? statusFilter;
  final GalleryDownloadSelection selection = GalleryDownloadSelection();

  @override
  Set<int> get selectedGids => usesMacosDownloadSelection ? selection.gids : super.selectedGids;

  bool matchesStatus(GalleryDownloadInfo gallery) => statusFilter == null || gallery.downloadProgress.downloadStatus == statusFilter;
}
