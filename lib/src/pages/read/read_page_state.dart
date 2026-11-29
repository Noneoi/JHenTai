import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:jhentai/src/mixin/scroll_status_listener_state.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../model/gallery_image.dart';
import '../../model/gallery_image_page_url.dart';
import '../../model/gallery_thumbnail.dart';
import '../../model/thumbnail_group.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../setting/read_setting.dart';
import '../../widget/loading_state_indicator.dart';

class ReadPageState with ScrollStatusListerState {
  /// gallery info
  final ReadPageInfo readPageInfo;
  final _visibleImageIndices = ValueNotifier<List<int>>(const []);

  /// Original page indices in reading order, including visible placeholders.
  ValueListenable<List<int>> get visibleImageIndices => _visibleImageIndices;

  void updateVisibleImageIndices(List<int> indices) {
    if (!listEquals(indices, _visibleImageIndices.value)) {
      _visibleImageIndices.value = List.unmodifiable(indices);
    }
  }

  void dispose() {
    _visibleImageIndices.dispose();
    focusNode.dispose();
  }

  GalleryDownloadInfo? get downloadGallery => readPageInfo.mode == ReadMode.downloaded ? readPageInfo.downloadGallery : null;

  /// Deleting and adding the same GID creates a different download task.
  GalleryDownloadInfo? get currentDownload {
    final gallery = downloadGallery;
    return gallery != null && identical(galleryDownloadService.galleryDownloadInfos[readPageInfo.gid], gallery) ? gallery : null;
  }

  GalleryImagePageUrl? originalPageUrl(int index) {
    final gid = readPageInfo.gid;
    if (gid == null || gid <= 0 || index < 0 || index >= readPageInfo.pageCount) {
      return null;
    }
    final gallery = Uri.tryParse(readPageInfo.galleryUrl ?? '');
    final isEH = switch (gallery?.host) {
      'e-hentai.org' => true,
      'exhentai.org' => false,
      _ => null,
    };
    final pageNo = index + 1;
    for (final thumbnail in [thumbnails[index], downloadGallery?.imageHrefs.elementAtOrNull(index)]) {
      if (thumbnail == null || (isEH == null && thumbnail.href.startsWith('/'))) {
        continue;
      }
      final link = thumbnail.pageUrl(pageNo, relativeToEH: isEH ?? true);
      if (link != null && link.gid == gid) {
        return link;
      }
    }
    final token = GalleryImagePageUrl.tokenFromHash(images.elementAtOrNull(index)?.imageHash);
    if (token == null ||
        isEH == null ||
        gallery?.scheme != 'https' ||
        gallery?.pathSegments.elementAtOrNull(0) != 'g' ||
        gallery?.pathSegments.elementAtOrNull(1) != gid.toString()) {
      return null;
    }
    return GalleryImagePageUrl(isEH: isEH, gid: gid, imageToken: token, pageNo: pageNo);
  }

  /// property used for parsing and loading
  late final thumbnailGroups = readPageInfo.thumbnailGroups ?? GalleryThumbnailGroups(readPageInfo.gid!, readPageInfo.pageCount);
  int get thumbnailsCountPerPage => thumbnailGroups.firstGroupSize ?? SiteSetting.thumbnailsCountPerPage.value;
  late List<GalleryThumbnail?> thumbnails;

  late List<GalleryImage?> _images = List.filled(readPageInfo.pageCount, null);

  /// A download reader observes the same task for its whole lifetime.
  List<GalleryImage?> get images => downloadGallery?.images ?? _images;

  /// Write access for online mode (parse / reload). Downloaded mode is
  /// read-only from the read page's perspective — mutations go through
  /// the download service.
  set images(List<GalleryImage?> value) => _images = value;

  late List<LoadingState> parseImageHrefsStates;
  late List<LoadingState> parseImageUrlStates;
  late List<Size?> imageContainerSizes;
  String? parseImageHrefErrorMsg;
  late List<String?> parseImageUrlErrorMsg;

  bool autoMode = false;
  bool isMenuOpen = false;
  bool showTapZoneGuide = false;

  /// Shown when user turns page beyond the first or last page, null if hidden
  SwitchGalleryHint? switchGalleryHint;
  Battery battery = Battery();
  int batteryLevel = 100;
  bool useSuperResolution = false;
  bool displayFirstPageAlone = readSetting.displayFirstPageAlone.value;
  FocusNode focusNode = FocusNode();

  late Size displayRegionSize;

  final ItemPositionsListener thumbnailPositionsListener = ItemPositionsListener.create();
  final ItemScrollController thumbnailsScrollController = ItemScrollController();
  final ScrollOffsetController thumbnailsScrollOffsetController = ScrollOffsetController();

  ReadPageState(this.readPageInfo) {
    // A shorter copy of the same gallery can share a resume position past its last image.
    final lastIndex = readPageInfo.pageCount - 1;
    if (lastIndex >= 0) {
      readPageInfo.initialIndex = readPageInfo.initialIndex.clamp(0, lastIndex);
      readPageInfo.currentImageIndex = readPageInfo.currentImageIndex.clamp(0, lastIndex);
    }
    thumbnails = List.generate(readPageInfo.pageCount, (_) => null, growable: true);

    if (readPageInfo.mode == ReadMode.online) {
      for (final group in thumbnailGroups.loaded) {
        addThumbnails(group.images);
      }
      addThumbnails(readPageInfo.resolvedThumbnails ?? const []);
    }

    if (readPageInfo.mode == ReadMode.archive || readPageInfo.mode == ReadMode.local) {
      _images = readPageInfo.images!.cast<GalleryImage?>();
    }

    parseImageHrefsStates = List.generate(readPageInfo.pageCount, (_) => LoadingState.idle);
    parseImageUrlStates = List.generate(readPageInfo.pageCount, (_) => LoadingState.idle);
    imageContainerSizes = List.generate(readPageInfo.pageCount, (_) => null);
    parseImageUrlErrorMsg = List.generate(readPageInfo.pageCount, (_) => null);
    parseImageUrlErrorMsg = List.generate(readPageInfo.pageCount, (_) => null);

    useSuperResolution = readPageInfo.useSuperResolution;
  }

  void addThumbnails(Iterable<NumberedThumbnail> images) {
    for (final image in images) {
      if (image.imageIndex >= 0 && image.imageIndex < thumbnails.length) {
        thumbnails[image.imageIndex] = image.thumbnail;
      }
    }
  }
}

class SwitchGalleryHint {
  /// Switch to the next gallery or the previous one
  final bool next;

  /// Null if there is no more gallery in that direction
  final AdjacentGallery? gallery;

  const SwitchGalleryHint({required this.next, this.gallery});
}
