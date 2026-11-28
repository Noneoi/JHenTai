import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:jhentai/src/model/gallery_count.dart';

import '../exception/eh_site_exception.dart';
import 'gallery.dart';
import 'search_config.dart';

enum FavoriteSortOrder { favoritedTime, publishedTime }

class GalleryPageInfo {
  final GalleryCount? totalCount;

  final FavoriteSortOrder? favoriteSortOrder;

  final List<Gallery> galleries;

  final String? prevGid;

  final String? nextGid;

  /// The site's cursor for opening the oldest page with `prev`.
  final String? lastGid;

  GalleryPageInfo({
    required this.galleries,
    this.favoriteSortOrder,
    this.totalCount,
    this.prevGid,
    this.nextGid,
    this.lastGid,
  });
}

/// Converts between list directions and the site's newest-first pages.
Future<GalleryPageInfo> fetchGalleryPageInPublishOrder({
  required PublishDateOrder order,
  required Future<GalleryPageInfo> Function({String? prevGid, String? nextGid, DateTime? seek}) fetchPage,
  String? prevGid,
  String? nextGid,
  DateTime? seek,
}) async {
  if (order == PublishDateOrder.newestFirst) {
    return fetchPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  var page = await fetchPage(prevGid: nextGid, nextGid: prevGid, seek: seek);
  if (prevGid == null && nextGid == null && seek == null) {
    final firstPage = page;
    final lastGid = firstPage.lastGid;
    if (lastGid != null) {
      page = await fetchPage(prevGid: lastGid);
    }
    if (page.nextGid != null || (firstPage.nextGid != null && page.galleries.isEmpty && page.prevGid == null)) {
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
  }

  return GalleryPageInfo(
    galleries: page.galleries.reversed.toList(),
    totalCount: page.totalCount,
    favoriteSortOrder: page.favoriteSortOrder,
    prevGid: page.nextGid,
    nextGid: page.prevGid,
    lastGid: page.lastGid,
  );
}
