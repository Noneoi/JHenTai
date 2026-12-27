import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../enum/ranklist_type.dart';
import '../../model/gallery.dart';
import '../../model/search_tag.dart';
import '../../routes/routes.dart';
import '../base/old_base_page_state.dart';
import 'ranklist_filter.dart';

export '../../enum/ranklist_type.dart' show RanklistType;

enum RanklistFilterStatus { idle, filling, scanning, awaitingScroll, endOfList, paused, complete, cooldown, error }

class RanklistPageState extends OldBasePageState {
  @override
  String get route => Routes.ranklist;

  RanklistType ranklistType = RanklistType.day;

  RanklistFilterStatus filterStatus = RanklistFilterStatus.idle;
  int filterRevision = 0;
  int scannedPageCount = 0;
  int? get totalRanklistPages => pageCount > 0 ? pageCount : null;
  bool waitingForRanklistRequest = false;
  DateTime? ranklistRequestReadyAt;

  final _ranks = Expando<int>();
  final _filters = <RanklistFilter>[];
  late final List<RanklistFilter> filters = UnmodifiableListView(_filters);
  Expando<bool>? _filterMatches;
  List<Gallery>? _filteredGalleries;
  List<Gallery>? _fullScanGalleries;

  Set<SearchTagIdentity> _hiddenTags = const {};
  bool useHiddenTags = false;
  int get hiddenTagCount => _hiddenTags.length;

  bool setHiddenTags(Set<SearchTagIdentity> tags) {
    if (setEquals(_hiddenTags, tags)) {
      return false;
    }
    _hiddenTags = tags;
    _invalidateFilters();
    return true;
  }

  bool _isHidden(Gallery gallery) {
    if (_hiddenTags.isNotEmpty) {
      for (final group in gallery.tags.values) {
        for (final tag in group) {
          if (_hiddenTags.contains(RanklistFilter.siteTag(tag.tagData))) {
            return true;
          }
        }
      }
    }
    return false;
  }

  List<Gallery> get visibleGalleries {
    if (_filters.isEmpty && _hiddenTags.isEmpty) {
      return galleries;
    }

    return _filteredGalleries ??= _filterGalleries();
  }

  List<Gallery> _filterGalleries() {
    final predicates = _filters.map((filter) => filter.createPredicate()).toList(growable: false);
    final matches = _filterMatches ??= Expando<bool>();
    final source = _filters.isEmpty ? galleries : _fullScanGalleries ?? galleries;
    return source.where((gallery) {
      // Preserve the local page placeholder during ordinary browsing. Never
      // count that placeholder as a match in a text-filter scan.
      if (gallery.blockedByLocalRules) {
        return _filters.isEmpty;
      }
      return matches[gallery] ??= !_isHidden(gallery) && predicates.every((predicate) => predicate(gallery));
    }).toList(growable: false);
  }

  int? rankOf(Gallery gallery) => _ranks[gallery];

  void registerRanks(Map<Gallery, int> ranks) {
    for (final entry in ranks.entries) {
      _ranks[entry.key] = entry.value;
    }
  }

  bool addFilter(RanklistFilter filter) {
    if (_filters.contains(filter)) {
      return false;
    }
    _filters.add(filter);
    _invalidateFilters();
    return true;
  }

  bool removeFilter(RanklistFilter filter) {
    if (!_filters.remove(filter)) {
      return false;
    }
    _invalidateFilters();
    return true;
  }

  void clearFilters() {
    _filters.clear();
    _invalidateFilters();
  }

  void invalidateVisibleGalleries() => _filteredGalleries = null;

  void showFullScanGalleries(List<Gallery>? galleries) {
    _fullScanGalleries = galleries;
    invalidateVisibleGalleries();
  }

  void _invalidateFilters() {
    _filterMatches = null;
    invalidateVisibleGalleries();
  }
}
