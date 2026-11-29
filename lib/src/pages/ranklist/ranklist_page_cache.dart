import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';

import '../../exception/eh_site_exception.dart';
import '../../model/gallery.dart';
import '../../service/local_block_rule_service.dart';
import '../../utils/eh_spider_parser.dart';

class CachedRanklistPage {
  CachedRanklistPage(RanklistPageInfo page, this.gids, GalleryBlockFilter? filter)
      : _original = page.galleries,
        prev = page.prevPageIndex,
        next = page.nextPageIndex,
        verified = page.pageCount > 0 {
    reproject(filter);
  }

  final List<Gallery> _original;
  final List<int> gids;
  final int? prev;
  final int? next;
  final bool verified;
  List<Gallery> galleries = const [];

  bool reproject(GalleryBlockFilter? filter) {
    final eligible = filter?.call(_original) ?? _original;
    final allBlocked = eligible.isEmpty && _original.isNotEmpty;
    final wasPlaceholder = galleries.length == 1 && galleries.single.blockedByLocalRules;
    final projection = allBlocked ? [_original.first] : eligible;
    if (wasPlaceholder == allBlocked && listEquals(galleries, projection)) {
      return false;
    }
    if (wasPlaceholder) {
      galleries.single.blockedByLocalRules = false;
    }
    if (allBlocked) {
      projection.single.blockedByLocalRules = true;
    }
    galleries = projection;
    return true;
  }
}

/// Successful pages from one ranking period, identity and refresh.
class RanklistPageCache {
  final _pages = SplayTreeMap<int, CachedRanklistPage>();
  GalleryBlockFilter? _filter;
  int? pageCount;
  int scannedPageCount = 0;
  int firstMissing = 0;

  bool get isEmpty => _pages.isEmpty;
  CachedRanklistPage? operator [](int index) => _pages[index];

  List<int> validate(int index, RanklistPageInfo page, {required bool scanning}) {
    final count = page.pageCount;
    final prev = page.prevPageIndex;
    final next = page.nextPageIndex;
    final limit = pageCount ?? count;
    final lastCached = _pages.lastKey();
    if ((scanning && count <= 0) ||
        (pageCount != null && count > 0 && count != pageCount) ||
        index < 0 ||
        (limit > 0 && (index >= limit || (next != null && next >= limit))) ||
        (count > 0 && lastCached != null && lastCached >= count) ||
        (prev != null && (prev < 0 || prev >= index)) ||
        (next != null && next <= index)) {
      throw invalidPage();
    }

    final gids = page.galleries.map((gallery) => gallery.gid).toList(growable: false)..sort();
    if (gids.isNotEmpty && _pages.entries.any((entry) => index != entry.key && listEquals(entry.value.gids, gids))) {
      throw invalidPage();
    }
    return gids;
  }

  void add(int index, RanklistPageInfo page, List<int> gids) {
    final cached = CachedRanklistPage(page, gids, _filter);
    if (cached.verified) {
      pageCount ??= page.pageCount;
      if (_pages[index]?.verified != true) {
        scannedPageCount++;
      }
    }
    _pages[index] = cached;
    while (_pages[firstMissing]?.verified == true) {
      firstMissing++;
    }
  }

  bool reproject(GalleryBlockFilter? filter) {
    if (identical(_filter, filter)) {
      return false;
    }
    _filter = filter;
    var changed = false;
    for (final page in _pages.values) {
      changed = page.reproject(filter) || changed;
    }
    return changed;
  }

  List<Gallery> galleriesInSiteOrder([Iterable<int>? indexes]) {
    final seen = <int>{};
    final pages = indexes == null ? _pages.values : indexes.map((index) => _pages[index]!);
    return pages.expand((page) => page.galleries).where((gallery) => seen.add(gallery.gid)).toList();
  }

  static EHSiteException invalidPage() =>
      EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
}
