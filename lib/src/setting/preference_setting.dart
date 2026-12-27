import 'dart:convert';
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/download_page_gallery_type.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';

import '../enum/eh_namespace.dart';
import '../model/detail_action.dart';
import '../service/jh_service.dart';
import '../utils/locale_util.dart';
import 'setting_values.dart';

PreferenceSetting preferenceSetting = PreferenceSetting();

class PreferenceSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  Rx<Locale> locale = computeDefaultLocale(PlatformDispatcher.instance.locale).obs;
  RxBool enableTagZHTranslation = false.obs;
  RxBool enableTagZHSearchOrderOptimization = false.obs;
  final tagSuggestionNamespacePriorities = Rx<List<EHNamespace>>(const []);
  Rx<TabBarIconNameEnum> defaultTab = TabBarIconNameEnum.home.obs;
  RxBool simpleDashboardMode = false.obs;
  RxBool hideBottomBar = false.obs;
  static const bottomTabChoices = [TabBarIconNameEnum.favorite, TabBarIconNameEnum.watched, TabBarIconNameEnum.ranklist];
  final macDetailActions = const DetailActionSettings.defaults().obs;
  final pinnedBottomTab = Rxn<TabBarIconNameEnum>();
  Rx<Scroll2TopButtonModeEnum> hideScroll2TopButton = Scroll2TopButtonModeEnum.scrollDown.obs;
  Set<String> hiddenPopularCategories = const {};
  RxBool preloadGalleryCover = false.obs;
  RxBool enableSwipeBackGesture = true.obs;
  RxBool enableLeftMenuDrawerGesture = true.obs;
  RxBool enableQuickSearchDrawerGesture = true.obs;
  static const minDrawerWidth = 20;
  static const maxDrawerWidth = 300;
  RxInt drawerGestureEdgeWidth = 100.obs;
  RxBool readFromCover = false.obs;
  RxBool showAllGalleryTitles = false.obs;
  RxBool showGalleryTagVoteStatus = false.obs;
  RxBool showComments = true.obs;
  RxBool showAllComments = false.obs;
  RxBool enableDefaultFavorite = false.obs;
  RxBool enableDefaultTagSet = true.obs;
  RxBool launchInFullScreen = false.obs;
  Rx<SearchBehaviour> searchBehaviour = SearchBehaviour.inheritAll.obs;
  RxBool showR18GImageDirectly = false.obs;
  RxBool showUtcTime = false.obs;
  RxBool showDawnInfo = false.obs;
  RxBool showHVInfo = false.obs;
  RxBool useBuiltInBlockedUsers = true.obs;
  Rx<DownloadPageGalleryType> defaultDownloadTab = DownloadPageGalleryType.download.obs;
  RxBool confirmDestructiveActions = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.preferenceSetting;

  @override
  void applyBeanConfig(String configString) {
    final map = decodeSettings(configString);
    if (map == null) {
      return;
    }

    final code = map['locale'];
    if (code is String) {
      final parts = code.split('_');
      if (parts.length <= 3 && parts.every((part) => part.isNotEmpty)) {
        locale.value = computeDefaultLocale(localeCode2Locale(code));
      }
    }
    showR18GImageDirectly.restore(map['showR18GImageDirectly']);
    enableSwipeBackGesture.restore(map['enableSwipeBackGesture']);
    enableTagZHTranslation.restore(map['enableTagZHTranslation']);
    enableTagZHSearchOrderOptimization.restore(map['enableTagZHSearchOrderOptimization']);
    final priorities = map['tagSuggestionNamespacePriorities'];
    _setTagSuggestionNamespacePriorities(
      priorities is List ? priorities.whereType<String>().map(EHNamespace.findNameSpaceFromDescOrAbbr).nonNulls : const [],
    );
    defaultTab.value = indexedSetting(TabBarIconNameEnum.values, map['defaultTab']) ?? TabBarIconNameEnum.home;
    final hidden = map['hiddenPopularCategories'];
    hiddenPopularCategories = hidden is List ? Set.unmodifiable(hidden.whereType<String>().where((name) => name.isNotEmpty)) : const {};
    preloadGalleryCover.restore(map['preloadGalleryCover']);
    enableLeftMenuDrawerGesture.restore(map['enableLeftMenuDrawerGesture']);
    enableQuickSearchDrawerGesture.restore(map['enableQuickSearchDrawerGesture']);
    drawerGestureEdgeWidth.restore(boundedSetting(map['drawerGestureEdgeWidth'], minDrawerWidth, maxDrawerWidth));
    simpleDashboardMode.restore(map['simpleDashboardMode']);
    hideBottomBar.restore(map['hideBottomBar']);
    macDetailActions.value = DetailActionSettings.fromConfig(map['macDetailActions']);
    pinnedBottomTab.value = bottomTabChoices.firstWhereOrNull((tab) => tab.name == map['pinnedBottomTab']);
    hideScroll2TopButton.value = indexedSetting(Scroll2TopButtonModeEnum.values, map['hideScroll2TopButton']) ?? Scroll2TopButtonModeEnum.scrollDown;
    readFromCover.value = map['readFromCover'] == true;
    showAllGalleryTitles.restore(map['showAllGalleryTitles']);
    showGalleryTagVoteStatus.restore(map['showGalleryTagVoteStatus']);
    showComments.restore(map['showComments']);
    showAllComments.restore(map['showAllComments']);
    searchBehaviour.value = indexedSetting(SearchBehaviour.values, map['tagSearchConfig']) ?? SearchBehaviour.inheritAll;
    enableDefaultFavorite.restore(map['enableDefaultFavorite']);
    enableDefaultTagSet.restore(map['enableDefaultTagSet']);
    launchInFullScreen.restore(map['launchInFullScreen']);
    showUtcTime.restore(map['showUtcTime']);
    showDawnInfo.restore(map['showDawnInfo']);
    showHVInfo.restore(map['showHVInfo']);
    useBuiltInBlockedUsers.restore(map['useBuiltInBlockedUsers']);
    defaultDownloadTab.value = indexedSetting(DownloadPageGalleryType.values, map['defaultDownloadTab']) ?? DownloadPageGalleryType.download;
    confirmDestructiveActions.restore(map['confirmDestructiveActions']);
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'locale': locale.value.toString(),
      'showR18GImageDirectly': showR18GImageDirectly.value,
      'enableTagZHTranslation': enableTagZHTranslation.value,
      'enableTagZHSearchOrderOptimization': enableTagZHSearchOrderOptimization.value,
      if (tagSuggestionNamespacePriorities.value.isNotEmpty)
        'tagSuggestionNamespacePriorities': tagSuggestionNamespacePriorities.value.map((namespace) => namespace.desc).toList(),
      'defaultTab': defaultTab.value.index,
      if (hiddenPopularCategories.isNotEmpty) 'hiddenPopularCategories': hiddenPopularCategories.toList(),
      'preloadGalleryCover': preloadGalleryCover.value,
      'enableSwipeBackGesture': enableSwipeBackGesture.value,
      'enableLeftMenuDrawerGesture': enableLeftMenuDrawerGesture.value,
      'enableQuickSearchDrawerGesture': enableQuickSearchDrawerGesture.value,
      'drawerGestureEdgeWidth': drawerGestureEdgeWidth.value,
      'simpleDashboardMode': simpleDashboardMode.value,
      'hideBottomBar': hideBottomBar.value,
      if (macDetailActions.value.hidden.isNotEmpty || !const ListEquality<DetailAction>().equals(macDetailActions.value.order, DetailAction.values))
        'macDetailActions': macDetailActions.value.toConfig(),
      if (pinnedBottomTab.value != null) 'pinnedBottomTab': pinnedBottomTab.value!.name,
      'hideScroll2TopButton': hideScroll2TopButton.value.index,
      'readFromCover': readFromCover.value,
      'showAllGalleryTitles': showAllGalleryTitles.value,
      'showGalleryTagVoteStatus': showGalleryTagVoteStatus.value,
      'showComments': showComments.value,
      'showAllComments': showAllComments.value,
      'tagSearchConfig': searchBehaviour.value.index,
      'enableDefaultFavorite': enableDefaultFavorite.value,
      'enableDefaultTagSet': enableDefaultTagSet.value,
      'launchInFullScreen': launchInFullScreen.value,
      'showUtcTime': showUtcTime.value,
      'showDawnInfo': showDawnInfo.value,
      'showHVInfo': showHVInfo.value,
      'useBuiltInBlockedUsers': useBuiltInBlockedUsers.value,
      'defaultDownloadTab': defaultDownloadTab.value.index,
      'confirmDestructiveActions': confirmDestructiveActions.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveLanguage(Locale locale) async {
    final supported = computeDefaultLocale(locale);
    await this.locale.saveFor(this, supported, message: 'saveLanguage:$supported');
    Get.updateLocale(supported);
  }

  Future<void> saveDefaultTab(TabBarIconNameEnum value) => defaultTab.saveFor(this, value, message: 'saveDefaultTab:$value');

  Future<void> saveEnableTagZHTranslation(bool value) =>
      enableTagZHTranslation.saveFor(this, value, message: 'saveEnableTagZHTranslation:$value');

  Future<void> saveEnableTagZHSearchOrderOptimization(bool value) =>
      enableTagZHSearchOrderOptimization.saveFor(this, value, message: 'saveEnableTagZHSearchOrderOptimization:$value');

  Future<void> saveTagSuggestionNamespacePriorities(Iterable<EHNamespace> priorities) async {
    _setTagSuggestionNamespacePriorities(priorities);
    await saveBeanConfig();
  }

  void _setTagSuggestionNamespacePriorities(Iterable<EHNamespace> priorities) {
    final next = List<EHNamespace>.unmodifiable(priorities.where((namespace) => namespace != EHNamespace.rows).toSet());
    if (!const ListEquality<EHNamespace>().equals(next, tagSuggestionNamespacePriorities.value)) {
      tagSuggestionNamespacePriorities.value = next;
    }
  }

  Future<void> saveSimpleDashboardMode(bool value) => simpleDashboardMode.saveFor(this, value, message: 'saveSimpleDashboardMode:$value');

  Future<void> saveMacDetailActions(DetailActionSettings settings) async {
    final previous = macDetailActions.value;
    macDetailActions.value = settings;
    try {
      await saveBeanConfig();
    } catch (_) {
      macDetailActions.value = previous;
      rethrow;
    }
  }

  Future<void> savePinnedBottomTab(TabBarIconNameEnum? tab) async {
    if (tab == null || bottomTabChoices.contains(tab)) {
      await pinnedBottomTab.saveFor(this, tab);
    }
  }

  Future<void> saveHideBottomBar(bool value) => hideBottomBar.saveFor(this, value, message: 'saveHideBottomBar:$value');

  Future<void> saveHiddenPopularCategories(Set<String> categories) async {
    final previous = hiddenPopularCategories;
    hiddenPopularCategories = Set.unmodifiable(categories);
    try {
      await saveBeanConfig();
    } catch (_) {
      hiddenPopularCategories = previous;
      rethrow;
    }
  }

  Future<void> savePreloadGalleryCover(bool value) => preloadGalleryCover.saveFor(this, value, message: 'savePreloadGalleryCover:$value');

  Future<void> saveEnableSwipeBackGesture(bool value) =>
      enableSwipeBackGesture.saveFor(this, value, message: 'saveEnableSwipeBackGesture:$value');

  Future<void> saveEnableLeftMenuDrawerGesture(bool value) =>
      enableLeftMenuDrawerGesture.saveFor(this, value, message: 'saveEnableLeftMenuDrawerGesture:$value');

  Future<void> saveEnableQuickSearchDrawerGesture(bool value) =>
      enableQuickSearchDrawerGesture.saveFor(this, value, message: 'saveEnableQuickSearchDrawerGesture:$value');

  Future<void> saveDrawerGestureEdgeWidth(int value) =>
      drawerGestureEdgeWidth.saveFor(this, value.clamp(minDrawerWidth, maxDrawerWidth), message: 'saveDrawerGestureEdgeWidth:$value');

  Future<void> saveHideScroll2TopButton(Scroll2TopButtonModeEnum value) =>
      hideScroll2TopButton.saveFor(this, value, message: 'saveHideScroll2TopButton:$value');

  Future<void> saveReadFromCover(bool value) => readFromCover.saveFor(this, value);

  Future<void> saveShowAllGalleryTitles(bool value) => showAllGalleryTitles.saveFor(this, value, message: 'saveShowAllGalleryTitles:$value');

  Future<void> saveShowGalleryTagVoteStatus(bool value) =>
      showGalleryTagVoteStatus.saveFor(this, value, message: 'saveShowGalleryTagVoteStatus:$value');

  Future<void> saveShowComments(bool value) => showComments.saveFor(this, value, message: 'saveShowComments:$value');

  Future<void> saveShowAllComments(bool value) => showAllComments.saveFor(this, value, message: 'saveShowAllComments:$value');

  Future<void> saveEnableDefaultFavorite(bool value) => enableDefaultFavorite.saveFor(this, value, message: 'saveEnableDefaultFavorite:$value');

  Future<void> saveEnableDefaultTagSet(bool value) => enableDefaultTagSet.saveFor(this, value, message: 'saveEnableDefaultTagSet:$value');

  Future<void> saveLaunchInFullScreen(bool value) => launchInFullScreen.saveFor(this, value, message: 'saveLaunchInFullScreen:$value');

  Future<void> saveTagSearchConfig(SearchBehaviour value) => searchBehaviour.saveFor(this, value, message: 'saveTagSearchConfig:$value');

  Future<void> saveShowR18GImageDirectly(bool value) => showR18GImageDirectly.saveFor(this, value, message: 'saveShowR18GImageDirectly:$value');

  Future<void> saveShowUtcTime(bool value) => showUtcTime.saveFor(this, value, message: 'saveShowUtcTime:$value');

  Future<void> saveShowDawnInfo(bool value) => showDawnInfo.saveFor(this, value, message: 'saveShowDawnInfo:$value');

  Future<void> saveShowHVInfo(bool value) => showHVInfo.saveFor(this, value, message: 'saveShowHVInfo:$value');

  Future<void> saveUseBuiltInBlockedUsers(bool value) =>
      useBuiltInBlockedUsers.saveFor(this, value, message: 'saveUseBuiltInBlockedUsers:$value');

  Future<void> saveDefaultDownloadTab(DownloadPageGalleryType value) =>
      defaultDownloadTab.saveFor(this, value, message: 'saveDefaultDownloadTab:$value');

  Future<void> saveConfirmDestructiveActions(bool value) =>
      confirmDestructiveActions.saveFor(this, value, message: 'saveConfirmDestructiveActions:$value');
}

enum Scroll2TopButtonModeEnum { scrollUp, scrollDown, never, always }

enum SearchBehaviour { inheritAll, inheritPartially, none }
