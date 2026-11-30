import 'dart:io';

import 'package:dio/dio.dart';

import '../../../exception/eh_site_exception.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';

typedef _FetchPage = Future<GalleryPageInfo> Function(GalleryPageRequest request);

/// One committed ordinary gallery search. Logical row ranges survive page prepends.
class GallerySearchResults {
  GallerySearchResults(SearchConfig config, this.site, {String? lastGid})
      : config = config.copyWith(),
        _lastGid = lastGid;

  final SearchConfig config;
  final SearchResumeSite site;
  String? _lastGid;
  String? get lastGid => _lastGid;

  final _pageRequests = Expando<GalleryPageRequest>();
  final _loadedPages = <({int start, int end, GalleryPageRequest request})>[];
  int _firstIndex = 0;

  bool get hasLoadedPages => _loadedPages.isNotEmpty;

  void clearLoadedPages() {
    _loadedPages.clear();
    _firstIndex = 0;
  }

  void pageLoaded(GalleryPageInfo page, {required int count, required int firstIndex, required int total, required bool replacesResults}) {
    if (replacesResults) {
      clearLoadedPages();
    }
    final request = _pageRequests[page];
    if (request == null || count == 0) {
      return;
    }
    final prepended = firstIndex < _firstIndex;
    final start = prepended ? firstIndex : firstIndex + total - count;
    _loadedPages.add((start: start, end: start + count, request: request));
    _firstIndex = firstIndex;
  }

  GalleryPageRequest? requestAt(int index) {
    for (final page in _loadedPages.reversed) {
      if (index >= page.start && index < page.end) {
        return page.request;
      }
    }
    return null;
  }

  Future<GalleryPageInfo> fetchPage(_FetchPage fetch, {String? prevGid, String? nextGid, DateTime? seek}) async {
    final result = await fetchGalleryPageInPublishOrder(
      order: config.publishDateOrder,
      fetchPage: (request) => _fetchFromSite(fetch, request),
      prevGid: prevGid,
      nextGid: nextGid,
      lastGid: _lastGid,
      seek: seek,
    );
    _pageRequests[result.page] = result.request;
    return result.page;
  }

  Future<GalleryPageInfo> _fetchFromSite(_FetchPage fetch, GalleryPageRequest request) async {
    final page = await fetch(request);
    if (isFirstGalleryPageRequest(request)) {
      _lastGid = page.lastGid;
    }
    return page;
  }

  /// Replays one site page, then tries a direct date seek if the page moved.
  /// A clean start uses the same query and the same displayed order.
  Future<({GalleryPageInfo page, bool atQueryStart})> resume(SearchResumePosition position, _FetchPage fetch) async {
    GalleryPageInfo? firstSitePage;
    Future<GalleryPageInfo> fetchOnce(GalleryPageRequest request) async {
      if (!isFirstGalleryPageRequest(request)) {
        return fetch(request);
      }
      return firstSitePage ??= await fetch(request);
    }

    final request = position.request;
    final initialPage = isFirstGalleryPageRequest(request) ? await fetchPage(fetchOnce) : null;
    final anchoredPage = initialPage ??
        await _tryPositioned(() async {
          final raw = await _fetchFromSite(fetchOnce, request);
          final page = galleryPageInPublishOrder(raw, config.publishDateOrder);
          _pageRequests[page] = request;
          return page;
        });
    if (_isNearPosition(anchoredPage, position)) {
      return (page: anchoredPage!, atQueryStart: initialPage != null);
    }

    final day = position.publishedDay;
    if (day != null && day != request.seek) {
      // If the oldest end is unknown, the ordinary date loader reads Last first.
      final sought = await _tryPositioned(() => fetchPage(fetchOnce, seek: day));
      if (_isNearPosition(sought, position)) {
        return (page: sought!, atQueryStart: false);
      }
    }
    return (page: initialPage ?? await fetchPage(fetchOnce), atQueryStart: true);
  }

  static bool _isNearPosition(GalleryPageInfo? page, SearchResumePosition position) {
    if (page == null) {
      return false;
    }
    final day = position.publishedDay;
    return page.galleries.any((gallery) =>
        position.matchesGallery(gallery) || (day != null && gallery.gid != position.gallery.gid && SearchResumePosition.galleryPublishedDay(gallery) == day));
  }

  /// An expired cursor can be recovered from. A failed connection or login can be retried by the user.
  static Future<GalleryPageInfo?> _tryPositioned(Future<GalleryPageInfo> Function() fetch) async {
    try {
      return await fetch();
    } on DioException catch (error) {
      switch (error.response?.statusCode) {
        case HttpStatus.badRequest:
        case HttpStatus.notFound:
        case HttpStatus.gone:
        case HttpStatus.unprocessableEntity:
          return null;
        default:
          rethrow;
      }
    } on EHSiteException catch (error) {
      if (error.type == EHSiteExceptionType.ehServerError || error.type == EHSiteExceptionType.galleryDeleted) {
        return null;
      }
      rethrow;
    }
  }
}

SearchResumeResult searchResumeResultFor(List<Gallery> galleries, SearchResumePosition position, {required bool atQueryStart}) {
  Gallery? nearby;
  final day = position.publishedDay;
  for (final gallery in galleries) {
    if (gallery.blockedByLocalRules) {
      continue;
    }
    if (position.matchesGallery(gallery)) {
      return (outcome: SearchResumeOutcome.found, gallery: gallery);
    }
    if (day != null && gallery.gid != position.gallery.gid && SearchResumePosition.galleryPublishedDay(gallery) == day) {
      final distance = (gallery.gid - position.gallery.gid).abs();
      if (nearby == null || distance < (nearby.gid - position.gallery.gid).abs()) {
        nearby = gallery;
      }
    }
  }
  if (nearby != null || !atQueryStart) {
    return (outcome: SearchResumeOutcome.nearby, gallery: nearby);
  }
  return (outcome: SearchResumeOutcome.queryStart, gallery: null);
}
