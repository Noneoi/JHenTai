import 'package:collection/collection.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:json_annotation/json_annotation.dart';

import 'search_tag.dart';

enum SearchType {
  gallery,
  popular,
  favorite,
  watched,
  history,
}

enum PublishDateOrder { newestFirst, oldestFirst }

/// Dialog order differs from the site's exclusion bits. Keep both tied to
/// the original mutable fields used by stored searches and copyWith.
class SearchCategory {
  SearchCategory._(this.name, this.mask, this.isIncluded, this._setIncluded);

  final String name;
  final int mask;
  final bool Function(SearchConfig) isIncluded;
  final void Function(SearchConfig, bool) _setIncluded;

  static final values = List<SearchCategory>.unmodifiable([
    SearchCategory._('Doujinshi', 2, (c) => c.includeDoujinshi, (c, on) => c.includeDoujinshi = on),
    SearchCategory._('Manga', 4, (c) => c.includeManga, (c, on) => c.includeManga = on),
    SearchCategory._('Image Set', 32, (c) => c.includeImageSet, (c, on) => c.includeImageSet = on),
    SearchCategory._('Game CG', 16, (c) => c.includeGameCg, (c, on) => c.includeGameCg = on),
    SearchCategory._('Artist CG', 8, (c) => c.includeArtistCG, (c, on) => c.includeArtistCG = on),
    SearchCategory._('Cosplay', 64, (c) => c.includeCosplay, (c, on) => c.includeCosplay = on),
    SearchCategory._('Non-H', 256, (c) => c.includeNonH, (c, on) => c.includeNonH = on),
    SearchCategory._('Asian Porn', 128, (c) => c.includeAsianPorn, (c, on) => c.includeAsianPorn = on),
    SearchCategory._('Western', 512, (c) => c.includeWestern, (c, on) => c.includeWestern = on),
    SearchCategory._('Misc', 1, (c) => c.includeMisc, (c, on) => c.includeMisc = on),
  ]);

  void toggle(SearchConfig config) => _setIncluded(config, !isIncluded(config));

  void selectOnly(SearchConfig config) {
    config.disableAllCategories();
    _setIncluded(config, true);
  }
}

@JsonSerializable()
class SearchConfig {
  static const searchTextEditorKey = 'searchTextEditor';

  SearchType searchType;

  /// The displayed order for ordinary gallery searches.
  PublishDateOrder publishDateOrder;

  bool includeDoujinshi;
  bool includeManga;
  bool includeArtistCG;
  bool includeGameCg;
  bool includeWestern;
  bool includeNonH;
  bool includeImageSet;
  bool includeCosplay;
  bool includeAsianPorn;
  bool includeMisc;

  String? keyword;

  /// A namespaced tag is a structured condition. Namespace-less tags contain
  /// verbatim text from older search editors.
  List<TagData>? tags;

  String? language;

  bool onlySearchExpungedGalleries;
  bool onlyShowGalleriesWithTorrents;

  int? pageAtLeast;
  int? pageAtMost;

  int minimumRating;

  bool disableFilterForLanguage;
  bool disableFilterForUploader;
  bool disableFilterForTags;

  /// Favorite search
  int? searchFavoriteCategoryIndex;

  SearchConfig({
    this.searchType = SearchType.gallery,
    this.publishDateOrder = PublishDateOrder.newestFirst,
    this.includeDoujinshi = true,
    this.includeManga = true,
    this.includeArtistCG = true,
    this.includeGameCg = true,
    this.includeWestern = true,
    this.includeNonH = true,
    this.includeImageSet = true,
    this.includeCosplay = true,
    this.includeAsianPorn = true,
    this.includeMisc = true,
    this.keyword,
    this.tags,
    this.language,
    this.onlySearchExpungedGalleries = false,
    this.onlyShowGalleriesWithTorrents = false,
    this.pageAtLeast,
    this.pageAtMost,
    this.minimumRating = 1,
    this.disableFilterForLanguage = false,
    this.disableFilterForUploader = false,
    this.disableFilterForTags = false,
    this.searchFavoriteCategoryIndex,
  });

  SearchConfig.nonHOnly({
    this.searchType = SearchType.gallery,
    this.publishDateOrder = PublishDateOrder.newestFirst,
    this.includeDoujinshi = false,
    this.includeManga = false,
    this.includeArtistCG = false,
    this.includeGameCg = false,
    this.includeWestern = false,
    this.includeNonH = true,
    this.includeImageSet = false,
    this.includeCosplay = false,
    this.includeAsianPorn = false,
    this.includeMisc = false,
    this.keyword,
    this.tags,
    this.language,
    this.onlySearchExpungedGalleries = false,
    this.onlyShowGalleriesWithTorrents = false,
    this.pageAtLeast,
    this.pageAtMost,
    this.minimumRating = 1,
    this.disableFilterForLanguage = false,
    this.disableFilterForUploader = false,
    this.disableFilterForTags = false,
    this.searchFavoriteCategoryIndex,
  });

  void enableAllCategories() => _setAllCategories(true);

  void disableAllCategories() => _setAllCategories(false);

  void _setAllCategories(bool enabled) {
    for (final category in SearchCategory.values) {
      category._setIncluded(this, enabled);
    }
  }

  int _computeFCats() {
    var mask = 0;
    for (final category in SearchCategory.values) {
      if (!category.isIncluded(this)) {
        mask |= category.mask;
      }
    }
    return mask;
  }

  /// Starts an ordinary search with just the chosen gallery category.
  SearchConfig? forGalleryCategory(String category) {
    final selected = SearchCategory.values.firstWhereOrNull((item) => item.name == category);
    if (selected == null) {
      return null;
    }
    final result = searchType == SearchType.gallery || searchType == SearchType.watched
        ? copyWith(searchType: SearchType.gallery)
        : SearchConfig(keyword: keyword, tags: tags?.toList(), language: language);
    result.searchFavoriteCategoryIndex = null;
    selected.selectOnly(result);
    return result;
  }

  /// search path
  String toPath() {
    switch (searchType) {
      case SearchType.gallery:
        return EHConsts.EIndex;
      case SearchType.popular:
        return EHConsts.EPopular;
      case SearchType.favorite:
        return EHConsts.EFavorite;
      case SearchType.watched:
        return EHConsts.EWatched;
      case SearchType.history:
        return '';
    }
  }

  /// search params
  Map<String, dynamic> toQueryParameters() {
    Map<String, dynamic> params = {};

    if (keyword != null || (tags?.isNotEmpty ?? false)) {
      params['f_search'] = computeFullKeywords();
    }

    if (language != null) {
      params['f_search'] = (params['f_search'] ?? '') + ' language:"$language"';
    }

    if (searchType == SearchType.gallery || searchType == SearchType.watched) {
      params['f_cats'] = _computeFCats();

      if (onlySearchExpungedGalleries) {
        params['f_sh'] = 'on';
      }
      if (onlyShowGalleriesWithTorrents) {
        params['f_sto'] = 'on';
      }

      if (pageAtLeast != null) {
        params['f_spf'] = pageAtLeast;
      }
      if (pageAtMost != null && (pageAtLeast == null || pageAtMost! >= pageAtLeast!)) {
        params['f_spt'] = pageAtMost;
      }

      if (minimumRating > 1) {
        params['f_srdd'] = minimumRating;
      }

      if (disableFilterForLanguage) {
        params['f_sfl'] = 'on';
      }
      if (disableFilterForUploader) {
        params['f_sfu'] = 'on';
      }
      if (disableFilterForTags) {
        params['f_sft'] = 'on';
      }
    }

    if (searchType == SearchType.favorite) {
      if (searchFavoriteCategoryIndex != null) {
        params['favcat'] = searchFavoriteCategoryIndex;
      }
    }

    return params;
  }

  /// Compares the effective search parameters and the display order of gallery searches.
  bool isSameQueryAs(SearchConfig other) {
    return searchType == other.searchType &&
        (searchType != SearchType.gallery || publishDateOrder == other.publishDateOrder) &&
        const MapEquality<String, dynamic>().equals(effectiveQueryParameters(), other.effectiveQueryParameters());
  }

  /// Parameters normalized for comparing equivalent submitted queries.
  Map<String, dynamic> effectiveQueryParameters() {
    final parameters = toQueryParameters();
    final query = (parameters['f_search'] as String?)?.trim();
    if (query == null || query.isEmpty) {
      parameters.remove('f_search');
    } else {
      parameters['f_search'] = query;
    }
    return parameters;
  }

  String computeFullKeywordsWithLanguage() {
    if (language != null) {
      return 'language:"$language" ' + computeFullKeywords();
    } else {
      return computeFullKeywords();
    }
  }

  String computeFullKeywords() => _renderSearchKeywords(_submittedTags).text;

  ({String text, bool prependedAiExclusion}) _renderSearchKeywords(Iterable<TagData>? submittedTags) {
    final text = StringBuffer(keyword ?? '');
    var prependShortcut = false;
    for (final tag in submittedTags ?? const <TagData>[]) {
      // Appending inside an unfinished phrase would change the user's text and swallow the exclusion.
      if (tag.isAiExclusionShortcut && hasUnclosedSearchQuote(text.toString())) {
        prependShortcut = true;
      } else {
        text.write(' ${tag.toSearchKeyword()}');
      }
    }
    final query = text.toString().trim();
    return (text: prependShortcut ? '${aiGeneratedExclusion.toSearchKeyword()} $query' : query, prependedAiExclusion: prependShortcut);
  }

  String computeTagKeywords({required bool withTranslation, required String separator}) {
    return _submittedTags?.map((tag) => tag.toSearchKeyword(withTranslation: withTranslation)).join(separator) ?? '';
  }

  bool get hasHandwrittenAiExclusion {
    final rawTags = tags?.where((tag) => tag.namespace.isEmpty);
    final text = keyword ?? '';
    if (rawTags == null || rawTags.isEmpty) {
      return containsHandwrittenAiExclusion(text);
    }
    return containsHandwrittenAiExclusion([text, ...rawTags.map((tag) => tag.key)].join(' '));
  }

  bool get hasStructuredAiExclusion => tags?.any((tag) => tag.isAiExclusion) ?? false;

  void setAiExclusion(bool enabled) {
    if (hasHandwrittenAiExclusion || enabled == hasStructuredAiExclusion) {
      return;
    }
    tags = enabled ? [...?tags, aiGeneratedExclusion] : tags?.where((tag) => !tag.isAiExclusion).toList();
  }

  // A later handwritten exclusion owns the term, including in snapshots read by older clients.
  // Leave imported terms alone when the shortcut never added anything to this query.
  Iterable<TagData>? get _submittedTags {
    final list = tags;
    if (list == null || !list.any((tag) => tag.isAiExclusionShortcut)) {
      return list;
    }
    final userTags = list.where((tag) => !tag.isAiExclusionShortcut);
    return hasHandwrittenAiExclusion || userTags.any((tag) => tag.isAiExclusion) ? userTags : list;
  }

  /// When a query is accepted, keep the same owner in memory and in its saved snapshot.
  void commitTagConditions() {
    final submitted = _submittedTags;
    if (submitted != null && !identical(submitted, tags)) {
      tags = submitted.toList();
    }
  }

  int searchTagIndex(TagData tag) {
    final identity = tag.searchIdentity;
    return identity == null ? -1 : tags?.indexWhere((existing) => existing.searchIdentity == identity) ?? -1;
  }

  /// Inserts or changes a structured condition, retaining its position in the query.
  void setSearchTag(TagData tag, SearchTagOperator operator) {
    final identity = tag.searchIdentity;
    if (identity == null) {
      return;
    }
    final list = tags?.toList() ?? <TagData>[];
    final index = searchTagIndex(tag);
    if (index < 0) {
      list.add(tag.withSearchOperator(operator));
    } else {
      list[index] = list[index].withSearchOperator(operator);
      for (var duplicate = list.length - 1; duplicate > index; duplicate--) {
        if (list[duplicate].searchIdentity == identity) {
          list.removeAt(duplicate);
        }
      }
    }
    tags = list;
  }

  /// Converts a suggestion for the active suffix into a structured condition.
  /// Offsets are UTF-16 offsets in the original field text.
  bool applySearchTagSuggestion({
    required String searchText,
    required int matchStart,
    int? matchEnd,
    required TagData tag,
    String? operatorPrefix,
    SearchTagOperator defaultOperator = SearchTagOperator.include,
  }) {
    final end = matchEnd ?? searchText.length;
    if (keyword != searchText || matchStart < 0 || matchStart >= end || end > searchText.length || tag.searchIdentity == null) {
      return false;
    }
    final typed = SearchTagOperator.fromPrefix(operatorPrefix);
    setSearchTag(tag, typed == SearchTagOperator.include ? defaultOperator : typed);
    keyword = searchText.replaceRange(matchStart, end, '');
    return true;
  }

  /// Retains the text, site path, sort and favorite folder when relaxing filters.
  SearchConfig withoutStructuredFilters() => SearchConfig(
        searchType: searchType,
        publishDateOrder: publishDateOrder,
        keyword: keyword,
        tags: tags?.where((tag) => tag.namespace.isEmpty).toList(),
        searchFavoriteCategoryIndex: searchFavoriteCategoryIndex,
      );

  factory SearchConfig.fromJson(Map<String, dynamic> json) {
    var keyword = json["keyword"] as String?;
    var tags = (json["tags"] as List?)?.cast<Map<String, dynamic>>().map(searchTagFromJson).toList();
    if (json[searchTextEditorKey] case {"keyword": final String? originalKeyword, "tags": final List<dynamic> originalTags}
        when tags?.isNotEmpty != true) {
      try {
        final editable = SearchConfig(keyword: originalKeyword, tags: originalTags.cast<Map<String, dynamic>>().map(searchTagFromJson).toList());
        final rendered = editable._renderSearchKeywords(editable._submittedTags);
        // Older versions can edit the executable fields while retaining extra snapshot fields.
        if (rendered.prependedAiExclusion && rendered.text == keyword) {
          keyword = editable.keyword;
          tags = editable.tags;
        }
      } on TypeError {
        // Ignore malformed editor data and keep the saved query.
      }
    }
    return SearchConfig(
      searchType: SearchType.values[json["searchType"]],
      publishDateOrder: json["publishDateOrder"] == PublishDateOrder.oldestFirst.name ? PublishDateOrder.oldestFirst : PublishDateOrder.newestFirst,
      includeDoujinshi: json["includeDoujinshi"],
      includeManga: json["includeManga"],
      includeArtistCG: json["includeArtistCG"],
      includeGameCg: json["includeGameCg"],
      includeWestern: json["includeWestern"],
      includeNonH: json["includeNonH"],
      includeImageSet: json["includeImageSet"],
      includeCosplay: json["includeCosplay"],
      includeAsianPorn: json["includeAsianPorn"],
      includeMisc: json["includeMisc"],
      keyword: keyword,
      tags: tags,
      language: json["language"],
      onlySearchExpungedGalleries: json["searchExpungedGalleries"],
      onlyShowGalleriesWithTorrents: json["onlyShowGalleriesWithTorrents"],
      pageAtLeast: json["pageAtLeast"],
      pageAtMost: json["pageAtMost"],
      minimumRating: json["minimumRating"],
      disableFilterForLanguage: json["disableFilterForLanguage"],
      disableFilterForUploader: json["disableFilterForUploader"],
      disableFilterForTags: json["disableFilterForTags"],
      searchFavoriteCategoryIndex: json["searchFavoriteCategoryIndex"],
    );
  }

  Map<String, dynamic> toJson() {
    final submitted = _submittedTags;
    final tagsJson = submitted?.map((tag) => tag.toSearchTagJson()).toList();
    final rendered = submitted?.any((tag) => tag.isAiExclusionShortcut) == true ? _renderSearchKeywords(submitted) : null;
    // Old clients always append tags. Put the complete executable text in their keyword
    // field when the shortcut needs to come first, and keep the editor's inputs separately.
    final flattened = rendered?.prependedAiExclusion == true;
    return {
      "searchType": searchType.index,
      "publishDateOrder": publishDateOrder.name,
      "includeDoujinshi": includeDoujinshi,
      "includeManga": includeManga,
      "includeArtistCG": includeArtistCG,
      "includeGameCg": includeGameCg,
      "includeWestern": includeWestern,
      "includeNonH": includeNonH,
      "includeImageSet": includeImageSet,
      "includeCosplay": includeCosplay,
      "includeAsianPorn": includeAsianPorn,
      "includeMisc": includeMisc,
      "keyword": flattened ? rendered!.text : keyword,
      "tags": flattened ? null : tagsJson,
      if (flattened) searchTextEditorKey: {"keyword": keyword, "tags": tagsJson},
      "language": language,
      "searchExpungedGalleries": onlySearchExpungedGalleries,
      "onlyShowGalleriesWithTorrents": onlyShowGalleriesWithTorrents,
      "pageAtLeast": pageAtLeast,
      "pageAtMost": pageAtMost,
      "minimumRating": minimumRating,
      "disableFilterForLanguage": disableFilterForLanguage,
      "disableFilterForUploader": disableFilterForUploader,
      "disableFilterForTags": disableFilterForTags,
      "searchFavoriteCategoryIndex": searchFavoriteCategoryIndex,
    };
  }

  SearchConfig copyWith({
    SearchType? searchType,
    PublishDateOrder? publishDateOrder,
    bool? includeDoujinshi,
    bool? includeManga,
    bool? includeArtistCG,
    bool? includeGameCg,
    bool? includeWestern,
    bool? includeNonH,
    bool? includeImageSet,
    bool? includeCosplay,
    bool? includeAsianPorn,
    bool? includeMisc,
    String? keyword,
    List<TagData>? tags,
    String? language,
    bool? searchExpungedGalleries,
    bool? onlyShowGalleriesWithTorrents,
    int? pageAtLeast,
    int? pageAtMost,
    int? minimumRating,
    bool? disableFilterForLanguage,
    bool? disableFilterForUploader,
    bool? disableFilterForTags,
  }) {
    return SearchConfig(
      searchType: searchType ?? this.searchType,
      publishDateOrder: publishDateOrder ?? this.publishDateOrder,
      includeDoujinshi: includeDoujinshi ?? this.includeDoujinshi,
      includeManga: includeManga ?? this.includeManga,
      includeArtistCG: includeArtistCG ?? this.includeArtistCG,
      includeGameCg: includeGameCg ?? this.includeGameCg,
      includeWestern: includeWestern ?? this.includeWestern,
      includeNonH: includeNonH ?? this.includeNonH,
      includeImageSet: includeImageSet ?? this.includeImageSet,
      includeCosplay: includeCosplay ?? this.includeCosplay,
      includeAsianPorn: includeAsianPorn ?? this.includeAsianPorn,
      includeMisc: includeMisc ?? this.includeMisc,
      keyword: keyword ?? this.keyword,
      tags: (tags ?? this.tags)?.toList(),
      language: language ?? this.language,
      onlySearchExpungedGalleries: searchExpungedGalleries ?? onlySearchExpungedGalleries,
      onlyShowGalleriesWithTorrents: onlyShowGalleriesWithTorrents ?? this.onlyShowGalleriesWithTorrents,
      pageAtLeast: pageAtLeast ?? this.pageAtLeast,
      pageAtMost: pageAtMost ?? this.pageAtMost,
      minimumRating: minimumRating ?? this.minimumRating,
      disableFilterForLanguage: disableFilterForLanguage ?? this.disableFilterForLanguage,
      disableFilterForUploader: disableFilterForUploader ?? this.disableFilterForUploader,
      disableFilterForTags: disableFilterForTags ?? this.disableFilterForTags,
      searchFavoriteCategoryIndex: searchFavoriteCategoryIndex,
    )..commitTagConditions();
  }

  @override
  String toString() {
    return 'SearchConfig{searchType: $searchType, publishDateOrder: $publishDateOrder, includeDoujinshi: $includeDoujinshi, includeManga: $includeManga, includeArtistCG: $includeArtistCG, includeGameCg: $includeGameCg, includeWestern: $includeWestern, includeNonH: $includeNonH, includeImageSet: $includeImageSet, includeCosplay: $includeCosplay, includeAsianPorn: $includeAsianPorn, includeMisc: $includeMisc, keyword: $keyword, tags: $tags, language: $language, onlySearchExpungedGalleries: $onlySearchExpungedGalleries, onlyShowGalleriesWithTorrents: $onlyShowGalleriesWithTorrents, pageAtLeast: $pageAtLeast, pageAtMost: $pageAtMost, minimumRating: $minimumRating, disableFilterForLanguage: $disableFilterForLanguage, disableFilterForUploader: $disableFilterForUploader, disableFilterForTags: $disableFilterForTags, searchFavoriteCategoryIndex: $searchFavoriteCategoryIndex}';
  }
}
