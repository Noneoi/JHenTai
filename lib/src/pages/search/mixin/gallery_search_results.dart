import '../../../exception/eh_site_exception.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';

typedef _FetchPage = Future<GalleryPageInfo> Function(GalleryPageRequest request);
typedef LoadedGalleryPage = ({int start, int end, int firstVisible, GalleryPageRequest request});
typedef ResumedGalleryPage = ({GalleryPageInfo page, List<Gallery> galleries, SearchResumeResult result});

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
  final _loadedPages = <LoadedGalleryPage>[];
  int _firstIndex = 0;

  bool get hasLoadedPages => _loadedPages.isNotEmpty;
  LoadedGalleryPage? get firstLoadedPage => _loadedPages.firstOrNull;

  void clearLoadedPages() {
    _loadedPages.clear();
    _firstIndex = 0;
  }

  void pageLoaded(GalleryPageInfo page, {required List<Gallery> added, required int firstIndex, required int total, required bool replacesResults}) {
    if (replacesResults) {
      clearLoadedPages();
    }
    final request = _pageRequests[page];
    final prepended = firstIndex < _firstIndex;
    _firstIndex = firstIndex;
    final firstVisible = added.indexWhere((row) => !row.blockedByLocalRules);
    if (request == null || firstVisible < 0) {
      return;
    }
    final count = added.length;
    final start = prepended ? firstIndex : firstIndex + total - count;
    final range = (start: start, end: start + count, firstVisible: start + firstVisible, request: request);
    if (prepended) {
      _loadedPages.insert(0, range);
    } else {
      _loadedPages.add(range);
    }
  }

  GalleryPageRequest? requestAt(int index) => pageAt(index)?.request;

  /// The displayed, deduplicated range for both resume and adjacent-page navigation.
  /// [offset] moves relative to the containing page in the displayed order.
  LoadedGalleryPage? pageAt(int index, {int offset = 0}) {
    var low = 0;
    var high = _loadedPages.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      final page = _loadedPages[mid];
      if (index < page.start) {
        high = mid;
      } else if (index >= page.end) {
        low = mid + 1;
      } else {
        final neighbor = mid + offset;
        return neighbor >= 0 && neighbor < _loadedPages.length ? _loadedPages[neighbor] : null;
      }
    }
    return null;
  }

  Future<GalleryPageInfo> fetchPage(_FetchPage fetch, {String? prevGid, String? nextGid, DateTime? seek}) async {
    final result = await fetchOrderedGalleryPage(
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
  Future<ResumedGalleryPage> resume(
    SearchResumePosition position,
    _FetchPage fetch, {
    required bool fromStart,
    required Future<List<Gallery>> Function(List<Gallery>) visibleGalleries,
  }) async {
    Future<ResumedGalleryPage> prepare(GalleryPageInfo page) async {
      final galleries = await visibleGalleries(page.galleries);
      return (page: page, galleries: galleries, result: _resumeResultFor(galleries, position));
    }

    if (fromStart) {
      return prepare(await fetchPage(fetch));
    }
    GalleryPageInfo? firstSitePage;
    Future<GalleryPageInfo> fetchOnce(GalleryPageRequest request) async {
      if (!isFirstGalleryPageRequest(request)) {
        return fetch(request);
      }
      return firstSitePage ??= await fetch(request);
    }

    final request = position.request;
    final initialPage = isFirstGalleryPageRequest(request) ? await fetchPage(fetchOnce) : null;
    final anchoredPage = initialPage == null
        ? await _tryPositioned(() async {
            final raw = await _fetchFromSite(fetchOnce, request);
            final page = galleryPageInPublishOrder(raw, config.publishDateOrder);
            _pageRequests[page] = request;
            return page;
          })
        : null;
    final initial = initialPage == null ? null : await prepare(initialPage);
    final anchored = anchoredPage == null ? initial : await prepare(anchoredPage);
    if (anchored != null && anchored.result.gallery != null) {
      return anchored;
    }

    final day = position.publishedDay;
    if (initial != null && (day == null || day == request.seek)) {
      return initial;
    }
    if (day != null && day != request.seek) {
      // If the oldest end is unknown, the ordinary date loader reads Last first.
      final sought = await _tryPositioned(() => fetchPage(fetchOnce, seek: day));
      if (sought != null) {
        final prepared = await prepare(sought);
        if (prepared.result.gallery != null) {
          return prepared;
        }
      }
    }
    return prepare(initialPage ?? await fetchPage(fetchOnce));
  }

  /// An expired cursor can be recovered from. A failed connection or login can be retried by the user.
  static Future<GalleryPageInfo?> _tryPositioned(Future<GalleryPageInfo> Function() fetch) async {
    try {
      return await fetch();
    } on SearchCursorExpired {
      return null;
    }
  }
}

SearchResumeResult _resumeResultFor(List<Gallery> galleries, SearchResumePosition position) {
  Gallery? nearby;
  final day = position.publishedDay;
  for (final gallery in galleries) {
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
  if (nearby != null) {
    return (outcome: SearchResumeOutcome.nearby, gallery: nearby);
  }
  return (outcome: galleries.isEmpty ? SearchResumeOutcome.noVisibleResults : SearchResumeOutcome.queryStart, gallery: null);
}
