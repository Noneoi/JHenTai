import 'dart:convert';
import 'dart:ui';

import 'package:flutter/painting.dart' show Alignment;
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/service/log.dart';

import '../service/jh_service.dart';
import '../service/macos_reader_super_resolution.dart';
import 'setting_values.dart';

ReadSetting readSetting = ReadSetting();

class ReadSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  RxBool enableImmersiveMode = true.obs;
  RxBool keepScreenAwakeWhenReading = true.obs;
  RxBool enableCustomReadBrightness = false.obs;
  RxInt customBrightness = 50.obs;
  final readerBackground = ReaderBackground.black.obs;
  final readerImageBrightness = 100.obs;
  final trimReaderMargins = false.obs;
  // Older versions displayed 8 but saved 7. Keep existing spacing until edited.
  static const imageSpaces = [0, 2, 4, 6, 7, 8, 10];
  RxInt imageSpace = 6.obs;
  RxBool showThumbnails = true.obs;
  RxBool showScrollBar = true.obs;
  RxBool showStatusInfo = true.obs;
  RxBool enablePageTurnByVolumeKeys = (GetPlatform.isIOS ? false : true).obs;
  RxBool enablePageTurnAnime = true.obs;
  RxBool enableDoubleTapToScaleUp = false.obs;
  static const defaultDoubleTapZoomFactor = 2.5;
  static const doubleTapZoomFactors = [1.5, 2.0, defaultDoubleTapZoomFactor];
  final doubleTapZoomFactor = defaultDoubleTapZoomFactor.obs;
  final wheelZoomModifier = ReaderWheelZoomModifier.control.obs;
  final holdToZoom = false.obs;
  final singlePageStartCorner = ReaderStartCorner.automatic.obs;
  RxBool enableTapDragToScaleUp = false.obs;
  RxBool enableBottomMenu = false.obs;
  RxBool enableAutoSwitchGallery = false.obs;
  Rx<DeviceDirection> deviceDirection = DeviceDirection.followSystem.obs;
  Rx<ReadDirection> readDirection = GetPlatform.isMobile ? ReadDirection.top2bottomList.obs : ReadDirection.left2rightList.obs;
  RxBool enableOrientationSpecificReadDirection = false.obs;
  Rx<ReadDirection> portraitReadDirection = GetPlatform.isMobile ? ReadDirection.top2bottomList.obs : ReadDirection.left2rightList.obs;
  Rx<ReadDirection> landscapeReadDirection = ReadDirection.left2rightList.obs;
  RxBool notchOptimization = false.obs;
  RxInt imageRegionWidthRatio = 100.obs;
  RxInt portraitImageRegionWidthRatio = 100.obs;
  RxInt landscapeImageRegionWidthRatio = 100.obs;
  RxnString tapZoneConfigJson = RxnString();
  RxBool useThirdPartyViewer = false.obs;
  RxnString thirdPartyViewerPath = RxnString();
  RxDouble autoModeInterval = 2.0.obs;
  Rx<AutoModeStyle> autoModeStyle = AutoModeStyle.turnPage.obs;
  Rx<TurnPageMode> turnPageMode = TurnPageMode.adaptive.obs;
  static const preloadChoices = [0, 1, 2, 3, 5, 8, 10];
  RxInt preloadDistance = 1.obs;
  RxInt preloadDistanceLocal = GetPlatform.isIOS ? 3.obs : 8.obs;
  RxInt preloadPageCount = 1.obs;
  RxInt preloadPageCountLocal = 3.obs;
  RxBool displayFirstPageAlone = true.obs;
  RxBool portraitDisplayFirstPageAlone = true.obs;
  RxBool landscapeDisplayFirstPageAlone = true.obs;
  RxBool enableMaxImageKilobyte =
      (GetPlatform.isDesktop || PlatformDispatcher.instance.views.first.physicalSize.width / PlatformDispatcher.instance.views.first.devicePixelRatio >= 600)
          ? false.obs
          : true.obs;
  // The reader multiplies this by 1024 to obtain a signed 64-bit byte count.
  static const maxImageKilobyteLimit = 0x1fffffffffffff;
  RxInt maxImageKilobyte = (1024 * 5).obs;
  final autoUpscaleReaderPages = false.obs;
  final readerUpscaleWidthLimit = MacosReaderSuperResolution.defaultWidthLimit.obs;
  RxBool autoDetectWebtoon = false.obs;

  static bool isListDirection(ReadDirection d) =>
      d == ReadDirection.top2bottomList ||
      d == ReadDirection.left2rightList ||
      d == ReadDirection.right2leftList;

  static bool isDoubleColumnDirection(ReadDirection d) =>
      d == ReadDirection.left2rightDoubleColumn || d == ReadDirection.right2leftDoubleColumn;

  static bool isSinglePageDirection(ReadDirection d) =>
      d == ReadDirection.left2rightSinglePage ||
      d == ReadDirection.right2leftSinglePage ||
      d == ReadDirection.left2rightSinglePageFitWidth ||
      d == ReadDirection.right2leftSinglePageFitWidth;

  static bool isFitWidthDirection(ReadDirection d) =>
      d == ReadDirection.left2rightSinglePageFitWidth || d == ReadDirection.right2leftSinglePageFitWidth;

  static bool isRight2LeftDirection(ReadDirection d) =>
      d == ReadDirection.right2leftSinglePage ||
      d == ReadDirection.right2leftSinglePageFitWidth ||
      d == ReadDirection.right2leftDoubleColumn ||
      d == ReadDirection.right2leftList;

  bool get usesOrientationSpecificDirection => GetPlatform.isMobile && enableOrientationSpecificReadDirection.value;

  bool _anyDirection(bool Function(ReadDirection) matches) => usesOrientationSpecificDirection
      ? matches(portraitReadDirection.value) || matches(landscapeReadDirection.value)
      : matches(readDirection.value);

  bool get isInListReadDirection => _anyDirection(isListDirection);
  bool get isEveryInListReadDirection => usesOrientationSpecificDirection
      ? isListDirection(portraitReadDirection.value) && isListDirection(landscapeReadDirection.value)
      : isListDirection(readDirection.value);
  bool get isInSinglePageReadDirection => _anyDirection(isSinglePageDirection);
  bool get isInFitWidthReadDirection => _anyDirection(isFitWidthDirection);
  bool get isInDoubleColumnReadDirection => _anyDirection(isDoubleColumnDirection);
  bool get isInRight2LeftDirection => _anyDirection(isRight2LeftDirection);

  @override
  ConfigEnum get configEnum => ConfigEnum.readSetting;

  @override
  void applyBeanConfig(String configString) {
    final map = decodeSettings(configString);
    if (map == null) {
      return;
    }

    enableImmersiveMode.restore(map['enableImmersiveMode']);
    keepScreenAwakeWhenReading.restore(map['keepScreenAwakeWhenReading']);
    enableCustomReadBrightness.restore(map['enableCustomReadBrightness']);
    customBrightness.restore(boundedSetting(map['customBrightness'], 0, 100));
    readerBackground.value = ReaderBackground.values.asNameMap()[map['readerBackground']] ?? ReaderBackground.black;
    readerImageBrightness.value = boundedSetting(map['readerImageBrightness'], 0, 100) ?? 100;
    trimReaderMargins.value = map['trimReaderMargins'] == true;
    imageSpace.restore(map['imageSpace'], choices: imageSpaces);
    showThumbnails.restore(map['showThumbnails']);
    showScrollBar.restore(map['showScrollBar']);
    showStatusInfo.restore(map['showStatusInfo']);
    enablePageTurnByVolumeKeys.restore(map['enablePageTurnByVolumeKeys']);
    enablePageTurnAnime.restore(map['enablePageTurnAnime']);
    enableDoubleTapToScaleUp.restore(map['enableDoubleTapToScaleUp']);
    final factor = map['doubleTapZoomFactor'];
    doubleTapZoomFactor.value = factor is num && doubleTapZoomFactors.contains(factor) ? factor.toDouble() : defaultDoubleTapZoomFactor;
    wheelZoomModifier.value = ReaderWheelZoomModifier.values.asNameMap()[map['wheelZoomModifier']] ?? ReaderWheelZoomModifier.control;
    holdToZoom.value = map['holdToZoom'] == true;
    singlePageStartCorner.value = ReaderStartCorner.values.asNameMap()[map['singlePageStartCorner']] ?? ReaderStartCorner.automatic;
    enableTapDragToScaleUp.restore(map['enableTapDragToScaleUp']);
    enableBottomMenu.restore(map['enableBottomMenu']);
    enableAutoSwitchGallery.restore(map['enableAutoSwitchGallery']);
    final interval = map['autoModeInterval'];
    if (interval is num && interval.isFinite) {
      autoModeInterval.value = interval.clamp(0.5, 19.5).toDouble();
    }
    autoModeStyle.value = indexedSetting(AutoModeStyle.values, map['autoModeStyle']) ?? AutoModeStyle.scroll;
    deviceDirection.value = indexedSetting(DeviceDirection.values, map['deviceDirection']) ?? DeviceDirection.followSystem;
    notchOptimization.restore(map['notchOptimization']);
    final tapZone = map['tapZoneConfig'];
    tapZoneConfigJson.value = tapZone is String ? tapZone : TapZoneConfig.classic().toJsonString();
    _cachedTapZoneConfig = null;
    useThirdPartyViewer.restore(map['useThirdPartyViewer']);
    thirdPartyViewerPath.restore(map['thirdPartyViewerPath']);
    turnPageMode.restore(indexedSetting(TurnPageMode.values, map['turnPageMode']));
    preloadDistance.restore(map['preloadDistance'], choices: preloadChoices);
    preloadDistanceLocal.restore(map['preloadDistanceLocal'], choices: preloadChoices);
    preloadPageCount.restore(map['preloadPageCount'], choices: preloadChoices);
    preloadPageCountLocal.restore(map['preloadPageCountLocal'], choices: preloadChoices);
    enableMaxImageKilobyte.restore(map['enableMaxImageKilobyte']);
    maxImageKilobyte.restore(boundedSetting(map['maxImageKilobyte'], 1, maxImageKilobyteLimit));
    autoUpscaleReaderPages.value = map['autoUpscaleReaderPages'] == true;
    final widthLimit = map['readerUpscaleWidthLimit'];
    readerUpscaleWidthLimit.value = widthLimit is int && MacosReaderSuperResolution.widthLimits.contains(widthLimit)
        ? widthLimit
        : MacosReaderSuperResolution.defaultWidthLimit;
    enableOrientationSpecificReadDirection.restore(map['enableOrientationSpecificReadDirection']);
    autoDetectWebtoon.restore(map['autoDetectWebtoon']);

    // Legacy settings shared a single direction, width and cover-page mode.
    final direction = indexedSetting(ReadDirection.values, map['readDirection']);
    readDirection.restore(direction);
    portraitReadDirection.restore(indexedSetting(ReadDirection.values, map['portraitReadDirection']) ?? direction);
    landscapeReadDirection.restore(indexedSetting(ReadDirection.values, map['landscapeReadDirection']) ?? direction);
    final ratio = boundedSetting(map['imageRegionWidthRatio'], 1, 100);
    imageRegionWidthRatio.restore(ratio);
    portraitImageRegionWidthRatio.restore(boundedSetting(map['portraitImageRegionWidthRatio'], 1, 100) ?? ratio);
    landscapeImageRegionWidthRatio.restore(boundedSetting(map['landscapeImageRegionWidthRatio'], 1, 100) ?? ratio);
    final alone = map['displayFirstPageAlone'];
    displayFirstPageAlone.restore(alone);
    portraitDisplayFirstPageAlone.restore(map['portraitDisplayFirstPageAlone'] ?? alone);
    landscapeDisplayFirstPageAlone.restore(map['landscapeDisplayFirstPageAlone'] ?? alone);
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableImmersiveMode': enableImmersiveMode.value,
      'keepScreenAwakeWhenReading': keepScreenAwakeWhenReading.value,
      'enableCustomReadBrightness': enableCustomReadBrightness.value,
      'customBrightness': customBrightness.value,
      'readerBackground': readerBackground.value.name,
      'readerImageBrightness': readerImageBrightness.value,
      'trimReaderMargins': trimReaderMargins.value,
      'imageSpace': imageSpace.value,
      'showThumbnails': showThumbnails.value,
      'showScrollBar': showScrollBar.value,
      'showStatusInfo': showStatusInfo.value,
      'enablePageTurnByVolumeKeys': enablePageTurnByVolumeKeys.value,
      'enablePageTurnAnime': enablePageTurnAnime.value,
      'enableDoubleTapToScaleUp': enableDoubleTapToScaleUp.value,
      'doubleTapZoomFactor': doubleTapZoomFactor.value,
      'wheelZoomModifier': wheelZoomModifier.value.name,
      'holdToZoom': holdToZoom.value,
      'singlePageStartCorner': singlePageStartCorner.value.name,
      'enableTapDragToScaleUp': enableTapDragToScaleUp.value,
      'enableBottomMenu': enableBottomMenu.value,
      'enableAutoSwitchGallery': enableAutoSwitchGallery.value,
      'autoModeInterval': autoModeInterval.value,
      'autoModeStyle': autoModeStyle.value.index,
      'deviceDirection': deviceDirection.value.index,
      'readDirection': readDirection.value.index,
      'notchOptimization': notchOptimization.value,
      'imageRegionWidthRatio': imageRegionWidthRatio.value,
      'portraitImageRegionWidthRatio': portraitImageRegionWidthRatio.value,
      'landscapeImageRegionWidthRatio': landscapeImageRegionWidthRatio.value,
      'tapZoneConfig': tapZoneConfigJson.value,
      'useThirdPartyViewer': useThirdPartyViewer.value,
      'thirdPartyViewerPath': thirdPartyViewerPath.value,
      'turnPageMode': turnPageMode.value.index,
      'preloadDistance': preloadDistance.value,
      'preloadDistanceLocal': preloadDistanceLocal.value,
      'preloadPageCount': preloadPageCount.value,
      'preloadPageCountLocal': preloadPageCountLocal.value,
      'displayFirstPageAlone': displayFirstPageAlone.value,
      'portraitDisplayFirstPageAlone': portraitDisplayFirstPageAlone.value,
      'landscapeDisplayFirstPageAlone': landscapeDisplayFirstPageAlone.value,
      'enableMaxImageKilobyte': enableMaxImageKilobyte.value,
      'maxImageKilobyte': maxImageKilobyte.value,
      'autoUpscaleReaderPages': autoUpscaleReaderPages.value,
      'readerUpscaleWidthLimit': readerUpscaleWidthLimit.value,
      'enableOrientationSpecificReadDirection': enableOrientationSpecificReadDirection.value,
      'autoDetectWebtoon': autoDetectWebtoon.value,
      'portraitReadDirection': portraitReadDirection.value.index,
      'landscapeReadDirection': landscapeReadDirection.value.index,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveEnableImmersiveMode(bool value) => enableImmersiveMode.saveFor(this, value, message: 'saveEnableImmersiveMode:$value');

  Future<void> saveKeepScreenAwakeWhenReading(bool value) =>
      keepScreenAwakeWhenReading.saveFor(this, value, message: 'saveKeepScreenAwakeWhenReading:$value');

  Future<void> saveEnableCustomReadBrightness(bool value) =>
      enableCustomReadBrightness.saveFor(this, value, message: 'saveEnableCustomReadBrightness:$value');

  Future<void> saveCustomBrightness(int value) => customBrightness.saveFor(this, value.clamp(0, 100), message: 'saveCustomBrightness:$value');

  Future<void> saveReaderBackground(ReaderBackground value) => readerBackground.saveFor(this, value);

  Future<void> saveReaderImageBrightness(int value) => readerImageBrightness.saveFor(this, value.clamp(0, 100));

  Future<void> saveTrimReaderMargins(bool value) => trimReaderMargins.saveFor(this, value);

  Future<void> saveImageSpace(int value) => imageSpace.saveFor(this, value, choices: imageSpaces, message: 'saveImageSpace:$value');

  Future<void> saveShowThumbnails(bool value) => showThumbnails.saveFor(this, value, message: 'saveShowThumbnails:$value');

  Future<void> saveShowScrollBar(bool value) => showScrollBar.saveFor(this, value, message: 'saveShowScrollBar:$value');

  Future<void> saveShowStatusInfo(bool value) => showStatusInfo.saveFor(this, value, message: 'saveShowStatusInfo:$value');

  Future<void> saveAutoModeInterval(double value) async {
    if (value.isFinite) {
      await autoModeInterval.saveFor(this, value.clamp(0.5, 19.5).toDouble(), message: 'saveAutoModeInterval:$value');
    }
  }

  Future<void> saveAutoModeStyle(AutoModeStyle value) => autoModeStyle.saveFor(this, value, message: 'saveAutoModeStyle:${value.name}');

  Future<void> saveDeviceDirection(DeviceDirection value) => deviceDirection.saveFor(this, value, message: 'saveDeviceDirection:${value.name}');

  Future<void> saveReadDirection(ReadDirection value) => readDirection.saveFor(this, value, message: 'saveReadDirection:${value.name}');

  Future<void> saveNotchOptimization(bool value) => notchOptimization.saveFor(this, value, message: 'saveNotchOptimization:$value');

  Future<void> saveImageRegionWidthRatio(int value) =>
      imageRegionWidthRatio.saveFor(this, value.clamp(1, 100), message: 'saveImageRegionWidthRatio:$value');

  Future<void> savePortraitImageRegionWidthRatio(int value) =>
      portraitImageRegionWidthRatio.saveFor(this, value.clamp(1, 100), message: 'savePortraitImageRegionWidthRatio:$value');

  Future<void> saveLandscapeImageRegionWidthRatio(int value) =>
      landscapeImageRegionWidthRatio.saveFor(this, value.clamp(1, 100), message: 'saveLandscapeImageRegionWidthRatio:$value');

  TapZoneConfig? _cachedTapZoneConfig;

  TapZoneConfig get tapZoneConfig {
    if (_cachedTapZoneConfig != null) {
      return _cachedTapZoneConfig!;
    }
    String? json = tapZoneConfigJson.value;
    if (json == null) {
      return _cachedTapZoneConfig = TapZoneConfig.classic();
    }
    try {
      return _cachedTapZoneConfig = TapZoneConfig.fromJsonString(json);
    } catch (e) {
      log.error('Failed to parse tapZoneConfig, fallback to classic', e);
      return _cachedTapZoneConfig = TapZoneConfig.classic();
    }
  }

  Future<void> saveTapZoneConfig(TapZoneConfig value) {
    _cachedTapZoneConfig = value;
    final json = value.toJsonString();
    return tapZoneConfigJson.saveFor(this, json, message: 'saveTapZoneConfig:$json');
  }

  Future<void> saveUseThirdPartyViewer(bool value) => useThirdPartyViewer.saveFor(this, value, message: 'saveUseThirdPartyViewer:$value');

  Future<void> saveThirdPartyViewerPath(String? value) => thirdPartyViewerPath.saveFor(this, value, message: 'saveThirdPartyViewerPath:$value');

  Future<void> saveEnablePageTurnByVolumeKeys(bool value) =>
      enablePageTurnByVolumeKeys.saveFor(this, value, message: 'saveEnablePageTurnByVolumeKeys:$value');

  Future<void> saveEnablePageTurnAnime(bool value) => enablePageTurnAnime.saveFor(this, value, message: 'saveEnablePageTurnAnime:$value');

  Future<void> saveEnableDoubleTapToScaleUp(bool value) =>
      enableDoubleTapToScaleUp.saveFor(this, value, message: 'saveEnableDoubleTapToScaleUp:$value');

  Future<void> saveDoubleTapZoomFactor(double value) => doubleTapZoomFactor.saveFor(this, value, choices: doubleTapZoomFactors);

  Future<void> saveWheelZoomModifier(ReaderWheelZoomModifier value) => wheelZoomModifier.saveFor(this, value);

  Future<void> saveHoldToZoom(bool value) => holdToZoom.saveFor(this, value);

  Future<void> saveSinglePageStartCorner(ReaderStartCorner value) => singlePageStartCorner.saveFor(this, value);

  Future<void> saveEnableTapDragToScaleUp(bool value) =>
      enableTapDragToScaleUp.saveFor(this, value, message: 'saveEnableTapDragToScaleUp:$value');

  Future<void> saveEnableBottomMenu(bool value) => enableBottomMenu.saveFor(this, value, message: 'saveEnableBottomMenu:$value');

  Future<void> saveEnableAutoSwitchGallery(bool value) =>
      enableAutoSwitchGallery.saveFor(this, value, message: 'saveEnableAutoSwitchGallery:$value');

  Future<void> saveTurnPageMode(TurnPageMode value) => turnPageMode.saveFor(this, value, message: 'saveTurnPageMode:${value.name}');

  Future<void> savePreloadDistance(int value) =>
      preloadDistance.saveFor(this, value, choices: preloadChoices, message: 'savePreloadDistance:$value');

  Future<void> savePreloadDistanceLocal(int value) =>
      preloadDistanceLocal.saveFor(this, value, choices: preloadChoices, message: 'savePreloadDistanceLocal:$value');

  Future<void> savePreloadPageCount(int value) =>
      preloadPageCount.saveFor(this, value, choices: preloadChoices, message: 'savePreloadPageCount:$value');

  Future<void> savePreloadPageCountLocal(int value) =>
      preloadPageCountLocal.saveFor(this, value, choices: preloadChoices, message: 'savePreloadPageCountLocal:$value');

  Future<void> saveDisplayFirstPageAlone(bool value) => displayFirstPageAlone.saveFor(this, value, message: 'saveDisplayFirstPageAlone:$value');

  Future<void> savePortraitDisplayFirstPageAlone(bool value) =>
      portraitDisplayFirstPageAlone.saveFor(this, value, message: 'savePortraitDisplayFirstPageAlone:$value');

  Future<void> saveLandscapeDisplayFirstPageAlone(bool value) =>
      landscapeDisplayFirstPageAlone.saveFor(this, value, message: 'saveLandscapeDisplayFirstPageAlone:$value');

  Future<void> saveEnableMaxImageKilobyte(bool value) =>
      enableMaxImageKilobyte.saveFor(this, value, message: 'saveEnableMaxImageKilobyte:$value');

  Future<void> saveMaxImageKilobyte(int value) =>
      maxImageKilobyte.saveFor(this, value.clamp(1, maxImageKilobyteLimit), message: 'saveMaxImageKilobyte:$value');

  Future<void> saveAutoUpscaleReaderPages(bool value) => autoUpscaleReaderPages.saveFor(this, value);

  Future<void> saveReaderUpscaleWidthLimit(int value) =>
      readerUpscaleWidthLimit.saveFor(this, value, choices: MacosReaderSuperResolution.widthLimits);

  Future<void> saveEnableOrientationSpecificReadDirection(bool value) =>
      enableOrientationSpecificReadDirection.saveFor(this, value, message: 'saveEnableOrientationSpecificReadDirection:$value');

  Future<void> saveAutoDetectWebtoon(bool value) => autoDetectWebtoon.saveFor(this, value, message: 'saveAutoDetectWebtoon:$value');

  Future<void> savePortraitReadDirection(ReadDirection value) =>
      portraitReadDirection.saveFor(this, value, message: 'savePortraitReadDirection:${value.name}');

  Future<void> saveLandscapeReadDirection(ReadDirection value) =>
      landscapeReadDirection.saveFor(this, value, message: 'saveLandscapeReadDirection:${value.name}');
}

enum DeviceDirection { followSystem, landscape, portrait }

enum ReaderWheelZoomModifier { control, alt, shift, meta, disabled }

enum ReaderStartCorner {
  automatic('default', null),
  topLeft('readerTopLeft', Alignment.topLeft),
  topRight('readerTopRight', Alignment.topRight),
  bottomLeft('readerBottomLeft', Alignment.bottomLeft),
  bottomRight('readerBottomRight', Alignment.bottomRight);

  const ReaderStartCorner(this.label, this.alignment);
  final String label;
  final Alignment? alignment;
}

enum ReaderBackground {
  black(Color(0xFF000000), 'readerBackgroundBlack'),
  white(Color(0xFFFFFFFF), 'readerBackgroundWhite'),
  darkGray(Color(0xFF303030), 'readerBackgroundDarkGray');

  const ReaderBackground(this.color, this.labelKey);

  final Color color;
  final String labelKey;
}

enum ReadDirection {
  top2bottomList,
  left2rightSinglePage,
  left2rightSinglePageFitWidth,
  left2rightDoubleColumn,
  left2rightList,
  right2leftSinglePage,
  right2leftSinglePageFitWidth,
  right2leftDoubleColumn,
  right2leftList,
}

enum TurnPageMode {
  image,
  screen,

  /// if one image covers the whole screen => screen
  /// else => image
  adaptive,
}

enum AutoModeStyle {
  scroll,
  turnPage,
}
