import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:executor/executor.dart';
import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/cancel_exception.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/base/base_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_original_pages.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_page_margins.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_upscale_image.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/reader_single_page.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/volume_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:retry/retry.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../config/ui_config.dart';
import '../../database/dao/dio_cache_dao.dart';
import '../../model/detail_page_info.dart';
import '../../model/gallery_image.dart';
import '../../model/read_page_info.dart';
import '../../model/thumbnail_group.dart';
import '../../network/eh_cache_manager.dart';
import '../../network/eh_request.dart';
import '../../network/online_reader_image.dart';
import '../../network/online_reader_limits.dart';
import '../../routes/routes.dart';
import '../../service/local_config_service.dart';
import '../../service/macos_reader_language.dart';
import '../../service/log.dart';
import '../../service/read_progress_service.dart';
import '../../setting/preference_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/route_util.dart';
import '../../utils/toast_util.dart';
import '../../widget/auto_mode_interval_dialog.dart';
import '../../widget/eh_image.dart';
import '../../widget/loading_state_indicator.dart';
import '../home_page.dart';
import 'reader_text_session.dart';
import '../setting/read/setting_read_page.dart';
import '../setting/read/tap_zone/setting_tap_zone_page.dart';
import '../setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';

enum _GroupLookup { normal, cachedOnly, refresh }

typedef _GroupKey = (Object, int, int, _GroupLookup);

class _PreviewFailure implements Exception {
  const _PreviewFailure(this.message);

  final String message;
}

class _ThumbnailRequest {
  final owners = <OnlineReaderToken>{};
  ThumbnailGroup? cachedGroup;
  late final OnlineReaderToken token;
  late final Future<DetailPageInfo?> result;
}

class _SliderJump {
  _SliderJump(this.destination);

  int destination;
  int? paintedReadIndex;
}

class ReadPageLogic extends GetxController with WidgetsBindingObserver {
  final String pageId = 'pageId';
  final String layoutId = 'layoutId';
  final String onlineImageId = 'onlineImageId';
  static const _previewStateId = 'previewState';
  String previewStateId(int index) => '$_previewStateId::$index';
  final String parseImageHrefsStateId = 'parseImageHrefsStateId';
  final String parseImageUrlStateId = 'parseImageUrlStateId';
  final String autoModeId = 'autoModeId';
  final String batteryId = 'batteryId';
  final String currentTimeId = 'currentTimeId';
  final String topMenuId = 'topMenuId';
  final String bottomMenuId = 'bottomMenuId';
  final String rightBottomInfoId = 'rightBottomInfoId';
  final String pageNoId = 'pageNoId';
  final String thumbnailNoId = 'thumbnailsId';
  final String sliderId = 'sliderId';
  final String tapZoneId = 'tapZoneId';
  final String guideOverlayId = 'guideOverlayId';
  final String pageTextId = 'pageTextId';
  final String switchGalleryHintId = 'switchGalleryHintId';

  ReadPageState state;

  /// [readPageInfo] is null if read page is opened by route, see [ReadPage]
  ReadPageLogic({ReadPageInfo? readPageInfo}) : state = ReadPageState(readPageInfo ?? Get.arguments);

  /// Replace the gallery in read page, set by [ReadPage]
  void Function(ReadPageInfo readPageInfo)? switchGalleryHandler;

  /// This read page is being replaced by the one of another gallery, see [switchGalleryHandler]
  bool isSwitchingGallery = false;

  bool _isLoadingAdjacentGallery = false;

  Timer? _switchGalleryHintTimer;
  DateTime? _lastTurnPageBeyondBoundaryTime;

  /// Drag distance beyond the first or last page in the gesture going on
  double _dragOverscroll = 0;

  BaseLayoutLogic get layoutLogic => effectiveReadDirection == ReadDirection.top2bottomList
      ? Get.find<VerticalListLayoutLogic>()
      : isInListReadDirection
          ? Get.find<HorizontalListLayoutLogic>()
          : isInDoubleColumnReadDirection
              ? Get.find<HorizontalDoubleColumnLayoutLogic>()
              : Get.find<HorizontalPageLayoutLogic>();

  late Timer refreshCurrentTimeAndBatteryLevelTimer;
  late Timer flushReadProgressTimer;

  late Worker toggleTurnPageByVolumeKeyLister;
  late Worker toggleCurrentImmersiveModeLister;
  late Worker toggleDeviceOrientationLister;
  late Worker readDirectionLister;
  late Worker imageSpaceLister;
  late Worker displayFirstPageAloneListener;
  late Worker enableCustomBrightnessListener;
  late Worker customBrightnessListener;
  late Worker preloadListener;
  late Worker enableBottomMenuListener;
  late Worker orientationSpecificReadDirectionLister;
  late Worker portraitReadDirectionLister;
  late Worker landscapeReadDirectionLister;
  late Worker portraitImageRegionWidthRatioLister;
  late Worker landscapeImageRegionWidthRatioLister;
  late Worker portraitDisplayFirstPageAloneListener;
  late Worker landscapeDisplayFirstPageAloneListener;
  late Worker autoDetectWebtoonListener;
  late Worker tapZoneConfigListener;

  /// Tracks the last known portrait state for orientation-specific read direction
  bool? _lastIsPortrait;

  /// limit the rate of parsing to decrease the lagging of build
  final EHExecutor executor = EHExecutor(
    concurrency: 100,
    rate: const Rate(10, Duration(milliseconds: 1000)),
  );
  static const thumbnailGap = 6.0;
  static const thumbnailStride = UIConfig.readPageThumbnailWidth + thumbnailGap;

  Future<void>? _thumbnailScroll;
  int? _nextThumbnail;
  double? _thumbnailLayoutPixels;
  // A Scrollable keeps its context when inherited settings replace the
  // position. The list controller can later attach to a different Scrollable.
  final _thumbnailCenters = Expando<(int index, double alignment)>();
  int? _thumbnailDestination;
  int? _thumbnailAnchor;
  bool _browsingThumbnails = false;
  final _thumbnailPointers = <int>{};

  final _parseListeners = <String, int>{};
  final _waitingParses = <CancelToken, ({int index, Future<void> Function() run})>{};
  final _parseSlots = <Future<void> Function()>[];
  int _nextParseSlot = 0;
  final _hrefParses = <int, OnlineReaderToken>{};
  final _thumbnailResponses = <_GroupKey, _ThumbnailRequest>{};
  final _previewErrors = <String, String>{};
  final _previewParses = <OnlineReaderToken>{};
  Object? _previewRecovery;
  final _previewGroups = <_GroupKey, ({ImagePageRead read, String? reason})>{};
  final _urlParses = <int, OnlineReaderToken>{};
  final _urlSessions = <int, Object>{};
  // Keep the supplying site only on objects from a cross-site redirect.
  // Replacing an image or a preview also retires its association.
  final _redirectedSites = Expando<OnlineReaderLimits>();
  final _freshUrls = <int>{};
  final _refreshMissingHrefs = <int>{};
  // A parse may resume after leaving the viewport. The body refresh survives
  // successful parsing and remounts of the same original page.
  final _reloadKeys = <int, String?>{};
  final _bodyRefreshes = <int, OnlineReaderImageRefresh>{};
  final _onlineBodies = <int, Set<OnlineReaderImageLoad>>{};
  final _onlinePreviews = <OnlineReaderImageLoad, int>{};
  final _suspendedPages = <int>{};
  final _recoveringPages = <int>{};
  final _waitingForPreload = <int>{};
  Set<int> _listPreload = const {};
  Set<int> _visibleOnlinePages = const {};
  bool _onlineRouteCurrent = true;
  bool _appShowsReader = true;
  bool _onlineReaderClosed = false;
  ReaderUpscaleSession? _readerUpscale;
  final keepPageMargins = <int>{}.obs;
  late final marginQueue = ReaderMarginQueue();
  ReaderOriginalPages? _originalPages;
  ReaderTextSession? pageText;
  bool _waitingForTextImage = false;

  void openPageText(int index) {
    if (!MacosReaderLanguage.isSupported || _onlineReaderClosed || !_appShowsReader || index < 0 || index >= state.readPageInfo.pageCount) {
      return;
    }
    final visible = state.visibleImageIndices.value;
    if (visible.isNotEmpty && !visible.contains(index)) {
      return;
    }
    if (state.isMenuOpen) {
      toggleMenu();
    }
    pageText?.dispose();
    pageText = ReaderTextSession(originalPages, index);
    _waitingForTextImage = state.readPageInfo.mode == ReadMode.online && isInSinglePageReadDirection && state.imageContainerSizes[index] == null;
    updateSafely([pageTextId]);
  }

  void closePageText() {
    final session = pageText;
    if (session == null) {
      return;
    }
    pageText = null;
    _waitingForTextImage = false;
    session.dispose();
    if (_onlineReaderClosed) {
      return;
    }
    // An online body may invalidate this session while building a sibling
    // of the text panel. Only the panel notification can wait.
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _updateReaderAfterFrame(pageTextId);
    } else {
      updateSafely([pageTextId]);
    }
  }

  void _updateReaderAfterFrame(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_onlineReaderClosed || (id == pageTextId && pageText != null)) {
        return;
      }
      updateSafely([id]);
    });
  }

  ReaderOriginalPages get originalPages {
    final reader = state;
    return _originalPages ??= ReaderOriginalPages(reader, isOpen: () => !_onlineReaderClosed && identical(reader, state));
  }

  ReaderUpscaleSession? configureReaderUpscale(int? widthLimit) {
    if (_onlineReaderClosed) {
      return null;
    }
    if (_readerUpscale?.widthLimit != widthLimit) {
      _readerUpscale?.dispose();
      _readerUpscale = widthLimit == null
          ? null
          : ReaderUpscaleSession(widthLimit, state.visibleImageIndices, originalPages, showing: _appShowsReader && _onlineRouteCurrent);
    }
    return _readerUpscale;
  }

  @override
  void onInit() {
    super.onInit();
    final download = _retainedDownload;
    if (download != null) {
      unawaited(download.retainImages(owner: runtimeType.toString()).catchError((Object error, StackTrace stack) {
        log.error('Load reader images failed', error, stack);
      }));
    }
    _appShowsReader = _showsReader(WidgetsBinding.instance.lifecycleState);
    if (state.readPageInfo.mode == ReadMode.online) {
      state.visibleImageIndices.addListener(_syncOnlineViewport);
      _syncOnlineViewport();
    }
  }

  bool inited = false;
  Completer<void> delayInitCompleter = Completer<void>();
  late final _retainedDownload = state.currentDownload;

  @override
  void onReady() {
    super.onReady();

    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null) {
      didChangeAppLifecycleState(lifecycle);
    }

    /// Turn page by volume keys. The reason for not use [KeyboardListener]: https://github.com/flutter/flutter/issues/71144
    listen2VolumeKeys();

    applyCurrentImmersiveMode();

    updateDeviceOrientation();

    /// Listen to turn page by volume key change
    toggleTurnPageByVolumeKeyLister = ever(readSetting.enablePageTurnByVolumeKeys, (_) => listen2VolumeKeys());

    /// Listen to immersive mode change
    toggleCurrentImmersiveModeLister = ever(readSetting.enableImmersiveMode, (_) => applyCurrentImmersiveMode());

    /// Listen to device orientation change
    toggleDeviceOrientationLister = ever(readSetting.deviceDirection, (_) => updateDeviceOrientation());

    /// Listen to read direction change
    readDirectionLister = ever(readSetting.readDirection, (_) => onEffectiveSettingChanged());

    imageSpaceLister = ever(readSetting.imageSpace, (_) {
      if (isInDoubleColumnReadDirection) {
        clearImageContainerSized();
      }
      updateSafely([layoutId]);
    });

    displayFirstPageAloneListener = ever(readSetting.displayFirstPageAlone, (_) => _syncDisplayFirstPageAloneToState());
    portraitDisplayFirstPageAloneListener = ever(readSetting.portraitDisplayFirstPageAlone, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        _syncDisplayFirstPageAloneToState();
      }
    });
    landscapeDisplayFirstPageAloneListener = ever(readSetting.landscapeDisplayFirstPageAlone, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        _syncDisplayFirstPageAloneToState();
      }
    });

    /// Listen to orientation-specific settings changes for rebuild
    orientationSpecificReadDirectionLister = ever(readSetting.enableOrientationSpecificReadDirection, (_) => onEffectiveSettingChanged());
    portraitReadDirectionLister = ever(readSetting.portraitReadDirection, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    landscapeReadDirectionLister = ever(readSetting.landscapeReadDirection, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    autoDetectWebtoonListener = ever(readSetting.autoDetectWebtoon, (_) => onEffectiveSettingChanged());
    portraitImageRegionWidthRatioLister = ever(readSetting.portraitImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        updateSafely([layoutId]);
      }
    });
    landscapeImageRegionWidthRatioLister = ever(readSetting.landscapeImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        updateSafely([layoutId]);
      }
    });

    if (!GetPlatform.isDesktop) {
      state.battery.batteryLevel.then((value) => state.batteryLevel = value);
    }

    /// refresh current time and battery level info
    refreshCurrentTimeAndBatteryLevelTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) {
        if (!GetPlatform.isDesktop) {
          state.battery.batteryLevel.then((value) {
            state.batteryLevel = value;
            update([batteryId]);
          });
        }
        update([currentTimeId]);
      },
    );

    flushReadProgressTimer = Timer.periodic(const Duration(seconds: 5), (_) => _flushReadProgress());

    if (readSetting.keepScreenAwakeWhenReading.isTrue) {
      WakelockPlus.enable();
    }

    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      applyCurrentBrightness();
    }
    enableCustomBrightnessListener = ever(readSetting.enableCustomReadBrightness, (_) {
      if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
        applyCurrentBrightness();
      } else {
        resetBrightness();
      }
    });
    customBrightnessListener = ever(readSetting.customBrightness, (_) {
      applyCurrentBrightness();
    });

    enableBottomMenuListener = ever(readSetting.enableBottomMenu, (_) {
      updateSafely([topMenuId]);
    });

    preloadListener = everAll(
      [readSetting.preloadPageCountLocal, readSetting.preloadPageCount, readSetting.preloadDistanceLocal, readSetting.preloadDistance],
      (_) {
        updateSafely([layoutId]);
        if (state.readPageInfo.mode == ReadMode.online) {
          syncOnlinePreload();
        }
      },
    );

    _syncDisplayFirstPageAloneToState();

    tapZoneConfigListener = ever(readSetting.tapZoneConfigJson, (_) => updateSafely([tapZoneId]));

    _maybeShowTapZoneGuide();

    inited = true;
    if (!delayInitCompleter.isCompleted) {
      delayInitCompleter.complete();
    }
  }

  Future<void> _maybeShowTapZoneGuide() async {
    String? shown = await localConfigService.read(configKey: ConfigEnum.tapZoneGuideShown);
    if (shown != null) {
      return;
    }
    state.showTapZoneGuide = true;
    updateSafely([guideOverlayId]);
  }

  void dismissTapZoneGuide() {
    state.showTapZoneGuide = false;
    update([guideOverlayId]);
    localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
  }

  @override
  void onClose() {
    _retainedDownload?.releaseImages(owner: runtimeType.toString());
    closeOnlineReader();
    super.onClose();

    WidgetsBinding.instance.removeObserver(this);

    readerViewport.dispose();
    state.dispose();
    refreshCurrentTimeAndBatteryLevelTimer.cancel();
    toggleTurnPageByVolumeKeyLister.dispose();
    toggleCurrentImmersiveModeLister.dispose();
    toggleDeviceOrientationLister.dispose();
    readDirectionLister.dispose();
    imageSpaceLister.dispose();
    flushReadProgressTimer.cancel();
    displayFirstPageAloneListener.dispose();
    enableCustomBrightnessListener.dispose();
    customBrightnessListener.dispose();
    preloadListener.dispose();
    enableBottomMenuListener.dispose();
    orientationSpecificReadDirectionLister.dispose();
    portraitReadDirectionLister.dispose();
    landscapeReadDirectionLister.dispose();
    portraitImageRegionWidthRatioLister.dispose();
    landscapeImageRegionWidthRatioLister.dispose();
    portraitDisplayFirstPageAloneListener.dispose();
    landscapeDisplayFirstPageAloneListener.dispose();
    autoDetectWebtoonListener.dispose();
    tapZoneConfigListener.dispose();
    _switchGalleryHintTimer?.cancel();

    restoreVolumeListener();

    _flushReadProgress();

    /// keep them when switching to another gallery, otherwise system bars, screen orientation and brightness would flicker
    if (!isSwitchingGallery) {
      restoreImmersiveMode();

      restoreDeviceOrientation();

      if (readSetting.enableCustomReadBrightness.isTrue) {
        resetBrightness();
      }

      WakelockPlus.disable();
    }

    Get.delete<VerticalListLayoutLogic>(force: true);
    Get.delete<HorizontalListLayoutLogic>(force: true);
    Get.delete<HorizontalPageLayoutLogic>(force: true);
    Get.delete<HorizontalDoubleColumnLayoutLogic>(force: true);

    executor.close();

    /// Unpause + forget every animation gate this page created so a codec
    /// parked on a gate is not frozen forever after the page is torn down.
    EHImageAnimationGateRegistry.clear();
  }

  bool _showsReader(AppLifecycleState? lifecycle) => lifecycle == null || lifecycle == AppLifecycleState.resumed || lifecycle == AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _showsReader(state);
    if (_onlineReaderClosed || _appShowsReader == visible) {
      return;
    }
    _appShowsReader = visible;
    if (!visible) {
      cancelSlide();
      closePageText();
    }
    _readerUpscale?.showing = _appShowsReader && _onlineRouteCurrent;
    if (this.state.readPageInfo.mode == ReadMode.online) {
      _syncOnlineViewport(resuming: visible);
    }
  }

  void setOnlineRouteCurrent(bool current) {
    if (_onlineRouteCurrent == current || _onlineReaderClosed) {
      return;
    }
    _onlineRouteCurrent = current;
    if (!current) {
      cancelSlide();
      closePageText();
    }
    _readerUpscale?.showing = _appShowsReader && _onlineRouteCurrent;
    if (state.readPageInfo.mode == ReadMode.online) {
      _syncOnlineViewport(resuming: current);
    }
  }

  bool isOnlinePageVisible(int index) => !_onlineReaderClosed && _visibleOnlinePages.contains(index);

  OnlineReaderImageLoad attachOnlinePreview(int index) {
    final source = ehRequest.imagePageSession;
    final load = OnlineReaderImageLoad(
      visible: true,
      limits: readerLimits,
      redirectedSite: _redirectedSite(state.thumbnails[index]),
      isCurrent: () => source == ehRequest.imagePageSession,
    );
    if (_onlineReaderClosed || !_appShowsReader || !_onlineRouteCurrent) {
      load.cancel();
    }
    if (!_onlineReaderClosed) {
      _onlinePreviews[load] = index;
    }
    return load;
  }

  void detachOnlinePreview(OnlineReaderImageLoad load) {
    _onlinePreviews.remove(load);
    load.cancel();
  }

  OnlineReaderImageLoad attachOnlineBody(int index, GalleryImage image) {
    final refresh = _bodyRefreshes[index];
    final source = _urlSession(index);
    final load = OnlineReaderImageLoad(
      limits: readerLimits.forAddress(_pageAddress(index)),
      redirectedSite: _redirectedSite(image),
      isCurrent: () => !_onlineReaderClosed && identical(state.images[index], image) && source == _urlSession(index),
      onInvalidated: () {
        if (!isOnlinePageVisible(index) || !identical(state.images[index], image) || source == _urlSession(index)) {
          return;
        }
        // The visible set can stay unchanged while a body is in flight.
        // Invalidate the old URL before its replacement widget is built.
        if (!_discardStaleUrl(index)) {
          return;
        }
        updateSafely(['$onlineImageId::$index']);
      },
      allowNetwork: () => allowOnlinePreload(index),
      visible: isOnlinePageVisible(index),
      refresh: refresh,
      onCacheReady: ReaderOriginalPages.isSupported
          ? (url, file, stamp) {
              if (!_onlineReaderClosed && identical(_bodyRefreshes[index], refresh)) {
                _recoveringPages.remove(index);
                originalPages.rememberOnline(index, image, url, file, stamp);
              }
            }
          : null,
    );
    if (_onlineReaderClosed) {
      return load..cancel();
    }
    // The session can also change between viewport entry and widget build.
    final ownsImage = identical(state.images.elementAtOrNull(index), image);
    if (ownsImage) {
      _urlSessions[index] ??= source;
    }
    if (ownsImage && _discardStaleUrl(index)) {
      if (isOnlinePageVisible(index)) {
        _updateReaderAfterFrame('$onlineImageId::$index');
      }
      return load..cancel();
    }
    if (!ownsImage || !_canLoadOnlinePage(index)) {
      load.cancel();
    }
    (_onlineBodies[index] ??= {}).add(load);
    return load;
  }

  void detachOnlineBody(int index, OnlineReaderImageLoad load) {
    load.cancel(evictCompleted: true);
    final owners = _onlineBodies[index];
    owners?.remove(load);
    if (owners?.isEmpty == true) {
      _onlineBodies.remove(index);
    }
  }

  // Follow the public subscriptions for the online item and its
  // placeholders. During a list jump two copies can subscribe to the same id.
  @override
  VoidCallback addListenerId(Object? key, VoidCallback listener) {
    final remove = super.addListenerId(key, listener);
    if (_onlineReaderClosed || state.readPageInfo.mode != ReadMode.online || key is! String) {
      return remove;
    }
    final shared = key.startsWith('$onlineImageId::');
    final url = key.startsWith('$parseImageUrlStateId::');
    final preview = key.startsWith('$_previewStateId::');
    if (!shared && !url && !preview && !key.startsWith('$parseImageHrefsStateId::')) {
      return remove;
    }
    _parseListeners[key] = (_parseListeners[key] ?? 0) + 1;
    bool released = false;
    return () {
      if (released) {
        return;
      }
      released = true;
      remove();
      final count = _parseListeners[key] ?? 0;
      if (count > 1) {
        _parseListeners[key] = count - 1;
        return;
      }
      _parseListeners.remove(key);
      if (preview) {
        _previewErrors.remove(key);
        return;
      }
      if ((!shared && !url) || (_waitingParses.isEmpty && _urlParses.isEmpty && _waitingForPreload.isEmpty)) {
        return;
      }
      final index = int.tryParse(key.substring(key.lastIndexOf('::') + 2));
      if (index == null) {
        return;
      }
      if (shared) {
        _waitingForPreload.remove(index);
      }
      if (shared && _waitingParses.containsKey(_hrefParses[index])) {
        _cancelParse(index, href: true);
      }
      if (_urlParses.containsKey(index) && !_hasUrlOwner(index)) {
        _releaseUrl(index);
      }
    };
  }

  // Only originals display an href indicator. Extra subscribers are previews.
  bool _hasPreview(int index) =>
      (_parseListeners['$onlineImageId::$index'] ?? 0) > (_parseListeners['$parseImageHrefsStateId::$index'] ?? 0);

  bool _hasUrlOwner(int index) => _parseListeners.containsKey('$parseImageUrlStateId::$index');

  int _parsePriority(int index) {
    if (_visibleOnlinePages.isEmpty) {
      return (state.readPageInfo.currentImageIndex - index).abs();
    }
    if (_visibleOnlinePages.contains(index)) {
      return _reloadKeys.containsKey(index) ? -1 : 0;
    }
    var distance = state.readPageInfo.pageCount;
    for (final page in _visibleOnlinePages) {
      distance = min(distance, (index - page).abs());
    }
    return distance;
  }

  // Each pending parse reserves one start on this reader's rate limiter.
  // Select the page only when admitted, using the latest painted viewport.
  // This also lets an already queued neighbor become the first visible request.
  void _scheduleParse(int index, CancelToken token, Future<void> Function() run) {
    _waitingParses[token] = (index: index, run: run);
    // A previous owner can leave after admission but before the callback
    // runs. Use that admission for its replacement in the same frame.
    if (_parseSlots.length >= _waitingParses.length) {
      return;
    }
    Future<void> start() async {
      _parseSlots.remove(start);
      final next = minBy(_waitingParses.entries, (entry) => _parsePriority(entry.value.index));
      if (next == null) {
        return;
      }
      _waitingParses.remove(next.key);
      await next.value.run();
    }

    _parseSlots.add(start);
    final scheduled = executor.scheduleTask<void>(_nextParseSlot++, start);
    unawaited(scheduled.catchError((Object error, StackTrace stack) {
      // close() can run between a slot being signalled and its callback.
      if (error is CancelException || (_onlineReaderClosed && error is TimeoutException)) {
        return;
      }
      log.error('Online reader executor failed', error, stack);
    }));
  }

  void _cancelParse(int index, {required bool href}) {
    final token = (href ? _hrefParses : _urlParses).remove(index);
    if (token == null) {
      return;
    }
    token.cancel();
    token.finishRead();
    if (href) {
      _releasePreview(token);
    }
    if (_waitingParses.remove(token) != null && executor.waitingCount > 0) {
      // Slots are admitted in order. Remove the newest one, leaving any
      // already signalled slot available for the remaining pages.
      executor.cancelTask(_parseSlots.removeLast());
    }
    (href ? state.parseImageHrefsStates : state.parseImageUrlStates)[index] = LoadingState.idle;
    if (href && !_onlineReaderClosed && state.isMenuOpen) {
      _notifyIndicator(previewStateId(index));
    }
  }

  void _syncOnlineViewport({bool resuming = false}) {
    if (_onlineReaderClosed) {
      return;
    }
    final previous = _visibleOnlinePages;
    final showing = _onlineRouteCurrent && _appShowsReader;
    final visible = _visibleOnlinePages = showing ? state.visibleImageIndices.value.toSet() : const {};
    final refresh = <String>[];
    // Only a painted turn ends an attempt. A transient empty layout,
    // route cover or replacement widget for the same page does not.
    if (visible.isNotEmpty && _recoveringPages.isNotEmpty) {
      _recoveringPages.removeWhere((index) {
        if (visible.contains(index) || _parseListeners.containsKey(previewStateId(index))) {
          return false;
        }
        for (final states in [state.parseImageHrefsStates, state.parseImageUrlStates]) {
          if (states[index] == LoadingState.error) {
            states[index] = LoadingState.idle;
            _suspendedPages.add(index);
          }
        }
        return true;
      });
    }
    for (final entry in _hrefParses.entries.toList()) {
      if (!entry.value.current()) {
        _restartDiscovery(entry.key, entry.value, resume: true);
      }
    }

    // An admitted lookup can stay mounted across a turn. Redraw only
    // its indicator, without rebuilding the owner or restarting discovery.
    void refreshIndicator(int index) {
      if (!UIConfig.isMacOS || (state.thumbnails[index] != null && state.images[index] != null)) {
        return;
      }
      final kind = state.thumbnails[index] == null ? parseImageHrefsStateId : parseImageUrlStateId;
      final id = '$kind::$index';
      if (_parseListeners.containsKey(id)) {
        refresh.add(id);
      }
    }

    // Mark entering owners first. Two visible originals can share an in-flight URL.
    for (final index in visible) {
      final expired = _discardStaleUrl(index);
      if (!expired && previous.contains(index)) {
        continue;
      }
      final owners = _onlineBodies[index];
      owners?.forEach((load) => load.setVisible(true));
      final returning = _suspendedPages.remove(index);
      if (returning && state.parseImageHrefsStates[index] == LoadingState.error) {
        state.parseImageHrefsStates[index] = LoadingState.idle;
      }
      if (returning || expired || (owners?.any((load) => load.isCancelled) ?? false)) {
        refresh.add('$onlineImageId::$index');
      } else {
        refreshIndicator(index);
      }
    }
    // A hidden reader can still have mounted offscreen pages and queued parses.
    final leaving = showing ? previous : {..._onlineBodies.keys, ..._hrefParses.keys, ..._urlParses.keys};
    for (final index in leaving) {
      if (!visible.contains(index)) {
        if (previous.contains(index)) {
          refreshIndicator(index);
        }
        _suspendOnlinePage(index);
      }
    }
    for (final request in _thumbnailResponses.values) {
      if (!showing || !request.token.current()) {
        request.token.cancel();
      }
    }
    if (!showing) {
      for (final preview in _onlinePreviews.keys) {
        preview.cancelUnfinished();
      }
    }
    if (resuming && showing && state.isMenuOpen) {
      for (final preview in _onlinePreviews.entries) {
        if (preview.key.isCancelled) {
          refresh.add('$onlineImageId::${preview.value}');
        }
      }
      for (final index in _suspendedPages) {
        if (state.thumbnails[index] == null && _hasPreview(index)) {
          if (_parseListeners.containsKey(previewStateId(index))) {
            if (previewError(index) == null) {
              beginPreview(index);
            }
          } else {
            refresh.add('$onlineImageId::$index');
          }
        }
      }
    }
    if (showing) {
      syncOnlinePreload();
    }
    if (refresh.isNotEmpty) {
      updateSafely(refresh);
    }
  }

  // Layout caches serve scrolling, zoom and positioning. Only a painted
  // original and its configured neighbors may initiate a cold request.
  bool _inOnlineWindow(int index) {
    if (isOnlinePageVisible(index)) {
      return true;
    }
    if (_visibleOnlinePages.isEmpty || _suspendedPages.contains(index)) {
      return false;
    }
    if (isInListReadDirection) {
      final screens = readSetting.preloadDistance.value;
      return screens > 0 && _listPreload.contains(index);
    }
    final pages = readSetting.preloadPageCount.value;
    return pages > 0 && _visibleOnlinePages.any((page) => (page - index).abs() <= pages);
  }

  // ScrollAwareImageProvider can ask on every frame. Inspect the existing
  // window without registering new demand or choosing between jump owners.
  bool isOnlineBodyInWindow(int index) => _onlineBodies[index]?.length == 1 && _inOnlineWindow(index);

  bool allowOnlinePreload(int index) {
    if (_inOnlineWindow(index)) {
      return true;
    }
    if (!_onlineReaderClosed && !_suspendedPages.contains(index)) {
      _waitingForPreload.add(index);
    }
    return false;
  }

  void syncOnlinePreload() {
    if (_onlineReaderClosed || !_appShowsReader || !_onlineRouteCurrent || readerViewport.key.currentContext == null) {
      return;
    }
    if (isInListReadDirection && readSetting.preloadDistance.value > 0) {
      // Fully warm lists publish positions on every scroll tick. Only
      // measure cells while a cold request could enter or leave the window.
      if (_waitingForPreload.isEmpty && _urlParses.isEmpty && _hrefParses.isEmpty &&
          !_onlineBodies.values.any((owners) => owners.any((load) => !load.isCancelled && !load.hasSingleFrame && !load.hasMultipleFrames))) {
        return;
      }
      // Both lists use screen height for their existing layout extent. The
      // horizontal list can therefore mount more than requested in portrait.
      final vertical = effectiveReadDirection == ReadDirection.top2bottomList;
      if (vertical ? !Get.isRegistered<VerticalListLayoutLogic>() : !Get.isRegistered<HorizontalListLayoutLogic>()) {
        // The previous layout can still report positions as it is replaced.
        return;
      }
      _listPreload = (layoutLogic as ListLayoutLogicMixin).onlinePreloadWindow(readSetting.preloadDistance.value);
    }
    for (final entry in _waitingParses.entries.toList()) {
      final index = entry.value.index;
      final href = identical(_hrefParses[index], entry.key);
      if (_inOnlineWindow(index) || (href && state.isMenuOpen && _hasPreview(index))) {
        continue;
      }
      _cancelParse(index, href: href);
      _waitingForPreload.add(index);
    }
    for (final index in _waitingForPreload.toList()) {
      if (!_inOnlineWindow(index)) {
        continue;
      }
      _waitingForPreload.remove(index);
      if (!_parseListeners.containsKey('$onlineImageId::$index')) {
        continue;
      }
      if (state.thumbnails[index] == null && state.parseImageHrefsStates[index] == LoadingState.idle) {
        beginToParseImageHref(index);
      } else if (_hasUrlOwner(index) && state.images[index] == null && state.parseImageUrlStates[index] == LoadingState.idle && state.thumbnails[index] != null) {
        // A strip preview can outlive the original's placeholder. Only
        // an original can start the next lookup for its body.
        beginToParseImageUrl(index, false);
      } else {
        updateSafely(['$onlineImageId::$index']);
      }
    }
  }

  void _suspendOnlinePage(int index) {
    // After a real page turn, recheck a displayed gap locally on return.
    if (_visibleOnlinePages.isNotEmpty && _refreshMissingHrefs.contains(index) && state.parseImageHrefsStates[index] == LoadingState.error) {
      _refreshMissingHrefs.remove(index);
      state.parseImageHrefsStates[index] = LoadingState.idle;
      _suspendedPages.add(index);
    }
    final owners = _onlineBodies[index];
    if (owners != null) {
      for (final load in owners) {
        load.setVisible(false);
        load.cancelUnfinished();
        if (load.isCancelled) {
          _suspendedPages.add(index);
        }
      }
    }
    if (_hrefParses.containsKey(index)) {
      if (!_appShowsReader || !_onlineRouteCurrent || (_waitingParses.containsKey(_hrefParses[index]) && !_hasPreview(index))) {
        _cancelParse(index, href: true);
      }
      _suspendedPages.add(index);
    }
    _releaseUrl(index, leaving: true);
  }

  // Dropping a placeholder or even the entire layout does not undo a GET.
  // The reader can still use its result on return. Never start a new attempt
  // for a departed owner, or let the reply start an offscreen body.
  void _releaseUrl(int index, {bool leaving = false}) {
    final token = _urlParses[index];
    if (token == null) {
      return;
    }
    if (!_appShowsReader || !_onlineRouteCurrent || _waitingParses.containsKey(token) || _reloadKeys.containsKey(index)) {
      _cancelParse(index, href: false);
    }
    if ((leaving || !token.isCancelled) && !isOnlinePageVisible(index)) {
      _suspendedPages.add(index);
    }
  }

  void closeOnlineReader() {
    if (_onlineReaderClosed) {
      return;
    }
    _onlineReaderClosed = true;
    _sliderPreview = null;
    _sliderJump = null;
    closePageText();
    _originalPages?.dispose();
    _readerUpscale?.dispose();
    _readerUpscale = null;
    if (state.readPageInfo.mode != ReadMode.online) {
      return;
    }
    state.visibleImageIndices.removeListener(_syncOnlineViewport);
    for (final index in _hrefParses.keys.toList()) {
      _cancelParse(index, href: true);
    }
    for (final index in _urlParses.keys.toList()) {
      _cancelParse(index, href: false);
    }
    for (final owners in _onlineBodies.values) {
      for (final load in owners) {
        load.cancel(evictCompleted: true);
      }
    }
    for (final request in _thumbnailResponses.values) {
      request.token.cancel();
    }
    _thumbnailResponses.clear();
    _onlineBodies.clear();
    for (final preview in _onlinePreviews.keys) {
      preview.cancel();
    }
    _onlinePreviews.clear();
    _previewErrors.clear();
    _parseListeners.clear();
    _parseSlots.clear();
    _urlSessions.clear();
    _freshUrls.clear();
    _refreshMissingHrefs.clear();
    _reloadKeys.clear();
    _bodyRefreshes.clear();
    _suspendedPages.clear();
    _recoveringPages.clear();
    _waitingForPreload.clear();
    _listPreload = const {};
    _visibleOnlinePages = const {};
  }

  bool _canLoadOnlinePage(int index, {bool href = false}) {
    if (_onlineReaderClosed) {
      return false;
    }
    if (!_appShowsReader || !_onlineRouteCurrent) {
      _suspendedPages.add(index);
      return false;
    }
    return !_suspendedPages.contains(index) || (href && state.isMenuOpen && _hasPreview(index));
  }

  bool _wantsLookup(int index, {bool href = false}) {
    if (href && state.isMenuOpen && _hasPreview(index)) {
      return true;
    }
    if (_suspendedPages.contains(index)) {
      return false;
    }
    if (isOnlinePageVisible(index) || _reloadKeys.containsKey(index)) {
      return true;
    }
    if (readerViewport.key.currentContext != null) {
      return _inOnlineWindow(index);
    }
    return (isInListReadDirection ? readSetting.preloadDistance.value : readSetting.preloadPageCount.value) > 0;
  }

  String? previewError(int index) => _previewErrors[previewStateId(index)];

  // Only a new cell joins the batch. An explicit retry is independent of
  // previous failures even if other cells are still queued.
  void beginPreview(int index, {bool retry = false}) {
    if (state.isMenuOpen && _hasPreview(index)) {
      _beginHref(index, preview: true, retry: retry);
    }
  }

  void beginToParseImageHref(int index) => _beginHref(index);

  void _beginHref(int index, {bool preview = false, bool retry = false}) {
    if (!_canLoadOnlinePage(index, href: true) ||
        !_wantsLookup(index, href: true) ||
        state.parseImageHrefsStates[index] == LoadingState.loading ||
        (!preview && _suspendedPages.contains(index) && _refreshMissingHrefs.contains(index))) {
      return;
    }

    if (retry || (!preview && state.parseImageHrefsStates[index] == LoadingState.error)) {
      _recoveringPages.remove(index);
    }
    final source = _gallerySession;
    final token = _hrefParses[index] = OnlineReaderToken(
      readerLimits,
      () => source == _gallerySession,
      () => _wantsLookup(index, href: true),
    );
    if (preview && !retry) {
      _previewParses.add(token);
    }
    // Only a known gap needs a layout recheck. A rejected document or
    // transport failure can use the existing ranges to resume at this group.
    final retryMissing = _refreshMissingHrefs.contains(index);
    state.parseImageHrefsStates[index] = LoadingState.loading;

    _scheduleParse(index, token, () async {
      try {
        await _parseImageHref(index, token, retryMissing: retryMissing);
      } finally {
        token.finishRead();
        _releasePreview(token);
        if (identical(_hrefParses[index], token)) {
          _hrefParses.remove(index);
        }
      }
    });
    _notifyIndicator('$parseImageHrefsStateId::$index');
    if (state.isMenuOpen) {
      _previewErrors.remove(previewStateId(index));
      _notifyIndicator(previewStateId(index));
    }
  }

  void _releasePreview(OnlineReaderToken token) {
    if (_previewParses.remove(token) && _previewParses.isEmpty) {
      _endPreviewBatch();
    }
  }

  void _endPreviewBatch() {
    _previewParses.clear();
    _previewRecovery = null;
    for (final group in _previewGroups.values) {
      group.read.close();
    }
    _previewGroups.clear();
  }

  // A preview or a second copy of a page can restart a lookup during build.
  // Its existing indicator may belong to a different subtree.
  void _notifyIndicator(String indicator) {
    if (!_parseListeners.containsKey(indicator)) {
      return;
    }
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _updateReaderAfterFrame(indicator);
    } else {
      updateSafely([indicator]);
    }
  }

  Future<void> _parseImageHref(int index, OnlineReaderToken token, {required bool retryMissing}) async {
    if (token.isCancelled) {
      return;
    }
    String message;
    try {
      log.trace('Begin to load Thumbnail $index with page size: ${state.thumbnailsCountPerPage}');
      final thumbnail = await state.thumbnailGroups.resolve(
        index,
        state.thumbnailsCountPerPage,
        (groupIndex, {required refresh}) => _requestThumbnailGroup(groupIndex, token, refresh: refresh),
        refreshMissing: retryMissing,
        resolveGap: (groupIndex) => _resolveThumbnailGap(index, groupIndex, token, retryMissing),
        accept: () => !token.isCancelled && !token.cleared && token.current(),
        onLoaded: (group, _) {
          if (!token.isCancelled && token.current()) {
            // Only notify newly supplied pages. Other active lookups
            // still own their completion and any explicit refresh.
            final resolved = <String>[];
            for (final image in group.images) {
              final page = image.imageIndex;
              if (page == index || state.thumbnails[page] != null || _reloadKeys.containsKey(page)) {
                continue;
              }
              state.thumbnails[page] = image.thumbnail;
              _refreshMissingHrefs.remove(page);
              final active = _hrefParses[page];
              if (active != null) {
                if (!_waitingParses.containsKey(active)) {
                  continue;
                }
                _cancelParse(page, href: true);
              }
              state.parseImageHrefsStates[page] = LoadingState.idle;
              final id = '$onlineImageId::$page';
              if (_parseListeners.containsKey(id)) {
                resolved.add(id);
              }
            }
            if (resolved.isNotEmpty) {
              updateSafely(resolved);
            }
          }
        },
      );
      if (token.isCancelled) {
        return;
      }
      if (!token.current()) {
        _restartDiscovery(index, token);
        return;
      }
      if (token.cleared) {
        throw DioException.requestCancelled(requestOptions: RequestOptions(), reason: 'Thumbnail page cleared');
      }
      state.thumbnails[index] ??= thumbnail;
      if (state.thumbnails[index] == null) {
        _refreshMissingHrefs.add(index);
      }
      message = 'parsePageFailed'.tr;
    } catch (error, stack) {
      if (token.isCancelled) {
        return;
      }
      if (!token.current()) {
        _restartDiscovery(index, token);
        return;
      }
      if (error is _PreviewFailure) {
        message = error.message;
      } else {
        log.error('Get thumbnails error!', error, stack);
        message = error is EHSiteException ? error.message : 'parsePageFailed'.tr;
      }
    }
    // A different lookup may have supplied this page while ours failed.
    if (state.thumbnails[index] != null) {
      _refreshMissingHrefs.remove(index);
      state.parseImageHrefsStates[index] = LoadingState.idle;
      updateSafely(['$onlineImageId::$index']);
      return;
    }
    final reason = token.limits.until == null ? message : token.limits.message;
    final preview = state.isMenuOpen && _hasPreview(index);
    if (preview && _parseListeners.containsKey(previewStateId(index))) {
      _previewErrors[previewStateId(index)] = reason;
    }
    if (_suspendedPages.contains(index) || (!isOnlinePageVisible(index) && !preview)) {
      _suspendedPages.add(index);
      // A preview may have kept discovery alive. Recheck a missing entry
      // when the original returns, without a retry loop in the strip.
      state.parseImageHrefsStates[index] = LoadingState.idle;
      _notifyIndicator(previewStateId(index));
      return;
    }
    if (isOnlinePageVisible(index)) {
      state.parseImageHrefErrorMsg = reason;
    } else {
      _suspendedPages.add(index);
      state.parseImageHrefErrorMsg ??= reason;
    }
    state.parseImageHrefsStates[index] = LoadingState.error;
    updateSafely(['$parseImageHrefsStateId::$index', previewStateId(index)]);
  }

  // Discovery, URL parsing and body loading are one visible attempt.
  // A new token, a second mount or a rebuild cannot reset this allowance.
  bool _allowSourceRecovery(int index, OnlineReaderToken? token, {required bool href}) {
    final limits = token?.limits ?? limitsForPage(index);
    final paused = token?.limited == true || limits.until != null;
    if (!paused && _recoveringPages.add(index)) {
      return true;
    }
    if (href) {
      state.parseImageHrefsStates[index] = LoadingState.error;
      state.parseImageHrefErrorMsg = paused ? limits.message : 'parsePageFailed'.tr;
      if (_parseListeners.containsKey(previewStateId(index))) {
        _previewErrors[previewStateId(index)] = state.parseImageHrefErrorMsg!;
      }
    } else {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = paused ? limits.message : 'parseURLFailed'.tr;
    }
    return false;
  }

  void _restartDiscovery(int index, OnlineReaderToken token, {bool resume = false}) {
    if (!identical(_hrefParses[index], token)) {
      return;
    }
    final preview = state.isMenuOpen && _parseListeners.containsKey(previewStateId(index));
    if (preview && _previewParses.contains(token)) {
      // The whole strip can follow one access renewal. A second change
      // also exhausts the recovery of cells still waiting for admission.
      final source = _gallerySession;
      if ((_previewRecovery ??= source) != source) {
        _recoveringPages.add(index);
      }
    }
    _cancelParse(index, href: true);
    if (!isOnlinePageVisible(index) && !preview) {
      _suspendedPages.add(index);
      return;
    }
    if (_allowSourceRecovery(index, token, href: true) && (resume || preview)) {
      _beginHref(index, preview: preview);
    } else {
      updateSafely(['$onlineImageId::$index']);
    }
  }

  OnlineReaderLimits get readerLimits => ehRequest.readerLimits(state.readPageInfo.galleryUrl);

  Uri? _pageAddress(int index) {
    try {
      final href = state.thumbnails[index]?.replacedMPVHref(index + 1, galleryUrl: state.readPageInfo.galleryUrl);
      return href == null ? null : Uri.tryParse(href);
    } on FormatException {
      return null;
    }
  }

  OnlineReaderLimits? _redirectedSite(Object? item) => item == null ? null : _redirectedSites[item];

  OnlineReaderLimits limitsForPage(int index) {
    final origin = readerLimits.forAddress(_pageAddress(index));
    return origin.until == null ? _redirectedSite(state.images[index]) ?? origin : origin;
  }

  Object get _gallerySession => (ehRequest.imagePageSession, state.readPageInfo.galleryUrl, state.readPageInfo.token);

  Future<DetailPageInfo?> _resolveThumbnailGap(int index, int groupIndex, OnlineReaderToken owner, bool retryMissing) async {
    // The original response was incomplete. A different consumer may have
    // since filled the gap under the same key. Never let a probe send a GET.
    final manual = _reloadKeys.containsKey(index);
    final canRefresh = (retryMissing || manual) && owner.limits.until == null;
    final revision = state.thumbnailGroups.layoutRevision;
    if (!manual && ehRequest.supportsReaderCacheOnly(detailUrl: state.readPageInfo.galleryUrl)) {
      var cached = await _requestThumbnailGroup(groupIndex, owner, cachedPage: index);
      if (owner.cacheMiss == ReaderCacheMiss.snapshotChanged) {
        // A conditional eviction lost its snapshot during parsing. Check
        // once for a replacement, even if the site has since paused.
        cached = await _requestThumbnailGroup(groupIndex, owner, cachedPage: index);
      }
      if (cached != null) {
        return cached;
      }
    }
    if (!canRefresh || owner.limited || state.thumbnails[index] != null || revision != state.thumbnailGroups.layoutRevision) {
      return null;
    }
    return _requestThumbnailGroup(groupIndex, owner, refresh: true);
  }

  Future<DetailPageInfo?> _requestThumbnailGroup(int groupIndex, OnlineReaderToken owner, {bool refresh = false, int? cachedPage}) async {
    if (owner.isCancelled || owner.cleared || !owner.current() || !owner.wanted()) {
      return null;
    }
    // A group can outlive the page that first requested it. Cancellation
    // belongs to the shared exchange, never to a particular placeholder.
    final source = _gallerySession;
    final address = ehRequest.detailPageAddress(state.readPageInfo.galleryUrl!, groupIndex);
    owner.watchAddress(address);
    final lookup = cachedPage != null
        ? _GroupLookup.cachedOnly
        : refresh
            ? _GroupLookup.refresh
            : _GroupLookup.normal;
    final key = (source, groupIndex, state.thumbnailGroups.layoutRevision, lookup);
    var pending = _thumbnailResponses[key];
    if (pending != null && (pending.token.isCancelled || !pending.token.current())) {
      pending = null;
    }
    // The rate limiter can admit the next preview after the previous GET
    // already ended. Share that attempt only while this strip queue drains.
    // Use the resolved group, never a guess based on the page number.
    final preview = cachedPage == null && _previewParses.contains(owner);
    if (preview) {
      final previous = _previewGroups[key];
      if (previous == null || previous.read.cleared) {
        _previewGroups[key] = (read: ImagePageRead(address), reason: null);
      } else if (pending == null) {
        throw _PreviewFailure(previous.reason ?? 'parsePageFailed'.tr);
      }
    }
    if (pending == null) {
      final request = _ThumbnailRequest();
      _thumbnailResponses[key] = pending = request;
      request.owners.add(owner);
      final token = request.token = OnlineReaderToken(
        readerLimits,
        () => source == _gallerySession && request.owners.any((o) => !o.isCancelled && !o.cleared),
        () => request.owners.any((o) => !o.isCancelled && !o.cleared && o.wanted()),
        cacheOnly: cachedPage != null,
        cacheGroup: (info) {
          // A partial group can still resolve some originals in memory.
          // Do not publish it under a different group or replay its gaps.
          if (info.pageCount <= 0 || info.imageNoFrom < 0) {
            throw const FormatException('Invalid reader thumbnail range');
          }
          if (groupIndex >= info.pageCount) {
            return false;
          }
          final group = ThumbnailGroup.fromResponse(groupIndex, state.thumbnailGroups.gid, state.thumbnailGroups.imageCount, info);
          if (cachedPage != null) {
            request.cachedGroup = group;
          }
          return group.images.isNotEmpty && group.images.length == info.imageNoTo - info.imageNoFrom + 1;
        },
      );
      final response = retry(
        () => token.run(
          () => ehRequest.requestDetailPage<DetailPageInfo>(
            galleryUrl: state.readPageInfo.galleryUrl!,
            thumbnailsPageIndex: groupIndex,
            useCacheIfAvailable: !refresh,
            cancelToken: token,
            parser: EHSpiderParser.detailPage2RangeAndThumbnails,
          ),
          allowCache: !refresh && ehRequest.supportsReaderCacheOnly(detailUrl: state.readPageInfo.galleryUrl),
        ),
        maxAttempts: 3,
        retryIf: (e) => token.canRetry(e) &&
            _hrefParses.entries.any((entry) => request.owners.contains(entry.value) &&
                (isOnlinePageVisible(entry.key) || (state.isMenuOpen && _hasPreview(entry.key)))),
        onRetry: (e) => log.error('Get thumbnails error!', (e as DioException).errorMsg),
      );
      request.result = Future.any<DetailPageInfo?>([response, token.whenCancel.then((_) => null)]).whenComplete(() {
        if (identical(_thumbnailResponses[key], request)) {
          _thumbnailResponses.remove(key);
        }
      });
    } else {
      pending.owners.add(owner);
    }
    try {
      final info = await pending.result;
      if (info == null || owner.isCancelled || owner.cleared || !owner.current()) {
        return null;
      }
      // A shared cache read may fill only one of several owners' gaps.
      if (cachedPage != null && pending.cachedGroup?.imageAt(cachedPage) == null) {
        return null;
      }
      if (pending.token.redirectedSite case final site?) {
        for (final thumbnail in info.thumbnails) {
          _redirectedSites[thumbnail] = site;
        }
      }
      return info;
    } catch (error) {
      if (preview && _previewParses.contains(owner) && !owner.isCancelled && !owner.cleared && owner.current()) {
        final previous = _previewGroups[key]!;
        final reason = pending.token.limits.until != null
            ? pending.token.limits.message
            : error is EHSiteException
                ? error.message
                : null;
        _previewGroups[key] = (read: previous.read, reason: reason);
      }
      if (cachedPage != null && pending.token.cacheMiss != null) {
        return null;
      }
      rethrow;
    } finally {
      if (cachedPage != null) {
        owner.cacheMiss = pending.token.cacheMiss;
      }
      owner.inheritRestriction(pending.token);
    }
  }

  Object _urlSession(int index) {
    final page = state.readPageInfo;
    final thumbnail = state.thumbnails[index];
    return (ehRequest.imagePageSession, page.galleryUrl, page.token, thumbnail?.href, thumbnail?.originImageHash);
  }

  // A successful lookup can be waiting for a return to the viewport. Check
  // its source again before using it or any reload key from that source.
  bool _discardStaleUrl(int index) {
    final session = _urlSessions[index];
    if (session == null || (session == _urlSession(index) && _urlParses[index]?.cleared != true)) {
      return false;
    }
    final token = _urlParses[index];
    _urlSessions.remove(index);
    _reloadKeys.remove(index);
    _bodyRefreshes.remove(index);
    _freshUrls.add(index);
    if (!isOnlinePageVisible(index)) {
      _suspendedPages.add(index);
    }
    _clearOnlineUrl(index);
    if (isOnlinePageVisible(index)) {
      _allowSourceRecovery(index, token, href: false);
    }
    return true;
  }

  bool _ownsUrlParse(int index, CancelToken token) {
    if (token.isCancelled || !identical(_urlParses[index], token)) {
      return false;
    }
    if (!_discardStaleUrl(index)) {
      return true;
    }
    if (isOnlinePageVisible(index)) {
      updateSafely(['$onlineImageId::$index']);
    }
    return false;
  }

  void beginToParseImageUrl(int index, bool reParse) {
    _discardStaleUrl(index);
    if (!_canLoadOnlinePage(index) || !_wantsLookup(index) || state.parseImageUrlStates[index] == LoadingState.loading ||
        (!reParse && (state.images[index] != null || state.parseImageUrlStates[index] == LoadingState.error))) {
      return;
    }
    if (reParse) {
      _recoveringPages.remove(index);
    }
    final source = _urlSessions[index] = _urlSession(index);
    final address = _pageAddress(index);
    if (address == null && state.thumbnails[index] != null) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = 'parseURLFailed'.tr;
      _notifyIndicator('$parseImageUrlStateId::$index');
      return;
    }
    final token = _urlParses[index] = OnlineReaderToken(
      readerLimits.forAddress(address),
      () => source == _urlSession(index),
      () => _wantsLookup(index),
      address: address == null ? null : EHCacheManager.withoutQuery(address),
    );
    state.parseImageUrlStates[index] = LoadingState.loading;
    _scheduleParse(index, token, () => _parseImageUrl(index, reParse, token));
    _notifyIndicator('$parseImageUrlStateId::$index');
  }

  Future<void> _parseImageUrl(int index, bool reParse, OnlineReaderToken token) async {
    if (token.isCancelled) {
      return;
    }
    final manual = _reloadKeys.containsKey(index);
    final reloadKey = _reloadKeys[index];
    try {
      final image = await retry<GalleryImage?>(
        () {
          // Also runs after retry backoff. Never send the previous request
          // using a replacement client or credentials.
          if (!_ownsUrlParse(index, token)) {
            return null;
          }
          if (_suspendedPages.contains(index)) {
            _retryUrlOnReturn(index);
            return null;
          }
          final fresh = reParse || manual || _freshUrls.contains(index);
          return token.run(
            () => requestImage(index, fresh, reloadKey, cancelToken: token),
            allowCache: !fresh && ehRequest.supportsReaderCacheOnly(),
          );
        },
        maxAttempts: 3,
        retryIf: (e) => isOnlinePageVisible(index) && _ownsUrlParse(index, token) && token.canRetry(e),
        onRetry: (e) => log.error('Parse gallery image failed, index: $index', (e as DioException).errorMsg),
      );
      if (image == null || !_ownsUrlParse(index, token)) {
        return;
      }
      _freshUrls.remove(index);
      _reloadKeys.remove(index);
      state.parseImageUrlErrorMsg[index] = null;
      if (token.redirectedSite case final site?) {
        _redirectedSites[image] = site;
      }
      state.images[index] = image;
      state.parseImageUrlStates[index] = LoadingState.success;
      if (!_suspendedPages.contains(index)) {
        updateSafely(['$onlineImageId::$index']);
      }
    } on DioException {
      _showParseUrlError(index, token, 'parseURLFailed'.tr);
    } on EHParseException catch (e) {
      _showParseUrlError(index, token, e.message.tr, invalidPage: true);
    } on EHSiteException catch (e) {
      _showParseUrlError(index, token, e.message.tr);
    } catch (error, stack) {
      if (_ownsUrlParse(index, token)) {
        log.error('Parse gallery image failed, index: $index', error, stack);
        _showParseUrlError(index, token, 'parseURLFailed'.tr);
      }
    } finally {
      if (identical(_urlParses[index], token)) {
        token.finishRead();
        _urlParses.remove(index);
      }
    }
  }

  void _retryUrlOnReturn(int index, {bool invalidPage = false}) {
    _suspendedPages.add(index);
    // Guarded readers only publish parsed pages and retire the exact bad
    // snapshot. A later cache hit may already be a valid replacement.
    if (invalidPage && !ehRequest.supportsReaderCacheOnly()) {
      _freshUrls.add(index);
    }
    state.parseImageUrlErrorMsg[index] = null;
    _cancelParse(index, href: false);
  }

  void _showParseUrlError(int index, OnlineReaderToken token, String message, {bool invalidPage = false}) {
    // A rejected temporary entry may have been purged by the parser
    // itself. Surface the error instead of automatically requesting it again.
    token.finishRead();
    if (!_ownsUrlParse(index, token)) {
      return;
    }
    if (!isOnlinePageVisible(index)) {
      _retryUrlOnReturn(index, invalidPage: invalidPage && !token.limited);
      return;
    }
    state.parseImageUrlStates[index] = LoadingState.error;
    state.parseImageUrlErrorMsg[index] = token.limited || token.limits.until != null ? token.limits.message : message;
    updateSafely(['$parseImageUrlStateId::$index']);
  }

  Future<GalleryImage> requestImage(int index, bool reParse, String? reloadKey, {CancelToken? cancelToken}) {
    return ehRequest.requestImagePage(
      state.thumbnails[index]!.replacedMPVHref(index + 1, galleryUrl: state.readPageInfo.galleryUrl),
      reloadKey: reloadKey,
      cancelToken: cancelToken,
      parser: EHSpiderParser.imagePage2GalleryImage,
      useCacheIfAvailable: !reParse,
    );
  }

  void reloadCurrentOnlinePage() {
    final index = state.visibleImageIndices.value.firstOrNull;
    if (index != null && isOnlinePageVisible(index)) {
      reloadImage(index);
    }
  }

  void reloadImage(int index) {
    if (_onlineReaderClosed || state.readPageInfo.mode != ReadMode.online || index < 0 || index >= state.readPageInfo.pageCount) {
      return;
    }
    _discardStaleUrl(index);
    _recoveringPages.remove(index);
    final limits = limitsForPage(index);
    if (limits.until != null) {
      toast(limits.message, isShort: false);
      return;
    }
    if (_reloadKeys.containsKey(index) && (_hrefParses.containsKey(index) || _urlParses.containsKey(index))) {
      return;
    }
    _reloadKeys.putIfAbsent(index, () => state.images[index]?.reloadKey);
    _bodyRefreshes[index] = OnlineReaderImageRefresh();
    _clearOnlineUrl(index);
    if (state.thumbnails[index] == null) {
      beginToParseImageHref(index);
    } else {
      beginToParseImageUrl(index, true);
    }
    updateSafely(['$onlineImageId::$index']);
  }

  void _clearOnlineUrl(int index) {
    if (pageText?.index == index) {
      closePageText();
    }
    _originalPages?.forgetOnline(index);
    _cancelParse(index, href: false);
    _onlineBodies[index]?.forEach((load) => load.cancel());
    state.images[index] = null;
    state.imageContainerSizes[index] = null;
    state.parseImageUrlStates[index] = LoadingState.idle;
    state.parseImageUrlErrorMsg[index] = null;
  }

  void listen2VolumeKeys() {
    if (readSetting.enablePageTurnByVolumeKeys.isFalse) {
      volumeService.cancelListen();
      return;
    }

    volumeService.listen((VolumeEventType type) {
      if (type == VolumeEventType.volumeUp) {
        layoutLogic.toPrev();
      } else if (type == VolumeEventType.volumeDown) {
        layoutLogic.toNext();
      }
    });
  }

  void restoreVolumeListener() {
    volumeService.cancelListen();
  }

  /// If [immersiveMode], switch to [SystemUiMode.immersiveSticky], otherwise reset to [SystemUiMode.edgeToEdge]
  void applyCurrentImmersiveMode() {
    if (GetPlatform.isWindows) {
      clearImageContainerSized();
      updateSafely([pageId]);
    }

    if (readSetting.enableImmersiveMode.isTrue) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void restoreImmersiveMode() {
    if (GetPlatform.isMobile) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void applyCurrentBrightness() {
    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      ScreenBrightness().setScreenBrightness(readSetting.customBrightness.value.toDouble() / 100);
    }
  }

  void resetBrightness() {
    if (GetPlatform.isMobile) {
      ScreenBrightness().resetScreenBrightness();
    }
  }

  void updateDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.deviceDirection.value == DeviceDirection.followSystem) {
      restoreDeviceOrientation();
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
    }
  }

  void restoreDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    SystemChrome.setPreferredOrientations([]);
  }

  @override
  void didChangeMetrics() {
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return;
    }

    if (readSetting.deviceDirection.value != DeviceDirection.followSystem) {
      return;
    }

    final Size size = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    final bool isPortrait = size.height >= size.width;

    if (_lastIsPortrait == null) {
      _lastIsPortrait = isPortrait;
      return;
    }

    if (_lastIsPortrait == isPortrait) {
      return;
    }

    _lastIsPortrait = isPortrait;

    final ReadDirection targetDirection = isPortrait ? readSetting.portraitReadDirection.value : readSetting.landscapeReadDirection.value;
    final String directionName = targetDirection.name.tr;
    final String orientationKey = isPortrait ? 'portrait' : 'landscape';
    toast('${'autoSwitchedReadDirection'.tr}: $directionName (${orientationKey.tr})');

    onEffectiveSettingChanged();
  }

  void onEffectiveSettingChanged() {
    cancelSlide();
    interruptSliderJump();
    clearImageContainerSized();
    state.readPageInfo.initialIndex = state.readPageInfo.currentImageIndex;
    _syncDisplayFirstPageAloneToState();
    updateSafely([layoutId]);
  }

  void _syncDisplayFirstPageAloneToState() {
    final bool effective = effectiveDisplayFirstPageAlone;
    if (state.displayFirstPageAlone != effective) {
      state.displayFirstPageAlone = effective;
      layoutLogic.toggleDisplayFirstPageAlone();
      updateSafely([topMenuId, bottomMenuId]);
    }
  }

  bool get isPortrait {
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      return true;
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      return false;
    }
    final Size size = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    return size.height >= size.width;
  }

  ReadDirection get effectiveReadDirection {
    if (readSetting.autoDetectWebtoon.isTrue && state.readPageInfo.readDirection != null) {
      return state.readPageInfo.readDirection!;
    }
    if (readSetting.enableOrientationSpecificReadDirection.isFalse || !GetPlatform.isMobile) {
      return readSetting.readDirection.value;
    }
    if (isPortrait) {
      return readSetting.portraitReadDirection.value;
    }
    return readSetting.landscapeReadDirection.value;
  }

  bool get _hasReaderInputFocus {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return state.focusNode.hasPrimaryFocus && _onlineRouteCurrent && !_onlineReaderClosed &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
  }

  bool handlesWheelZoom(PointerScrollEvent event) => _hasReaderInputFocus && _isZoomWheel(event);
  bool allowsWheelScroll(PointerScrollEvent event) => _hasReaderInputFocus && !_isZoomWheel(event);

  bool _isZoomWheel(PointerScrollEvent event) {
    if (event.scrollDelta.dy == 0) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    final modifier = switch ((keys.isControlPressed, keys.isAltPressed, keys.isShiftPressed, keys.isMetaPressed)) {
      (true, false, false, false) => ReaderWheelZoomModifier.control,
      (false, true, false, false) => ReaderWheelZoomModifier.alt,
      (false, false, true, false) => ReaderWheelZoomModifier.shift,
      (false, false, false, true) => ReaderWheelZoomModifier.meta,
      _ => null,
    };
    return modifier == readSetting.wheelZoomModifier.value;
  }

  void saveReadDirection(ReadDirection value) {
    state.readPageInfo.readDirection = null;

    if (readSetting.enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      if (isPortrait) {
        readSetting.savePortraitReadDirection(value);
      } else {
        readSetting.saveLandscapeReadDirection(value);
      }
    } else {
      readSetting.saveReadDirection(value);
    }
  }

  int get effectiveImageRegionWidthRatio {
    if (!GetPlatform.isMobile || readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.imageRegionWidthRatio.value;
    }
    return isPortrait ? readSetting.portraitImageRegionWidthRatio.value : readSetting.landscapeImageRegionWidthRatio.value;
  }

  bool get effectiveDisplayFirstPageAlone {
    if (!GetPlatform.isMobile || readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.displayFirstPageAlone.value;
    }
    return isPortrait ? readSetting.portraitDisplayFirstPageAlone.value : readSetting.landscapeDisplayFirstPageAlone.value;
  }

  bool get isInListReadDirection => ReadSetting.isListDirection(effectiveReadDirection);

  bool get isInDoubleColumnReadDirection => ReadSetting.isDoubleColumnDirection(effectiveReadDirection);

  bool get isInSinglePageReadDirection => ReadSetting.isSinglePageDirection(effectiveReadDirection);

  bool get isInFitWidthReadDirection => ReadSetting.isFitWidthDirection(effectiveReadDirection);

  bool get isInRight2LeftDirection => ReadSetting.isRight2LeftDirection(effectiveReadDirection);

  void toggleMenu() {
    closePageText();
    state.isMenuOpen = !state.isMenuOpen;
    if (!state.isMenuOpen) {
      cancelSlide();
      resetThumbnailScroll();
      state.focusNode.requestFocus();
    }
    update([topMenuId, bottomMenuId, rightBottomInfoId]);
  }

  Future<void> toggleAutoMode() async {
    if (state.autoMode) {
      return closeAutoMode();
    }

    bool? begin = await Get.dialog(const AutoModeIntervalDialog());
    if (begin == null || !begin) {
      return;
    }

    enterAutoMode();
  }

  void enterAutoMode() {
    state.autoMode = true;
    update([autoModeId]);
    layoutLogic.enterAutoMode();
  }

  void closeAutoMode() {
    state.autoMode = false;
    update([autoModeId]);
    layoutLogic.closeAutoMode();
  }

  void handleTapZone(int index, BuildContext context) {
    if (!inited) {
      return;
    }

    if (state.isScrolling) {
      return;
    }

    switch (readSetting.tapZoneConfig.actions[index]) {
      case TapZoneAction.none:
        break;
      case TapZoneAction.toggleMenu:
        toggleMenu();
      case TapZoneAction.prevPage:
        toPrev();
      case TapZoneAction.nextPage:
        toNext();
      case TapZoneAction.flipLeft:
        toLeft();
      case TapZoneAction.flipRight:
        toRight();
      case TapZoneAction.back:
        if (!state.showTapZoneGuide && pageText == null && ModalRoute.isCurrentOf(context) == true) {
          Navigator.of(context).maybePop();
        }
    }
  }

  /// click right arrow key
  void toLeft() {
    layoutLogic.toLeft();
  }

  /// click right arrow key
  void toRight() {
    layoutLogic.toRight();
  }

  /// to prev image or screen
  void toPrev() {
    layoutLogic.toPrev();
  }

  /// to next image or screen
  void toNext() {
    layoutLogic.toNext();
  }

  void handleM() {
    toggleDisplayFirstPageAlone();
  }

  void jump2ImageIndex(int pageIndex) {
    followReader();
    layoutLogic.jump2ImageIndex(pageIndex);
  }

  // Keep a continuous thumb position separate from the painted original.
  // A repaint can report that same original again on every drag frame.
  double? _sliderPreview;
  bool _slideCancelled = false;
  _SliderJump? _sliderJump;

  double get sliderValue => _sliderPreview ?? (_sliderJump?.destination ?? state.readPageInfo.currentImageIndex) + 1.0;
  bool get isSliderJump => _sliderJump != null;

  void startSlide(double pageNo) {
    _slideCancelled = false;
    _sliderPreview = pageNo;
  }

  void cancelSlide() {
    if (_sliderPreview == null) {
      return;
    }
    // Slider also calls onChangeEnd when its drag recognizer is cancelled.
    _slideCancelled = true;
    _sliderPreview = null;
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      updateSafelyInNextFrame([sliderId, pageNoId]);
    } else {
      updateSafely([sliderId, pageNoId]);
    }
  }

  void handleSlide(double pageNo) {
    if (UIConfig.isMacOS) {
      if (_slideCancelled || _onlineReaderClosed) {
        return;
      }
      _sliderPreview = pageNo;
      updateSafely([sliderId, pageNoId]);
      return;
    }
    if ((pageNo - 1).toInt() != state.readPageInfo.currentImageIndex) {
      closePageText();
    }
    state.readPageInfo.currentImageIndex = (pageNo - 1).toInt();
    update([sliderId, pageNoId]);
  }

  void handleSlideEnd(double pageNo) {
    final index = (pageNo - 1).toInt();
    if (!UIConfig.isMacOS) {
      jump2ImageIndex(index);
      // The slider may already have set currentImageIndex before the page paints.
      updateSafely([thumbnailNoId]);
      return;
    }
    if (_sliderPreview == null || _onlineReaderClosed) {
      return;
    }
    _sliderPreview = null;
    _browsingThumbnails = false;
    final jump = _sliderJump;
    if (jump == null) {
      unawaited(_jumpFromSlider(index));
    } else {
      jump.destination = index;
    }
    updateSafely([sliderId, pageNoId]);
  }

  // An indexed scroll can briefly paint both lists. Wait for the final
  // composition and coalesce further releases until the old list detaches.
  Future<void> _jumpFromSlider(int target) async {
    final jump = _sliderJump = _SliderJump(target);
    try {
      while (_sliderJump == jump) {
        final index = jump.destination;
        await layoutLogic.jump2ImageIndex(index);
        if (_sliderJump != jump) {
          return;
        }
        await WidgetsBinding.instance.endOfFrame;
        if (jump.destination == index) {
          break;
        }
      }
    } finally {
      if (_sliderJump == jump) {
        _sliderJump = null;
        _recordVisiblePages(state.visibleImageIndices.value, jump.paintedReadIndex);
        updateSafely([sliderId, pageNoId]);
      }
    }
  }

  void interruptSliderJump() {
    if (_sliderJump != null) {
      _sliderJump = null;
      updateSafely([sliderId, pageNoId]);
    }
  }

  void followReaderScroll() {
    if (isSliderJump && isInListReadDirection) {
      (layoutLogic as ListLayoutLogicMixin).stopSliderTransition();
    }
    followReader();
  }

  // The list publishes cell edges after layout. Resume only the latest
  // waiting jump. An active animation consumes its own queue on completion.
  void onThumbnailLayout(double pixels) {
    _thumbnailLayoutPixels = pixels;
    final next = _nextThumbnail;
    if (next != null && _thumbnailScroll == null) {
      _nextThumbnail = null;
      syncThumbnails(next);
    }
  }

  // Each side of the cross-fade has its own coordinate system. Remember
  // the item at pixel zero when that list first attaches.
  void registerThumbnailList(ScrollPosition position, ScrollablePositionedList list) {
    final destination = _thumbnailDestination;
    _thumbnailCenters[position.context] ??= destination == null ? (list.initialScrollIndex, list.initialAlignment) : (destination, 0.0);
  }

  bool acceptsThumbnailInput(ScrollPosition position, double opacity) {
    if (isClosed || !state.isMenuOpen || !state.thumbnailsScrollController.isAttached) {
      return false;
    }
    // The package keeps the more visible list on cancellation. Its opacity
    // resets immediately, before the losing list is removed on the next build.
    return _thumbnailDestination != null ? opacity >= 0.5 : position == state.thumbnailsScrollOffsetController.position;
  }

  void alignThumbnails(int index, double alignment) {
    interruptThumbnailScroll();
    state.thumbnailsScrollController.jumpTo(index: index, alignment: alignment);
    _thumbnailCenters[state.thumbnailsScrollOffsetController.position.context] = (index, alignment);
  }

  // A wheel or a pan, unlike a pointer down, does not stop an indexed
  // transition. Cancel it through the list controller, preserving both the
  // center and the pixels of the list that actually received the input.
  void takeOverThumbnails(ScrollPosition position) {
    _browsingThumbnails = true;
    final center = _thumbnailDestination == null ? null : _thumbnailCenters[position.context];
    interruptThumbnailScroll();
    if (center != null && state.thumbnailsScrollController.isAttached) {
      final (index, alignment) = center;
      final pixels = position.pixels;
      state.thumbnailsScrollController.jumpTo(index: index, alignment: alignment);
      position.jumpTo(pixels);
    }
  }

  // Only a new action in the reader supersedes browsing the strip.
  // A late body report or a deferred spread jump still belongs to the old turn.
  void followReader([int? target]) {
    cancelSlide();
    interruptSliderJump();
    if (!_browsingThumbnails) {
      return;
    }
    _browsingThumbnails = false;
    if (target != null) {
      syncThumbnails(target);
    }
  }

  void resetThumbnailScroll() {
    // Already sent lookups remain shareable. A new menu owns a new batch.
    if (_previewParses.isNotEmpty) {
      _endPreviewBatch();
    }
    _browsingThumbnails = false;
    _thumbnailDestination = null;
    _thumbnailLayoutPixels = null;
    _thumbnailScroll = null;
    _nextThumbnail = null;
    _thumbnailPointers.clear();
  }

  bool get isTouchingThumbnails => _thumbnailPointers.isNotEmpty;

  void interruptThumbnailScroll() {
    _thumbnailDestination = null;
    _nextThumbnail = null;
    if (_thumbnailScroll == null) {
      return;
    }
    // A press or jumpTo can cancel the incoming list before it mounts,
    // leaving scrollTo pending forever. If mounted, let it detach first.
    final frame = WidgetsBinding.instance.endOfFrame;
    if (_thumbnailScroll == frame) {
      return;
    }
    _thumbnailScroll = frame;
    unawaited(frame.then((_) => _finishThumbnailScroll(frame)));
  }

  void startThumbnailInteraction(PointerEvent event) {
    _browsingThumbnails = true;
    _thumbnailPointers.add(event.pointer);
    interruptThumbnailScroll();
  }

  void endThumbnailInteraction(PointerEvent event) {
    _thumbnailPointers.remove(event.pointer);
  }

  /// Keep the latest target while the list animates. Starting a second long
  /// scroll mid-transition would leave the list with a deferred scroll callback.
  void syncThumbnails(int targetImageIndex) {
    // The body will report a requested page when it paints. Its notification
    // must not restart a jump that a subsequent wheel or drag interrupted.
    _thumbnailAnchor = targetImageIndex;
    if (_browsingThumbnails) {
      return;
    }
    final controller = state.thumbnailsScrollController;
    if (isClosed || _onlineReaderClosed || !state.isMenuOpen || readSetting.showThumbnails.isFalse || !controller.isAttached || isTouchingThumbnails) {
      return;
    }
    // A wheel event changes pixels before the list reports new cell edges.
    if (_thumbnailScroll != null ||
        _thumbnailLayoutPixels == null ||
        _thumbnailLayoutPixels != state.thumbnailsScrollOffsetController.position.pixels) {
      _nextThumbnail = targetImageIndex;
      return;
    }
    _nextThumbnail = null;
    final visible = getCurrentVisibleThumbnails();
    if (visible.isEmpty) {
      return;
    }
    if (visible.last.index == state.readPageInfo.pageCount - 1 && visible.last.itemTrailingEdge <= 1 && targetImageIndex > visible.first.index) {
      return;
    }
    // Leave up to two preceding previews in view, including on narrow screens.
    final slots = visible.where((item) => item.itemLeadingEdge >= 0 && item.itemTrailingEdge <= 1).length;
    final start = max(0, targetImageIndex - (slots - 1).clamp(0, 2));
    // A partially clipped first cell can still report a rounded edge of zero.
    // Avoid interrupting a drag when no movement is needed.
    final position = state.thumbnailsScrollOffsetController.position;
    if (visible.first.index == start && visible.first.itemLeadingEdge == 0 && (start != 0 || position.pixels == position.minScrollExtent)) {
      return;
    }
    final scroll = _scrollThumbnailStrip(start, visible.first, position);
    _thumbnailScroll = scroll;
    unawaited(scroll.whenComplete(() async {
      // A long jump swaps lists. Wait for the new list's visible positions.
      if (_thumbnailScroll == scroll && _nextThumbnail != null) {
        await WidgetsBinding.instance.endOfFrame;
      }
      _finishThumbnailScroll(scroll);
    }));
  }

  Future<void> _scrollThumbnailStrip(int start, ItemPosition first, ScrollPosition position) {
    const duration = Duration(milliseconds: 200);
    // A visible or centered first cell has a real leading boundary even
    // beyond the cache window. Its rounded item offset loses fractional pixels.
    if (start == 0 && (first.index == 0 || _thumbnailCenters[position.context]?.$1 == 0)) {
      return position.animateTo(position.minScrollExtent, duration: duration, curve: Curves.linear);
    }
    if (start < first.index) {
      // After a pan reanchors the list, cached cells before its center can
      // report offsets relative to the center. Measure from a visible cell.
      final width = position.viewportDimension;
      final distance = (first.index - start) * thumbnailStride - first.itemLeadingEdge * width;
      // The list caches two viewports or its configured minimum. Include
      // the cell straddling that boundary, but keep distant jumps animated
      // by the two-list transition.
      final list = position.context.storageContext.findAncestorWidgetOfExactType<ScrollablePositionedList>();
      final cacheExtent = max(2 * width, list?.minCacheExtent ?? 0.0);
      if (distance <= cacheExtent + thumbnailStride) {
        final target = position.pixels - distance;
        // Item edges round to logical pixels. If the minimum differs by
        // more than half a pixel, it may be estimated from just a separator.
        // Let the indexed transition lay out the missing first cell.
        final minimum = position.minScrollExtent;
        if (start != 0 || (target - minimum).abs() <= 0.5 + precisionErrorTolerance) {
          return position.animateTo(start == 0 ? minimum : target, duration: duration, curve: Curves.linear);
        }
      }
    }
    _thumbnailDestination = start;
    return state.thumbnailsScrollController.scrollTo(index: start, duration: duration);
  }

  void _finishThumbnailScroll(Future<void> scroll) {
    if (_thumbnailScroll != scroll) {
      return;
    }
    final next = _nextThumbnail;
    _thumbnailDestination = null;
    _thumbnailScroll = null;
    _nextThumbnail = null;
    // Another explicit request can repeat the interrupted destination.
    if (next != null) {
      syncThumbnails(next);
    }
  }

  void handleTapSuperResolutionButton() {
    state.useSuperResolution = !state.useSuperResolution;
    log.info('toggle super resolution mode: ${state.useSuperResolution}');
    updateSafely([topMenuId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  List<SuperResolutionStatus>? superResolutionStatuses(SuperResolutionService service) {
    final page = state.readPageInfo;
    final gid = page.gid;
    final type = switch (page.mode) {
      ReadMode.downloaded when state.currentDownload != null => SuperResolutionType.gallery,
      ReadMode.archive => SuperResolutionType.archive,
      _ => null,
    };
    if (gid == null || gid <= 0 || type == null) {
      return null;
    }

    // Older tasks may have skipped empty slots, shifting even the in-range indices.
    final info = service.get(gid, type);
    if (info == null || info.type != type || info.imageStatuses.length != page.pageCount || state.images.length != page.pageCount) {
      return null;
    }
    return info.imageStatuses;
  }

  String getSuperResolutionProgress() {
    final pages = superResolutionStatuses(superResolutionService);
    return pages == null ? '' : '(${pages.where((status) => status == SuperResolutionStatus.success).length}/${pages.length})';
  }

  void toggleDisplayFirstPageAlone() {
    log.info('toggleDisplayFirstPageAlone->${!state.displayFirstPageAlone}');
    state.displayFirstPageAlone = !state.displayFirstPageAlone;

    layoutLogic.toggleDisplayFirstPageAlone();
    updateSafely([topMenuId, bottomMenuId]);
  }

  List<ItemPosition> getCurrentVisibleThumbnails() {
    if (!state.thumbnailsScrollController.isAttached) {
      return const [];
    }
    return filterAndSortItems(state.thumbnailPositionsListener.itemPositions.value);
  }

  /// for some reason like slow loading of some image, [ItemPositions] may be not in index order, and even some of
  /// them are not in viewport
  List<ItemPosition> filterAndSortItems(Iterable<ItemPosition> positions) {
    positions = positions.where((item) => !(item.itemTrailingEdge < 0 || item.itemLeadingEdge > 1)).toList();
    (positions as List<ItemPosition>).sort((a, b) => a.index - b.index);
    return positions;
  }

  bool get canSwitchGallery =>
      readSetting.enableAutoSwitchGallery.isTrue && state.readPageInfo.adjacentGalleryFinder != null && switchGalleryHandler != null;

  /// User tries to turn to the page before the first one or after the last one, e.g. by tapping, keys or mouse wheel.
  ///
  /// The first try only shows which gallery is the previous or next one, and trying again switches to it, so that users won't leave
  /// current gallery by accident.
  void handleTurnPageBeyondBoundary(bool next) {
    if (!canSwitchGallery || _isLoadingAdjacentGallery || isSwitchingGallery) {
      return;
    }

    /// Mouse wheel and long pressed keys trigger this continuously, only a try after a pause is regarded as a confirmation
    DateTime now = DateTime.now();
    bool isNewTry = _lastTurnPageBeyondBoundaryTime == null || now.difference(_lastTurnPageBeyondBoundaryTime!) > const Duration(milliseconds: 400);
    _lastTurnPageBeyondBoundaryTime = now;

    SwitchGalleryHint? hint = state.switchGalleryHint;
    if (hint != null && hint.next == next) {
      if (isNewTry && hint.gallery != null) {
        _switchGallery(hint.gallery!);
      } else {
        _hideSwitchGalleryHintLater();
      }
      return;
    }

    state.switchGalleryHint = SwitchGalleryHint(next: next, gallery: state.readPageInfo.adjacentGalleryFinder!.call(next));
    updateSafely([switchGalleryHintId]);
    _hideSwitchGalleryHintLater();
  }

  /// Dragging beyond the first or last page works the same as [handleTurnPageBeyondBoundary]
  void handleScrollNotification(ScrollNotification notification) {
    if (notification is UserScrollNotification && notification.direction != ScrollDirection.idle) {
      followReader();
    }
    if (!canSwitchGallery) {
      return;
    }

    /// ignore scrollables in the other axis, e.g. the one of a single image in fit width mode
    Axis axis = effectiveReadDirection == ReadDirection.top2bottomList ? Axis.vertical : Axis.horizontal;
    if (notification.metrics.axis != axis) {
      return;
    }

    if (notification is ScrollStartNotification) {
      _dragOverscroll = 0;
    } else if (notification is OverscrollNotification && notification.dragDetails != null) {
      _dragOverscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      double dragOverscroll = _dragOverscroll;
      _dragOverscroll = 0;
      if (dragOverscroll.abs() >= 40) {
        handleTurnPageBeyondBoundary(dragOverscroll > 0);
      }
    }
  }

  void hideSwitchGalleryHint() {
    _switchGalleryHintTimer?.cancel();
    if (state.switchGalleryHint != null) {
      state.switchGalleryHint = null;
      updateSafely([switchGalleryHintId]);
    }
  }

  void _hideSwitchGalleryHintLater() {
    _switchGalleryHintTimer?.cancel();
    _switchGalleryHintTimer = Timer(const Duration(seconds: 4), hideSwitchGalleryHint);
  }

  Future<void> _switchGallery(AdjacentGallery gallery) async {
    _isLoadingAdjacentGallery = true;

    ReadPageInfo? readPageInfo;
    try {
      readPageInfo = await gallery.loadReadPageInfo();
    } catch (e, s) {
      log.error('Load adjacent gallery failed: ${gallery.title}', e, s);
    }

    _isLoadingAdjacentGallery = false;

    /// read page is closed while loading
    if (isClosed) {
      return;
    }

    if (readPageInfo == null || readPageInfo.pageCount <= 0) {
      hideSwitchGalleryHint();
      toast('switchGalleryFailed'.tr);
      return;
    }

    log.info('Switch gallery in read page: ${state.readPageInfo.galleryTitle} -> ${readPageInfo.galleryTitle}');

    if (state.autoMode) {
      closeAutoMode();
    }
    isSwitchingGallery = true;
    closeOnlineReader();
    switchGalleryHandler!.call(readPageInfo);
  }

  int? _lastReadImageIndex;
  late final readerViewport = ReaderViewport(pageCount: state.readPageInfo.pageCount, onChanged: _recordVisiblePages);
  late final singlePageZoom = ReaderSinglePageZoom();

  bool panZoomedPage(AxisDirection direction) {
    if (isInSinglePageReadDirection) {
      return singlePageZoom.pan(direction);
    }
    int? spreadIndex;
    if (isInDoubleColumnReadDirection) {
      if (!Get.isRegistered<HorizontalDoubleColumnLayoutLogic>()) {
        return true;
      }
      final layout = Get.find<HorizontalDoubleColumnLayoutLogic>();
      if (!layout.initCompleter.isCompleted || !layout.state.pageController.hasClients) {
        return true;
      }
      final page = layout.state.pageController.page;
      if (page == null) {
        return false;
      }
      spreadIndex = page.round();
    }
    return readerViewport.panVisible(state.readPageInfo.currentImageIndex, direction, spreadIndex: spreadIndex);
  }

  void _recordVisiblePages(List<int> visible, int? readIndex) {
    if (isClosed || (_onlineReaderClosed && UIConfig.isMacOS)) {
      return;
    }
    state.updateVisibleImageIndices(visible);
    final jump = _sliderJump;
    if (jump != null) {
      // Loading still follows the real viewport. Only the final painted
      // pages may move the strip or become the saved reading position.
      jump.paintedReadIndex = readIndex;
      return;
    }
    final session = pageText;
    if (session != null) {
      if (_waitingForTextImage && (visible.isEmpty || readIndex == session.index)) {
        _waitingForTextImage = false;
        // Fitting the first original can briefly remove the placeholder.
        // Only an empty, idle panel for that same page may span the gap.
        if (visible.isEmpty &&
            session.index == state.readPageInfo.currentImageIndex &&
            state.imageContainerSizes[session.index] != null &&
            session.text == null &&
            session.action == null &&
            session.status == null) {
          return;
        }
      }
      if (!visible.contains(session.index)) {
        closePageText();
      }
    }
    if (visible.isEmpty) {
      return;
    }

    final anchor = visible.first;
    if (readIndex != null) {
      _lastReadImageIndex = readIndex;
    }
    // A placeholder can briefly leave the viewport when its decoded page
    // takes over. The same page reappearing must not undo a manual strip drag.
    if (_thumbnailAnchor != anchor) {
      syncThumbnails(anchor);
    }
    final current = state.readPageInfo.currentImageIndex;
    final index = readIndex ?? (visible.contains(current) ? current : anchor);
    if (state.readPageInfo.currentImageIndex == index) {
      return;
    }

    /// left the first or last page
    if (state.switchGalleryHint != null) {
      hideSwitchGalleryHint();
    }

    state.readPageInfo.currentImageIndex = index;
    closePageText();
    update([sliderId, pageNoId, thumbnailNoId]);
  }

  Future<void> _flushReadProgress() async {
    final index = _lastReadImageIndex;
    if (index == null) {
      return;
    }
    await readProgressService.updateReadProgress(
      state.readPageInfo.readProgressRecordStorageKey,
      index,
    );
  }

  void clearImageContainerSized() {
    state.imageContainerSizes = List.generate(state.readPageInfo.pageCount, (_) => null);
  }

  Future<void> openReadSetting(BuildContext context) async {
    if (styleSetting.isInDesktopLayout || styleSetting.isInTabletLayout) {
      await _showReadSettingDrawer(context);
    } else {
      await _pushReadSettingPage();
    }
  }

  Future<void> _pushReadSettingPage() async {
    restoreImmersiveMode();
    toRoute(Routes.settingRead, id: fullScreen)?.then((_) {
      applyCurrentImmersiveMode();
      state.focusNode.requestFocus();
    });
  }

  /// The drawer covers only part of read page, so keep immersive mode. Otherwise system bars show up during its animation,
  /// and the drawer and read page jitter because the safe area changes. Toggling immersive mode inside it still applies at once.
  Future<void> _showReadSettingDrawer(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withOpacity(0.4),
      builder: (_) {
        double width = MediaQuery.of(context).size.width * 0.55;
        if (width < 360) {
          width = 360;
        }
        if (width > 600) {
          width = 600;
        }
        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            child: Material(
              elevation: 16,
              child: Navigator(
                key: const Key('readPageLogic'),
                initialRoute: '/',
                onGenerateRoute: (settings) {
                  final bool useCupertino = preferenceSetting.enableSwipeBackGesture.isTrue;
                  if (settings.name == '/') {
                    return _buildDrawerRoute(
                      builder: (_) => const SettingReadPage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  if (settings.name == '/keyboard_shortcuts') {
                    return _buildDrawerRoute(
                      builder: (_) => const SettingKeyboardShortcutsPage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  if (settings.name == '/tap_zone_style') {
                    return _buildDrawerRoute(
                      builder: (_) => const SettingTapZonePage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  return null;
                },
              ),
            ),
          ),
        );
      },
    );

    state.focusNode.requestFocus();
  }

  Route _buildDrawerRoute({
    required Widget Function(BuildContext) builder,
    required RouteSettings settings,
    required bool useCupertino,
  }) {
    if (useCupertino) {
      return PageRouteBuilder(
        pageBuilder: (context, __, ___) => builder(context),
        transitionsBuilder: (_, animation, __, child) => SlideTransition(
          position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: animation, curve: Curves.easeInOut)),
          child: child,
        ),
        settings: settings,
      );
    }
    return PageRouteBuilder(
      pageBuilder: (context, __, ___) => builder(context),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
      settings: settings,
    );
  }
}
