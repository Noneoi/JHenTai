import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/active_search_filter.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/pages/search/desktop/macos_search_filter_label.dart';

// Independent of the dialog's category definitions and their display order.
const _text = 'title:"Field  notes"  海';
const _query = {
  'f_search': '$_text language:"french"',
  'f_sh': 'on',
  'f_sto': 'on',
  'f_spf': 7,
  'f_spt': 50,
  'f_srdd': 4,
  'f_sfl': 'on',
  'f_sfu': 'on',
  'f_sft': 'on',
};

Map<String, dynamic> _stored(int mask) => {
      'searchType': 0,
      'publishDateOrder': 'oldestFirst',
      'includeDoujinshi': mask & 2 == 0,
      'includeManga': mask & 4 == 0,
      'includeArtistCG': mask & 8 == 0,
      'includeGameCg': mask & 16 == 0,
      'includeWestern': mask & 512 == 0,
      'includeNonH': mask & 256 == 0,
      'includeImageSet': mask & 32 == 0,
      'includeCosplay': mask & 64 == 0,
      'includeAsianPorn': mask & 128 == 0,
      'includeMisc': mask & 1 == 0,
      'keyword': _text,
      'tags': null,
      'language': 'french',
      'searchExpungedGalleries': true,
      'onlyShowGalleriesWithTorrents': true,
      'pageAtLeast': 7,
      'pageAtMost': 50,
      'minimumRating': 4,
      'disableFilterForLanguage': true,
      'disableFilterForUploader': true,
      'disableFilterForTags': true,
      'searchFavoriteCategoryIndex': 0,
    };

SearchConfig _roundTrip(SearchConfig config) => SearchConfig.fromJson(jsonDecode(jsonEncode(config)) as Map<String, dynamic>);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all 1024 stored category masks survive copying, serialization and both site queries', () {
    for (var mask = 0; mask < 1024; mask++) {
      final stored = _stored(mask);
      final copy = SearchConfig.fromJson(stored).copyWith();
      final reopened = _roundTrip(copy);
      final expected = {..._query, 'f_cats': mask};
      expect(reopened.toJson(), stored, reason: 'stored mask $mask');
      expect(reopened.toQueryParameters(), expected, reason: 'gallery mask $mask');
      expect(reopened.copyWith(searchType: SearchType.watched).toQueryParameters(), expected, reason: 'watched mask $mask');
    }
  });

  test('detail searches and toggles agree on each bit without changing their source', () {
    const bits = {
      'Doujinshi': 2,
      'Manga': 4,
      'Image Set': 32,
      'Game CG': 16,
      'Artist CG': 8,
      'Cosplay': 64,
      'Non-H': 256,
      'Asian Porn': 128,
      'Western': 512,
      'Misc': 1,
    };
    expect(SearchCategory.values.map((category) => category.name), bits.keys);
    final watched = SearchConfig.fromJson(_stored(33)).copyWith(searchType: SearchType.watched);
    expect(watched.toPath(), EHConsts.EWatched);
    final favorite = watched.copyWith(searchType: SearchType.favorite);
    expect(_roundTrip(favorite).toQueryParameters(), {'f_search': _query['f_search'], 'favcat': 0});
    for (final category in SearchCategory.values) {
      final bit = bits[category.name]!;
      final toggled = watched.copyWith()..enableAllCategories();
      category.toggle(toggled);
      expect(toggled.toQueryParameters()['f_cats'], bit);
      toggled.disableAllCategories();
      expect(toggled.toQueryParameters()['f_cats'], 1023);
      category.toggle(toggled);
      final only = watched.forGalleryCategory(category.name)!;
      expect(only.searchType, SearchType.gallery);
      expect(only.toPath(), EHConsts.EIndex);
      expect(only.searchFavoriteCategoryIndex, isNull);
      expect(only.publishDateOrder, PublishDateOrder.oldestFirst);
      expect(only.toQueryParameters(), {..._query, 'f_cats': 1023 ^ bit});
      expect(only.toQueryParameters(), toggled.toQueryParameters());
      expect(favorite.forGalleryCategory(category.name)!.toQueryParameters(), {'f_search': _query['f_search'], 'f_cats': 1023 ^ bit});
    }
    expect(watched.forGalleryCategory('Private'), isNull);
    expect(watched.forGalleryCategory('manga'), isNull);
    expect(watched.toQueryParameters(), {..._query, 'f_cats': 33});
    expect(favorite.searchFavoriteCategoryIndex, 0);
    expect(SearchConfig.nonHOnly().toQueryParameters(), {'f_cats': 767});
    expect(SearchConfig.nonHOnly(includeManga: true).copyWith(includeNonH: false).toQueryParameters(), {'f_cats': 1019});
  });

  test('legacy raw tags and unfinished phrases keep their executable and editable forms', () {
    final legacy = _stored(36)
      ..remove('publishDateOrder')
      ..['tags'] = [
        {'namespace': '', '_key': r'~group:"old  notes$"'},
        {'namespace': 'artist', '_key': 'paper boat', 'tagName': '纸舟'},
      ];
    final original = SearchConfig.fromJson(legacy);
    const words = r'title:"Field  notes"  海 ~group:"old  notes$" artist:"paper boat$" language:"french"';
    expect(original.publishDateOrder, PublishDateOrder.newestFirst);
    expect(_roundTrip(original).toQueryParameters(), {..._query, 'f_search': words, 'f_cats': 36});
    final edited = original.copyWith(keyword: 'title:"unfinished  text', tags: [])..setAiExclusion(true);
    final reopened = _roundTrip(edited);
    expect(reopened.keyword, 'title:"unfinished  text');
    expect(reopened.tags!.single.isAiExclusionShortcut, isTrue);
    expect(reopened.computeFullKeywords(), r'-other:"ai generated$" title:"unfinished  text');
    reopened.setAiExclusion(false);
    expect(reopened.computeFullKeywords(), 'title:"unfinished  text');
    expect(original.toQueryParameters()['f_search'], words);
  });

  test('category chips use the shorter list, breaking ties in display order in every locale', () {
    final translations = LocaleText().keys;
    Get.addTranslations(translations);
    final previousLocale = Get.locale;
    addTearDown(() {
      Get.locale = previousLocale;
      Get.reset();
    });
    String label(SearchConfig config) => macosSearchFilterLabel(ActiveSearchFilter.fromConfig(config).single, config);
    for (final code in translations.keys) {
      final parts = code.split('_');
      Get.locale = Locale(parts.first, parts.last);
      final none = SearchConfig()..disableAllCategories();
      expect(label(none), '${'category'.tr} · ${'none'.tr}');
      final excluded = SearchConfig(includeMisc: false, includeArtistCG: false, includeImageSet: false);
      final names = ['Image Set'.tr, 'Artist CG'.tr, 'Misc'.tr].join(' / ');
      expect(label(excluded), 'searchExceptCategories'.trParams({'categories': names}));
      final tie = SearchConfig(includeMisc: false, includeWestern: false, includeNonH: false, includeAsianPorn: false, includeCosplay: false);
      final included = ['Doujinshi'.tr, 'Manga'.tr, 'Image Set'.tr, 'Game CG'.tr, 'Artist CG'.tr].join(' / ');
      expect(label(tie), '${'category'.tr} · $included');
    }
  });
}
