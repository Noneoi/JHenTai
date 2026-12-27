import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';

import '../model/jh_layout.dart';
import 'setting_values.dart';

StyleSetting styleSetting = StyleSetting();

class StyleSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  Rx<ThemeMode> themeMode = ThemeMode.system.obs;
  Rx<Color> lightThemeColor = UIConfig.defaultLightThemeColor.obs;
  Rx<Color> darkThemeColor = UIConfig.defaultDarkThemeColor.obs;
  Rx<ListMode> listMode = ListMode.listWithTags.obs;
  RxnInt crossAxisCountInWaterFallFlow = RxnInt(null);
  RxnInt crossAxisCountInGridDownloadPageForGroup = RxnInt(null);
  RxnInt crossAxisCountInGridDownloadPageForGallery = RxnInt(null);
  RxnInt crossAxisCountInDetailPage = RxnInt(null);
  RxMap<String, ListMode> pageListMode = <String, ListMode>{}.obs;
  RxBool moveCover2RightSide = false.obs;
  Rx<LayoutMode> layout = _defaultLayout.obs;

  static LayoutMode get _defaultLayout {
    final view = PlatformDispatcher.instance.views.first;
    if (view.physicalSize.width / view.devicePixelRatio < 600) {
      return LayoutMode.mobileV2;
    }
    return GetPlatform.isDesktop ? LayoutMode.desktop : LayoutMode.tabletV2;
  }

  /// Whether to apply [portraitLayout] or [landscapeLayout] by the current window orientation instead of [layout].
  RxBool layoutFollowOrientation = false.obs;
  Rx<LayoutMode> portraitLayout = LayoutMode.mobileV2.obs;
  Rx<LayoutMode> landscapeLayout = GetPlatform.isDesktop ? LayoutMode.desktop.obs : LayoutMode.tabletV2.obs;

  bool get isInWaterFlowListMode =>
      listMode.value == ListMode.waterfallFlowBig || listMode.value == ListMode.waterfallFlowSmall || listMode.value == ListMode.waterfallFlowMedium;

  Brightness currentBrightness() => themeMode.value == ThemeMode.system
      ? PlatformDispatcher.instance.platformBrightness
      : themeMode.value == ThemeMode.light
          ? Brightness.light
          : Brightness.dark;

  /// If the current window width is too small, App will degrade to mobile mode. Use [actualLayout] to indicate actual layout.
  LayoutMode actualLayout = _defaultLayout;

  bool get isInMobileLayout => actualLayout == LayoutMode.mobileV2 || actualLayout == LayoutMode.mobile;

  bool get isInTabletLayout => actualLayout == LayoutMode.tabletV2 || actualLayout == LayoutMode.tablet;

  bool get isInV1Layout => actualLayout == LayoutMode.mobile || actualLayout == LayoutMode.tablet;

  bool get isInV2Layout => actualLayout == LayoutMode.mobileV2 || actualLayout == LayoutMode.tabletV2;

  bool get isInDesktopLayout => actualLayout == LayoutMode.desktop;

  /// Both the orientation preference and the 600-point breakpoint use the same logical Flutter viewport.
  LayoutMode layoutForViewport(Size viewport) {
    final layoutMode = layoutFollowOrientation.isFalse
        ? layout.value
        : viewport.width > viewport.height
            ? landscapeLayout.value
            : portraitLayout.value;
    if (layoutMode == LayoutMode.mobileV2 || layoutMode == LayoutMode.mobile || viewport.width < 600) {
      return LayoutMode.mobileV2;
    }
    if (layoutMode == LayoutMode.tabletV2 || layoutMode == LayoutMode.tablet) {
      return LayoutMode.tabletV2;
    }
    return LayoutMode.desktop;
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.styleSetting;

  @override
  void applyBeanConfig(String configString) {
    final map = decodeSettings(configString);
    if (map == null) {
      return;
    }
    themeMode.restore(indexedSetting(ThemeMode.values, map['themeMode']));
    lightThemeColor.restore(_themeColor(map['lightThemeColor']));
    darkThemeColor.restore(_themeColor(map['darkThemeColor']));
    listMode.restore(indexedSetting(ListMode.values, map['listMode']));
    crossAxisCountInWaterFallFlow.value = _columns(map['crossAxisCountInWaterFallFlow']);
    crossAxisCountInGridDownloadPageForGroup.value = _columns(map['crossAxisCountInGridDownloadPageForGroup']);
    crossAxisCountInGridDownloadPageForGallery.value = _columns(map['crossAxisCountInGridDownloadPageForGallery']);
    crossAxisCountInDetailPage.value = _columns(map['crossAxisCountInDetailPage']);
    final pages = map['pageListMode'];
    pageListMode.assignAll({
      if (pages is Map<String, Object?>)
        for (final entry in pages.entries)
          if (indexedSetting(ListMode.values, entry.value) case final mode?) entry.key: mode,
    });
    moveCover2RightSide.restore(map['moveCover2RightSide']);
    layout.value = _layout(map['layout'], layout.value);
    layoutFollowOrientation.restore(map['layoutFollowOrientation']);
    portraitLayout.value = _layout(map['portraitLayout'], portraitLayout.value);
    landscapeLayout.value = _layout(map['landscapeLayout'], landscapeLayout.value);
    final view = PlatformDispatcher.instance.views.first;
    actualLayout = layoutForViewport(view.physicalSize / view.devicePixelRatio);
  }

  // Existing colors can be signed or unsigned 32-bit ARGB.
  static Color? _themeColor(Object? value) => value is int && value >= -0x80000000 && value <= 0xffffffff ? Color(value) : null;

  // Waterfall layout allocates per column. Allow custom counts beyond the menu
  // without letting corrupt data request an unbounded allocation.
  static int? _columns(Object? value) => value is int && value > 0 && value <= 1024 ? value : null;

  static LayoutMode _layout(Object? index, LayoutMode fallback) => switch (indexedSetting(LayoutMode.values, index) ?? fallback) {
        LayoutMode.mobile => LayoutMode.mobileV2,
        LayoutMode.tablet => LayoutMode.tabletV2,
        final mode => mode,
      };

  @override
  String toConfigString() {
    return jsonEncode({
      'themeMode': themeMode.value.index,
      'lightThemeColor': lightThemeColor.value.toARGB32(),
      'darkThemeColor': darkThemeColor.value.toARGB32(),
      'listMode': listMode.value.index,
      'crossAxisCountInWaterFallFlow': crossAxisCountInWaterFallFlow.value,
      'crossAxisCountInGridDownloadPageForGroup': crossAxisCountInGridDownloadPageForGroup.value,
      'crossAxisCountInGridDownloadPageForGallery': crossAxisCountInGridDownloadPageForGallery.value,
      'crossAxisCountInDetailPage': crossAxisCountInDetailPage.value,
      'pageListMode': pageListMode.map((route, listMode) => MapEntry(route, listMode.index)),
      'moveCover2RightSide': moveCover2RightSide.value,
      'layout': layout.value.index,
      'layoutFollowOrientation': layoutFollowOrientation.value,
      'portraitLayout': portraitLayout.value.index,
      'landscapeLayout': landscapeLayout.value.index,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {
    ever(themeMode, (_) {
      Get.changeThemeMode(themeMode.value);
    });
  }

  Future<void> saveThemeMode(ThemeMode mode) => themeMode.saveFor(this, mode, message: 'saveThemeMode:${mode.name}');

  Future<void> saveLightThemeColor(Color color) => lightThemeColor.saveFor(this, color, message: 'saveLightThemeColor:$color');

  Future<void> saveDarkThemeColor(Color color) => darkThemeColor.saveFor(this, color, message: 'saveDarkThemeColor:$color');

  Future<void> saveListMode(ListMode mode) => listMode.saveFor(this, mode, message: 'saveListMode:${mode.name}');

  Future<void> saveCrossAxisCountInWaterFallFlow(int? count) =>
      crossAxisCountInWaterFallFlow.saveFor(this, _columns(count), message: 'saveCrossAxisCountInWaterFallFlow:$count');

  Future<void> saveCrossAxisCountInGridDownloadPageForGroup(int? count) =>
      crossAxisCountInGridDownloadPageForGroup.saveFor(this, _columns(count), message: 'saveCrossAxisCountInGridDownloadPageForGroup:$count');

  Future<void> saveCrossAxisCountInGridDownloadPageForGallery(int? count) =>
      crossAxisCountInGridDownloadPageForGallery.saveFor(this, _columns(count), message: 'saveCrossAxisCountInGridDownloadPageForGallery:$count');

  Future<void> saveCrossAxisCountInDetailPage(int? count) =>
      crossAxisCountInDetailPage.saveFor(this, _columns(count), message: 'saveCrossAxisCountInDetailPage:$count');

  Future<void> savePageListMode(String routeName, ListMode? listMode) async {
    log.debug('savePageListMode:$routeName, $listMode');
    if (listMode == null) {
      this.pageListMode.remove(routeName);
    } else {
      this.pageListMode[routeName] = listMode;
    }
    await saveBeanConfig();
  }

  Future<void> saveMoveCover2RightSide(bool value) => moveCover2RightSide.saveFor(this, value, message: 'saveMoveCover2RightSide:$value');

  Future<void> saveLayoutMode(LayoutMode mode) => layout.saveFor(this, mode, message: 'saveLayoutMode:${mode.name}');

  Future<void> saveLayoutFollowOrientation(bool value) =>
      layoutFollowOrientation.saveFor(this, value, message: 'saveLayoutFollowOrientation:$value');

  Future<void> savePortraitLayout(LayoutMode mode) => portraitLayout.saveFor(this, mode, message: 'savePortraitLayout:${mode.name}');

  Future<void> saveLandscapeLayout(LayoutMode mode) => landscapeLayout.saveFor(this, mode, message: 'saveLandscapeLayout:${mode.name}');
}

enum ListMode {
  listWithoutTags,
  listWithTags,
  waterfallFlowSmall,
  waterfallFlowBig,
  flat,
  flatWithoutTags,
  waterfallFlowMedium,
}
