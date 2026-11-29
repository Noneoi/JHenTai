import 'dart:collection';

import '../../model/gallery.dart';
import '../../routes/routes.dart';
import '../base/old_base_page_state.dart';
import 'ranklist_filter.dart';

enum RanklistType {
  allTime(11),
  year(12),
  month(13),
  day(15);

  const RanklistType(this.siteParameter);

  final int siteParameter;
}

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

  List<Gallery> get visibleGalleries {
    if (_filters.isEmpty) {
      return galleries;
    }

    return _filteredGalleries ??= _filterGalleries();
  }

  List<Gallery> _filterGalleries() {
    final predicates = _filters.map((filter) => filter.createPredicate()).toList(growable: false);
    final matches = _filterMatches ??= Expando<bool>();
    return (_fullScanGalleries ?? galleries).where((gallery) {
      // Match galleries eligible for display after local blocking rules.
      return !gallery.blockedByLocalRules && (matches[gallery] ??= predicates.every((predicate) => predicate(gallery)));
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
