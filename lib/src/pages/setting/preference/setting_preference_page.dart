import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../../config/ui_config.dart';
import '../../../consts/locale_consts.dart';
import '../../../extension/widget_extension.dart';
import '../../../l18n/locale_text.dart';
import '../../../model/jh_layout.dart';
import '../../../model/tab_bar_icon.dart';
import '../../../routes/routes.dart';
import '../../../service/tag_search_order_service.dart';
import '../../../service/tag_translation_service.dart';
import '../../../setting/preference_setting.dart';
import '../../../setting/style_setting.dart';
import '../../../utils/locale_util.dart';
import '../../../utils/route_util.dart';
import '../../../widget/loading_state_indicator.dart';
import '../../download/download_base_page.dart';
import '../setting_controls.dart';

class SettingPreferencePage extends StatelessWidget {
  const SettingPreferencePage({super.key});

  static final _languages = LocaleText().keys.keys.map(localeCode2Locale).toList(growable: false);
  static const _defaultTabs = [
    TabBarIconNameEnum.home,
    TabBarIconNameEnum.popular,
    TabBarIconNameEnum.ranklist,
    TabBarIconNameEnum.favorite,
    TabBarIconNameEnum.watched,
  ];

  @override
  Widget build(BuildContext context) => settingPage(context, 'preferenceSetting', _tiles);

  List<Widget> _tiles() {
    final prefs = preferenceSetting;
    final v2 = styleSetting.isInV2Layout;
    final translation = tagTranslationService;
    final order = tagSearchOrderOptimizationService;
    return [
      settingDropdown('language', prefs.locale.value, _languages, prefs.saveLanguage,
          label: (locale) => LocaleConsts.localeCode2Description[locale.toString()] ?? locale.toString()),
      _tagDownload(
        'enableTagZHTranslation',
        prefs.enableTagZHTranslation,
        prefs.saveEnableTagZHTranslation,
        loading: translation.loadingState,
        version: translation.timeStamp,
        progress: translation.downloadProgress,
        refresh: translation.fetchDataFromGithub,
      ),
      _tagDownload(
        'zhTagSearchOrderOptimization',
        prefs.enableTagZHSearchOrderOptimization,
        prefs.saveEnableTagZHSearchOrderOptimization,
        loading: order.loadingState,
        version: order.version,
        progress: order.downloadProgress,
        refresh: order.fetchDataFromGithub,
        hint: 'zhTagSearchOrderOptimizationHint'.tr,
      ),
      settingDropdown('defaultTab', prefs.defaultTab.value, _defaultTabs, prefs.saveDefaultTab),
      settingDropdown('defaultDownloadTab', prefs.defaultDownloadTab.value, DownloadPageGalleryType.values, prefs.saveDefaultDownloadTab),
      if (v2) ...[
        settingSwitch('simpleDashboardMode', prefs.simpleDashboardMode, prefs.saveSimpleDashboardMode, hint: 'simpleDashboardModeHint'.tr),
        settingSwitch('hideBottomBar', prefs.hideBottomBar, prefs.saveHideBottomBar),
      ],
      if (UIConfig.isMacOS && styleSetting.actualLayout == LayoutMode.mobileV2 && !prefs.hideBottomBar.value)
        settingDropdown(
          'pinnedBottomTab',
          prefs.pinnedBottomTab.value?.name ?? 'none',
          ['none', for (final tab in PreferenceSetting.bottomTabChoices) tab.name],
          (name) => prefs.savePinnedBottomTab(name == 'none' ? null : TabBarIconNameEnum.values.byName(name)),
          label: (name) => name.tr,
        ),
      if (v2 || styleSetting.isInDesktopLayout)
        settingDropdown(
          'hideScroll2TopButton',
          prefs.hideScroll2TopButton.value,
          Scroll2TopButtonModeEnum.values,
          prefs.saveHideScroll2TopButton,
          label: (mode) => switch (mode) {
            Scroll2TopButtonModeEnum.scrollUp => 'whenScrollUp'.tr,
            Scroll2TopButtonModeEnum.scrollDown => 'whenScrollDown'.tr,
            _ => mode.name.tr,
          },
        ),
      settingSwitch('preloadGalleryCover', prefs.preloadGalleryCover, prefs.savePreloadGalleryCover, hint: 'preloadGalleryCoverHint'.tr),
      settingSwitch('enableSwipeBackGesture', prefs.enableSwipeBackGesture, prefs.saveEnableSwipeBackGesture, hint: 'needRestart'.tr),
      if (v2) ...[
        settingSwitch('enableLeftMenuDrawerGesture', prefs.enableLeftMenuDrawerGesture, prefs.saveEnableLeftMenuDrawerGesture),
        settingSwitch('enableQuickSearchDrawerGesture', prefs.enableQuickSearchDrawerGesture, prefs.saveEnableQuickSearchDrawerGesture),
        _drawerWidth(prefs),
      ],
      if (GetPlatform.isMacOS) settingSwitch('readFromCover', prefs.readFromCover, prefs.saveReadFromCover),
      settingSwitch('showAllGalleryTitles', prefs.showAllGalleryTitles, prefs.saveShowAllGalleryTitles, hint: 'showAllGalleryTitlesHint'.tr),
      settingSwitch('showGalleryTagVoteStatus', prefs.showGalleryTagVoteStatus, prefs.saveShowGalleryTagVoteStatus,
          hint: 'showGalleryTagVoteStatusHint'.tr),
      settingSwitch('showComments', prefs.showComments, prefs.saveShowComments, hint: 'showCommentsHint'.tr),
      settingSwitch('showAllComments', prefs.showAllComments, prefs.saveShowAllComments, hint: 'showAllCommentsHint'.tr),
      settingSwitch('enableDefaultFavorite', prefs.enableDefaultFavorite, prefs.saveEnableDefaultFavorite,
          hint: prefs.enableDefaultFavorite.value ? 'enableDefaultFavoriteHint'.tr : 'disableDefaultFavoriteHint'.tr),
      settingSwitch('enableDefaultTagSet', prefs.enableDefaultTagSet, prefs.saveEnableDefaultTagSet,
          hint: prefs.enableDefaultTagSet.value ? 'enableDefaultTagSetHint'.tr : 'disableDefaultTagSetHint'.tr),
      if (GetPlatform.isDesktop && styleSetting.isInDesktopLayout)
        settingSwitch('launchInFullScreen', prefs.launchInFullScreen, prefs.saveLaunchInFullScreen, hint: 'launchInFullScreenHint'.tr),
      settingDropdown('searchBehaviour', prefs.searchBehaviour.value, SearchBehaviour.values, prefs.saveTagSearchConfig,
          hint: '${prefs.searchBehaviour.value.name}Hint'.tr),
      if (prefs.enableTagZHTranslation.value)
        settingSwitch('showR18GImageDirectly', prefs.showR18GImageDirectly, prefs.saveShowR18GImageDirectly).fadeIn(const Key('showR18GImageDirectly')),
      settingSwitch('showUtcTime', prefs.showUtcTime, prefs.saveShowUtcTime),
      settingSwitch('showDawnInfo', prefs.showDawnInfo, prefs.saveShowDawnInfo),
      settingSwitch('showEncounterMonster', prefs.showHVInfo, prefs.saveShowHVInfo),
      _blockedUsers(prefs),
      settingSwitch('confirmDestructiveActions', prefs.confirmDestructiveActions, prefs.saveConfirmDestructiveActions,
          hint: 'confirmDestructiveActionsHint'.tr),
      ListTile(
        title: Text('blockingRules'.tr),
        subtitle: Text('blockingRulesHint'.tr),
        trailing: const Icon(Icons.keyboard_arrow_right),
        onTap: () => toRoute(Routes.blockingRules),
      ),
    ];
  }

  Widget _tagDownload(
    String title,
    RxBool enabled,
    ValueChanged<bool> save, {
    required Rx<LoadingState> loading,
    required RxnString version,
    required RxString progress,
    required VoidCallback refresh,
    String? hint,
  }) {
    return Obx(() {
      const small = TextStyle(fontSize: 12);
      return ListTile(
        title: Text(title.tr),
        subtitle: switch (loading.value) {
          LoadingState.success when version.value != null => Text('${'version'.tr}: ${version.value}', style: small),
          LoadingState.loading => Text('${'downloadTagTranslationHint'.tr}${progress.value}', style: small),
          LoadingState.error => Text('downloadFailed'.tr, style: small),
          _ => hint == null ? null : Text(hint),
        },
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LoadingStateIndicator(
              useCupertinoIndicator: true,
              loadingState: loading.value,
              indicatorRadius: 10,
              width: 40,
              idleWidgetBuilder: () => IconButton(onPressed: refresh, icon: const Icon(Icons.refresh)),
              errorWidgetSameWithIdle: true,
              successWidgetSameWithIdle: true,
            ),
            Switch(
              value: enabled.value,
              onChanged: (next) {
                save(next);
                if (next && loading.value != LoadingState.success) {
                  refresh();
                }
              },
            ),
          ],
        ),
      );
    });
  }

  Widget _drawerWidth(PreferenceSetting prefs) {
    return settingControl('drawerGestureEdgeWidth', (context, stacked) {
      return SizedBox(
        width: stacked ? double.infinity : 180,
        child: Obx(() => SliderTheme(
              data: SliderTheme.of(context).copyWith(showValueIndicator: ShowValueIndicator.onDrag),
              child: Slider(
                min: PreferenceSetting.minDrawerWidth.toDouble(),
                max: PreferenceSetting.maxDrawerWidth.toDouble(),
                label: prefs.drawerGestureEdgeWidth.value.toString(),
                value: prefs.drawerGestureEdgeWidth.value.toDouble(),
                onChanged: (value) => prefs.drawerGestureEdgeWidth.value = value.toInt(),
                onChangeEnd: (value) => prefs.saveDrawerGestureEdgeWidth(value.toInt()),
              ),
            )),
      );
    }, inlineWidth: 440);
  }

  Widget _blockedUsers(PreferenceSetting prefs) {
    return ListTile(
      title: Text('useBuiltInBlockedUsers'.tr),
      subtitle: Text('useBuiltInBlockedUsersHint'.tr),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.help),
            onPressed: () => launchUrlString(
              'https://raw.githubusercontent.com/jiangtian616/JHenTai/refs/heads/master/built_in_blocked_user.json',
              mode: LaunchMode.externalApplication,
            ),
          ),
          Switch(value: prefs.useBuiltInBlockedUsers.value, onChanged: prefs.saveUseBuiltInBlockedUsers),
        ],
      ),
    );
  }
}
