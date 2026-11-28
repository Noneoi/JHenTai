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
/// [lastGid] is the Last cursor from the same query's first page.
Future<GalleryPageInfo> fetchGalleryPageInPublishOrder({
  required PublishDateOrder order,
  required Future<GalleryPageInfo> Function({String? prevGid, String? nextGid, DateTime? seek}) fetchPage,
  String? prevGid,
  String? nextGid,
  String? lastGid,
  DateTime? seek,
}) async {
  if (order == PublishDateOrder.newestFirst) {
    return fetchPage(prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  final needsFirstPage = seek != null ? lastGid == null : prevGid == null && nextGid == null;
  final firstPage = needsFirstPage ? await fetchPage() : null;
  final dateAnchor = lastGid ?? firstPage?.lastGid;
  final GalleryPageInfo page;
  if (seek != null && dateAnchor != null) {
    // Seeking from Last starts at the chosen day and reads toward newer dates.
    final soughtPage = await fetchPage(prevGid: dateAnchor, seek: seek);
    // A date beyond the newest match can yield an empty page with an older cursor.
    page = soughtPage.galleries.isEmpty && soughtPage.prevGid == null ? firstPage ?? await fetchPage() : soughtPage;
  } else if (firstPage != null) {
    final anchor = firstPage.lastGid;
    page = anchor == null ? firstPage : await fetchPage(prevGid: anchor);
    if (page.nextGid != null || (firstPage.nextGid != null && page.galleries.isEmpty && page.prevGid == null)) {
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
  } else {
    page = await fetchPage(prevGid: nextGid, nextGid: prevGid);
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
