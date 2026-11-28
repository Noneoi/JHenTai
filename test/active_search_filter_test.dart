import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/active_search_filter.dart';
import 'package:jhentai/src/model/search_config.dart';

void main() {
  test('removing a filter changes only its part of the request', () {
    final config = SearchConfig.nonHOnly(
      keyword: 'sketch',
      tags: const [
        TagData(namespace: 'artist', key: 'river', tagName: 'first'),
        TagData(namespace: 'artist', key: 'river', tagName: 'second'),
      ],
      language: 'chinese',
      pageAtLeast: 20,
      pageAtMost: 80,
      minimumRating: 4,
      onlySearchExpungedGalleries: true,
      onlyShowGalleriesWithTorrents: true,
      disableFilterForLanguage: true,
      disableFilterForUploader: true,
      disableFilterForTags: true,
    );
    final filters = ActiveSearchFilter.fromConfig(config);
    final before = config.toQueryParameters();
    final tagFilters = filters.where((f) => f.kind == SearchFilterKind.tag);
    expect(tagFilters.map((f) => f.tagIndex), [0, 1]);
    expect(filters, hasLength(12));

    final withoutSecond = config.copyWith();
    tagFilters.last.removeFrom(withoutSecond);
    expect(withoutSecond.tags, [config.tags!.first]);
    expect(withoutSecond.toQueryParameters(), {...before, 'f_search': r'sketch artist:"river$" language:"chinese"'});

    const requestKeys = {
      SearchFilterKind.minimumPages: 'f_spf',
      SearchFilterKind.maximumPages: 'f_spt',
      SearchFilterKind.minimumRating: 'f_srdd',
      SearchFilterKind.onlyExpunged: 'f_sh',
      SearchFilterKind.onlyTorrents: 'f_sto',
      SearchFilterKind.disableLanguageFilter: 'f_sfl',
      SearchFilterKind.disableUploaderFilter: 'f_sfu',
      SearchFilterKind.disableTagFilter: 'f_sft',
    };
    for (final entry in requestKeys.entries) {
      final edited = config.copyWith();
      filters.singleWhere((f) => f.kind == entry.key).removeFrom(edited);
      expect(edited.toQueryParameters(), Map.of(before)..remove(entry.value), reason: entry.key.name);
    }
    final allCategories = config.copyWith();
    filters.singleWhere((f) => f.kind == SearchFilterKind.categories).removeFrom(allCategories);
    expect(allCategories.toQueryParameters(), {...before, 'f_cats': 0});
    final anyLanguage = config.copyWith();
    filters.singleWhere((f) => f.kind == SearchFilterKind.language).removeFrom(anyLanguage);
    expect(anyLanguage.toQueryParameters(), {...before, 'f_search': config.computeFullKeywords()});
  });

  test('active filters and equivalence follow the search type and effective parameters', () {
    expect(ActiveSearchFilter.fromConfig(SearchConfig()), isEmpty);
    expect(SearchConfig().isSameQueryAs(SearchConfig(keyword: ' ', tags: [])), isTrue);
    final bounded = SearchConfig(keyword: 'paper', pageAtLeast: 20, pageAtMost: 10);
    expect(ActiveSearchFilter.fromConfig(bounded).map((f) => f.kind), [SearchFilterKind.minimumPages]);
    expect(bounded.isSameQueryAs(SearchConfig(keyword: 'paper', pageAtLeast: 20)), isTrue);
    expect(bounded.isSameQueryAs(bounded.copyWith(pageAtMost: 30)), isFalse);

    final favorites = bounded.copyWith(searchType: SearchType.favorite)..searchFavoriteCategoryIndex = 0;
    final filter = ActiveSearchFilter.fromConfig(favorites).single;
    expect(filter.kind, SearchFilterKind.favoriteCategory);
    expect(favorites.isSameQueryAs(SearchConfig(searchType: SearchType.favorite, keyword: 'paper', searchFavoriteCategoryIndex: 0)), isTrue);
    filter.removeFrom(favorites);
    expect(favorites.toQueryParameters(), {'f_search': 'paper'});
    expect(favorites.pageAtLeast, 20);
    expect(favorites.isSameQueryAs(SearchConfig(searchType: SearchType.popular, keyword: 'paper')), isFalse);
  });
}
