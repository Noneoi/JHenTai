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

typedef GalleryPageRequest = ({String? prevGid, String? nextGid, DateTime? seek});
typedef OrderedGalleryPage = ({GalleryPageInfo page, GalleryPageRequest request});

final _galleryPageCursorPattern = RegExp(r'^-*\d[\d-]*$');

String? validGalleryPageCursor(Object? cursor) => cursor is String && _galleryPageCursorPattern.hasMatch(cursor) ? cursor : null;

bool isFirstGalleryPageRequest(GalleryPageRequest request) => request.prevGid == null && request.nextGid == null && request.seek == null;

/// Fetch the gallery page in the requested display order.
Future<GalleryPageInfo> fetchGalleryPageInPublishOrder({
  required PublishDateOrder order,
  required Future<GalleryPageInfo> Function({String? prevGid, String? nextGid, DateTime? seek}) fetchPage,
  String? prevGid,
  String? nextGid,
  String? lastGid,
  DateTime? seek,
}) async {
  final result = await fetchOrderedGalleryPage(
    order: order,
    fetchPage: (request) => fetchPage(prevGid: request.prevGid, nextGid: request.nextGid, seek: request.seek),
    prevGid: prevGid,
    nextGid: nextGid,
    lastGid: lastGid,
    seek: seek,
  );
  return result.page;
}

/// Converts between list directions and the site's newest-first pages.
/// Returns the request for the page actually selected, including the site's Last cursor when used.
/// [lastGid] is the Last cursor from the same query's first page.
Future<OrderedGalleryPage> fetchOrderedGalleryPage({
  required PublishDateOrder order,
  required Future<GalleryPageInfo> Function(GalleryPageRequest request) fetchPage,
  String? prevGid,
  String? nextGid,
  String? lastGid,
  DateTime? seek,
}) async {
  Future<OrderedGalleryPage> fetch({String? prevGid, String? nextGid, DateTime? seek}) async {
    final request = (prevGid: prevGid, nextGid: nextGid, seek: seek);
    return (page: await fetchPage(request), request: request);
  }

  if (order == PublishDateOrder.newestFirst) {
    return fetch(prevGid: prevGid, nextGid: nextGid, seek: seek);
  }

  final needsFirstPage = seek != null ? lastGid == null : prevGid == null && nextGid == null;
  final firstPage = needsFirstPage ? await fetch() : null;
  final dateAnchor = lastGid ?? firstPage?.page.lastGid;
  final OrderedGalleryPage selected;
  if (seek != null && dateAnchor != null) {
    // Seeking from Last starts at the chosen day and reads toward newer dates.
    final sought = await fetch(prevGid: dateAnchor, seek: seek);
    // A date beyond the newest match can yield an empty page with an older cursor.
    selected = sought.page.galleries.isEmpty && sought.page.prevGid == null ? firstPage ?? await fetch() : sought;
  } else if (firstPage != null) {
    final anchor = firstPage.page.lastGid;
    selected = anchor == null ? firstPage : await fetch(prevGid: anchor);
    final page = selected.page;
    if (page.nextGid != null || (firstPage.page.nextGid != null && page.galleries.isEmpty && page.prevGid == null)) {
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
    }
  } else {
    selected = await fetch(prevGid: nextGid, nextGid: prevGid);
  }

  return (page: galleryPageInPublishOrder(selected.page, order), request: selected.request);
}

GalleryPageInfo galleryPageInPublishOrder(GalleryPageInfo page, PublishDateOrder order) {
  if (order == PublishDateOrder.newestFirst) {
    return page;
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
