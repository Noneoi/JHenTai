import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../../model/detail_page_info.dart';
import '../../model/gallery_image_page_url.dart';
import '../../model/thumbnail_group.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/tag_translation_service.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/route_util.dart';
import '../details/details_page_logic.dart';
import '../details/gallery_detail_loader.dart';

class GalleryImagePageArgument {
  final GalleryImagePageUrl galleryImagePageUrl;

  // The previous reader owns singleton layout controllers until its exit animation finishes.
  final Future<void>? readerClosed;

  const GalleryImagePageArgument({required this.galleryImagePageUrl, this.readerClosed});
}

/// Keep the source comment or search screen below the link, including in the right column.
void openGalleryImageLink(GalleryImagePageUrl link) {
  final root = Get.routing.route;
  Future<void>? readerClosed = FullScreenPageObserver.readerClosed;
  if (root is TransitionRoute && root.isCurrent && root.settings.name == Routes.read) {
    readerClosed = root.completed;
    backRoute(currentRoute: Routes.read);
  }

  final top = currentRightRoute;
  final args = top?.settings.arguments;
  if (args is GalleryImagePageArgument) {
    readerClosed ??= args.readerClosed;
  }
  final next = GalleryImagePageArgument(galleryImagePageUrl: link, readerClosed: readerClosed);
  final pending = args is GalleryImagePageArgument ? args.galleryImagePageUrl : args is LinkedDetailsPageArgument ? args.pendingRead?.page : null;
  final replacingReader = readerClosed != null && args is LinkedDetailsPageArgument;
  if (top?.isCurrent == true && (pending != null || replacingReader)) {
    if (pending?.url != link.url || replacingReader) {
      offRoute(Routes.imagePage, arguments: next, preventDuplicates: false);
    }
    return;
  }
  toRoute(Routes.imagePage, arguments: next, offAllBefore: false, preventDuplicates: false);
}

Future<LinkedDetailsPageArgument?> resolveGalleryImageLink(GalleryImagePageUrl link, CancelToken cancelToken) async {
  if (link.pageNo < 1) {
    return null;
  }

  final download = galleryDownloadService.galleryDownloadInfos[link.gid];
  final target = await ehRequest.requestImagePage(link.url, parser: EHSpiderParser.imagePage2LinkTarget, cancelToken: cancelToken);
  if (cancelToken.isCancelled ||
      target == null ||
      target.gallery.gid != link.gid ||
      (target.pageNo != null && target.pageNo != link.pageNo) ||
      (target.imageHash != null && !target.imageHash!.startsWith(link.imageToken)) ||
      (target.pageNo == null && target.imageHash == null)) {
    return null;
  }

  final info = (await loadGalleryDetails(target.gallery, cancelToken: cancelToken)).info;
  if (cancelToken.isCancelled || info.galleryDetails.galleryUrl.gid != link.gid || info.galleryDetails.galleryUrl.token != target.gallery.token) {
    return null;
  }
  final detail = info.galleryDetails;
  final index = link.pageNo - 1;
  if (!identical(download, galleryDownloadService.galleryDownloadInfos[link.gid]) ||
      index >= detail.pageCount ||
      detail.thumbnails.length > detail.pageCount ||
      (download != null && (download.gid != link.gid || index >= download.pageCount || download.token != detail.galleryUrl.token))) {
    return null;
  }

  ThumbnailGroup? linkedGroup;
  final first = detail.thumbnails;
  if (index < first.length) {
    if (!link.matchesThumbnail(first[index])) {
      return null;
    }
  } else if (download == null) {
    // The reader needs this group to open a distant page. Pass it along with the first group.
    if (first.isEmpty) {
      return null;
    }
    final groupIndex = index ~/ first.length;
    final response = await ehRequest.requestDetailPage<DetailPageInfo>(
      galleryUrl: detail.galleryUrl.url,
      thumbnailsPageIndex: groupIndex,
      parser: EHSpiderParser.detailPage2RangeAndThumbnails,
      cancelToken: cancelToken,
    );
    final start = response.imageNoFrom;
    final end = response.imageNoTo;
    if (cancelToken.isCancelled || response.currentPageNo != groupIndex + 1 || groupIndex >= response.pageCount ||
        start < 0 || start > index || end < index || end >= detail.pageCount || response.imageCount != detail.pageCount ||
        response.thumbnails.length != end - start + 1 || !link.matchesThumbnail(response.thumbnails[index - start])) {
      return null;
    }
    linkedGroup = detail.rememberThumbnailGroup(groupIndex, response);
  }
  await tagTranslationService.translateTagsIfNeeded(detail.tags);
  if (cancelToken.isCancelled) {
    return null;
  }
  DetailsPageLogic.colorWatchedTags(detail.tags);
  return LinkedDetailsPageArgument(link, info, linkedGroup: linkedGroup, download: download);
}
