import 'package:get/get.dart';

import '../../../consts/locale_consts.dart';
import '../../../database/database.dart';
import '../../../enum/eh_namespace.dart';
import '../../../model/active_search_filter.dart';
import '../../../model/search_config.dart';
import '../../../model/search_tag.dart';
import '../../../setting/favorite_setting.dart';
import '../../../setting/preference_setting.dart';

String macosSearchFilterLabel(ActiveSearchFilter filter, SearchConfig config) {
  switch (filter.kind) {
    case SearchFilterKind.tag:
      return macosSearchTagLabel(config.tags![filter.tagIndex!]);
    case SearchFilterKind.categories:
      return _categoryLabel(config);
    case SearchFilterKind.language:
      return macosSearchLanguageName(config.language!);
    case SearchFilterKind.minimumPages:
      return 'searchMinPages'.trParams({'count': config.pageAtLeast.toString()});
    case SearchFilterKind.maximumPages:
      return 'searchMaxPages'.trParams({'count': config.pageAtMost.toString()});
    case SearchFilterKind.minimumRating:
      return '${'minimumRating'.tr} ${config.minimumRating}';
    case SearchFilterKind.onlyExpunged:
      return 'onlySearchExpungedGalleries'.tr;
    case SearchFilterKind.onlyTorrents:
      return 'onlyShowGalleriesWithTorrents'.tr;
    case SearchFilterKind.disableLanguageFilter:
      return 'disableFilterForLanguage'.tr;
    case SearchFilterKind.disableUploaderFilter:
      return 'disableFilterForUploader'.tr;
    case SearchFilterKind.disableTagFilter:
      return 'disableFilterForTags'.tr;
    case SearchFilterKind.favoriteCategory:
      final index = config.searchFavoriteCategoryIndex!;
      final names = favoriteSetting.favoriteTagNames;
      final name = index >= 0 && index < names.length ? names[index] : '';
      return 'searchFavoriteCategory'.trParams({'name': name.isEmpty || name == 'Favorite $index' ? '$index' : name});
  }
}

String macosSearchTagLabel(TagData tag) {
  if (tag.namespace.isEmpty) {
    return tag.key;
  }
  final namespace = EHNamespace.findNameSpaceFromDescOrAbbr(tag.namespace)?.desc ?? tag.namespace;
  final name = namespace == 'language' ? macosSearchLanguageName(tag.key) : (preferenceSetting.enableTagZHTranslation.value ? tag.tagName : null) ?? tag.key;
  return '${tag.searchOperator.prefix}${namespace.tr}:$name';
}

String macosSearchLanguageName(String language) {
  final key = language.trim().toLowerCase();
  if (key.isEmpty) {
    return 'language'.tr;
  }
  return LocaleConsts.language2Abbreviation.containsKey(key) ? key.tr : language;
}

String _categoryLabel(SearchConfig config) {
  final categories = {
    'Doujinshi': config.includeDoujinshi,
    'Manga': config.includeManga,
    'Image Set': config.includeImageSet,
    'Game CG': config.includeGameCg,
    'Artist CG': config.includeArtistCG,
    'Cosplay': config.includeCosplay,
    'Non-H': config.includeNonH,
    'Asian Porn': config.includeAsianPorn,
    'Western': config.includeWestern,
    'Misc': config.includeMisc,
  };
  final included = <String>[];
  final excluded = <String>[];
  categories.forEach((name, enabled) => (enabled ? included : excluded).add(name.tr));
  if (excluded.isNotEmpty && excluded.length < included.length) {
    return 'searchExceptCategories'.trParams({'categories': excluded.join(' / ')});
  }
  return '${'category'.tr} · ${included.isEmpty ? 'none'.tr : included.join(' / ')}';
}
