import 'dart:convert';

import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_state.dart';

import '../../../config/ui_config.dart';
import '../../../enum/config_enum.dart';
import '../../../model/search_config.dart';
import '../../../service/local_config_service.dart';
import '../../../setting/preference_setting.dart';
import '../../base/base_page_logic.dart';
import '../mixin/search_page_logic_mixin.dart';

class SearchPageMobileV2Logic extends BasePageLogic with SearchPageLogicMixin {
  @override
  final SearchPageMobileV2State state = SearchPageMobileV2State();

  /// there may be more than one DetailsPages in route stack at same time, eg: tag a link in a comment.
  /// use this param as a 'tag' to get target [DetailsPageLogic] and [DetailsPageState].
  static final List<SearchPageMobileV2Logic> stack = <SearchPageMobileV2Logic>[];

  static SearchPageMobileV2Logic? get current => stack.isEmpty ? null : stack.last;

  final NewSearchArgument? argument;

  SearchPageMobileV2Logic([this.argument]) {
    stack.add(this);
  }

  @override
  Future<void> onReady() async {
    await state.searchConfigInitCompleter.future;
    if (isClosed) {
      return;
    }

    String? keyword;
    SearchBehaviour searchBehaviour = preferenceSetting.searchBehaviour.value;
    SearchConfig? rewriteSearchConfig;

    final argument = this.argument;
    if (argument != null) {
      final position = argument.resumePosition;
      if (UIConfig.isMacOS && position != null) {
        await openInitialSearchResume(position, argument.resumeSiteRevision);
        return;
      }

      keyword = argument.keyword;
      searchBehaviour = argument.keywordSearchBehaviour ?? preferenceSetting.searchBehaviour.value;
      rewriteSearchConfig = argument.rewriteSearchConfig;
    }

    if (rewriteSearchConfig != null) {
      state.searchConfig = rewriteSearchConfig.copyWith();
    } else if (searchBehaviour == SearchBehaviour.inheritAll) {
      state.searchConfig.keyword = keyword;
    } else if (searchBehaviour == SearchBehaviour.inheritPartially) {
      state.searchConfig.keyword = keyword;
      state.searchConfig.language = null;
      state.searchConfig.enableAllCategories();
    } else if (searchBehaviour == SearchBehaviour.none) {
      state.searchConfig = SearchConfig(keyword: keyword);
    }

    if (argument?.searchSite != null) {
      await refreshSearchResults(searchSite: argument!.searchSite);
    } else if (argument != null) {
      handleClearAndRefresh();
    }
  }

  @override
  void onClose() {
    super.onClose();
    stack.remove(this);
  }

  @override
  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig.copyWith(keyword: '', tags: [])),
    );
  }
}
