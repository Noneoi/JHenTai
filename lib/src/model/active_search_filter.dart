import 'search_config.dart';

enum SearchFilterKind {
  tag,
  categories,
  language,
  minimumPages,
  maximumPages,
  minimumRating,
  onlyExpunged,
  onlyTorrents,
  disableLanguageFilter,
  disableUploaderFilter,
  disableTagFilter,
  favoriteCategory,
}

class ActiveSearchFilter {
  final SearchFilterKind kind;

  /// The position in the configuration's tag list, including duplicate tags.
  final int? tagIndex;

  const ActiveSearchFilter._(this.kind, {this.tagIndex});

  static List<ActiveSearchFilter> fromConfig(SearchConfig config) {
    final tags = config.tags;
    final parameters = config.toQueryParameters();

    return [
      if (tags != null)
        for (int index = 0; index < tags.length; index++)
          if (tags[index].namespace.isNotEmpty || tags[index].key.trim().isNotEmpty) ActiveSearchFilter._(SearchFilterKind.tag, tagIndex: index),
      if ((parameters['f_cats'] ?? 0) != 0) const ActiveSearchFilter._(SearchFilterKind.categories),
      if (config.language != null) const ActiveSearchFilter._(SearchFilterKind.language),
      if (parameters.containsKey('f_spf')) const ActiveSearchFilter._(SearchFilterKind.minimumPages),
      if (parameters.containsKey('f_spt')) const ActiveSearchFilter._(SearchFilterKind.maximumPages),
      if (parameters.containsKey('f_srdd')) const ActiveSearchFilter._(SearchFilterKind.minimumRating),
      if (parameters.containsKey('f_sh')) const ActiveSearchFilter._(SearchFilterKind.onlyExpunged),
      if (parameters.containsKey('f_sto')) const ActiveSearchFilter._(SearchFilterKind.onlyTorrents),
      if (parameters.containsKey('f_sfl')) const ActiveSearchFilter._(SearchFilterKind.disableLanguageFilter),
      if (parameters.containsKey('f_sfu')) const ActiveSearchFilter._(SearchFilterKind.disableUploaderFilter),
      if (parameters.containsKey('f_sft')) const ActiveSearchFilter._(SearchFilterKind.disableTagFilter),
      if (parameters.containsKey('favcat')) const ActiveSearchFilter._(SearchFilterKind.favoriteCategory),
    ];
  }

  void removeFrom(SearchConfig config) {
    switch (kind) {
      case SearchFilterKind.tag:
        final tags = config.tags;
        final index = tagIndex!;
        if (tags != null && index < tags.length) {
          config.tags = tags.toList()..removeAt(index);
        }
      case SearchFilterKind.categories:
        config.enableAllCategories();
      case SearchFilterKind.language:
        config.language = null;
      case SearchFilterKind.minimumPages:
        config.pageAtLeast = null;
      case SearchFilterKind.maximumPages:
        config.pageAtMost = null;
      case SearchFilterKind.minimumRating:
        config.minimumRating = 1;
      case SearchFilterKind.onlyExpunged:
        config.onlySearchExpungedGalleries = false;
      case SearchFilterKind.onlyTorrents:
        config.onlyShowGalleriesWithTorrents = false;
      case SearchFilterKind.disableLanguageFilter:
        config.disableFilterForLanguage = false;
      case SearchFilterKind.disableUploaderFilter:
        config.disableFilterForUploader = false;
      case SearchFilterKind.disableTagFilter:
        config.disableFilterForTags = false;
      case SearchFilterKind.favoriteCategory:
        config.searchFavoriteCategoryIndex = null;
    }
  }
}
