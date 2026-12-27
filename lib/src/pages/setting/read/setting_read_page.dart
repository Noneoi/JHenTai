import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../../../config/ui_config.dart';
import '../../../extension/widget_extension.dart';
import '../../../routes/routes.dart';
import '../../../service/log.dart';
import '../../../service/macos_reader_super_resolution.dart';
import '../../../setting/preference_setting.dart';
import '../../../setting/read_setting.dart';
import '../../../setting/style_setting.dart';
import '../../../utils/route_util.dart';
import '../../../utils/text_input_formatter.dart';
import '../../../utils/toast_util.dart';
import '../../home_page.dart';
import '../keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';
import '../setting_controls.dart';
import 'reader_appearance_settings.dart';
import 'tap_zone/setting_tap_zone_page.dart';

class SettingReadPage extends StatefulWidget {
  const SettingReadPage({super.key});

  @override
  State<SettingReadPage> createState() => _SettingReadPageState();
}

class _SettingReadPageState extends State<SettingReadPage> {
  // Keep drafts while rows scroll out of view, change position or temporarily disappear.
  final _inputs = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => settingPage(context, 'readSetting', _tiles);

  List<Widget> _tiles() {
    final settings = readSetting;
    final mobile = GetPlatform.isMobile;
    return [
      if (GetPlatform.isMacOS) const ReaderAppearanceSettings(),
      if (mobile || GetPlatform.isWindows)
        settingSwitch('enableImmersiveMode', settings.enableImmersiveMode, settings.saveEnableImmersiveMode,
            hint: mobile ? 'enableImmersiveHint'.tr : 'enableImmersiveHint4Windows'.tr),
      settingSwitch('keepScreenAwakeWhenReading', settings.keepScreenAwakeWhenReading, settings.saveKeepScreenAwakeWhenReading),
      if (mobile) ...[
        settingSwitch('enableCustomReadBrightness', settings.enableCustomReadBrightness, settings.saveEnableCustomReadBrightness),
        Obx(() => _brightness(settings)),
      ],
      settingSwitch('showThumbnails', settings.showThumbnails, settings.saveShowThumbnails),
      settingSwitch('showScrollBar', settings.showScrollBar, settings.saveShowScrollBar),
      settingSwitch('showStatusInfo', settings.showStatusInfo, settings.saveShowStatusInfo),
      if (mobile)
        settingSwitch('enablePageTurnByVolumeKeys', settings.enablePageTurnByVolumeKeys, settings.saveEnablePageTurnByVolumeKeys,
            hint: GetPlatform.isIOS ? 'enablePageTurnByVolumeKeysHint'.tr : null),
      settingSwitch('enablePageTurnAnime', settings.enablePageTurnAnime, settings.saveEnablePageTurnAnime),
      settingSwitch('enableDoubleTapToScaleUp', settings.enableDoubleTapToScaleUp, settings.saveEnableDoubleTapToScaleUp),
      if (settings.enableDoubleTapToScaleUp.value) _zoomFactors(settings),
      settingSwitch('enableTapDragToScaleUp', settings.enableTapDragToScaleUp, settings.saveEnableTapDragToScaleUp),
      if (GetPlatform.isDesktop)
        settingDropdown('wheelZoomModifier', settings.wheelZoomModifier.value, ReaderWheelZoomModifier.values, settings.saveWheelZoomModifier,
            label: _modifierLabel, expanded: true),
      if (GetPlatform.isMacOS) ...[
        settingDropdown('singlePageStartCorner', settings.singlePageStartCorner.value, ReaderStartCorner.values, settings.saveSinglePageStartCorner,
            label: (corner) => corner.label.tr, expanded: true),
        settingSwitch('holdToZoom', settings.holdToZoom, settings.saveHoldToZoom, hint: 'holdToZoomHint'.tr),
      ],
      settingSwitch('enableBottomMenu', settings.enableBottomMenu, settings.saveEnableBottomMenu),
      settingSwitch('enableAutoSwitchGallery', settings.enableAutoSwitchGallery, settings.saveEnableAutoSwitchGallery,
          hint: 'enableAutoSwitchGalleryHint'.tr),
      _subpage('tapZoneStyle', Routes.settingTapZoneStyle, const SettingTapZonePage()),
      if (MacosReaderSuperResolution.isSupported) ...[
        settingSwitch('autoUpscaleReaderPages', settings.autoUpscaleReaderPages, settings.saveAutoUpscaleReaderPages,
            hint: 'autoUpscaleReaderHint'.trParams({'width': '${settings.readerUpscaleWidthLimit.value}'})),
        if (settings.autoUpscaleReaderPages.value)
          settingDropdown('readerUpscaleWidthLimit', settings.readerUpscaleWidthLimit.value, MacosReaderSuperResolution.widthLimits,
              settings.saveReaderUpscaleWidthLimit, label: (width) => '$width px'),
      ],
      settingSwitch('enableImageMaxKilobytes', settings.enableMaxImageKilobyte, settings.saveEnableMaxImageKilobyte),
      if (settings.enableMaxImageKilobyte.value)
        _numberInput('imageMaxKilobytes', settings.maxImageKilobyte, settings.saveMaxImageKilobyte, kilobytes: true)
            .fadeIn(const Key('imageMaxKilobytes')),
      if (GetPlatform.isDesktop) ...[
        settingSwitch('useThirdPartyViewer', settings.useThirdPartyViewer, settings.saveUseThirdPartyViewer),
        _viewerPath(settings),
        _subpage('keyboardShortcuts', Routes.settingKeyboardShortcuts, const SettingKeyboardShortcutsPage()),
      ],
      ..._directionTiles(settings),
      settingDropdown(
        'spaceBetweenImages',
        settings.imageSpace.value,
        [for (final space in ReadSetting.imageSpaces) if (space != 7 || settings.imageSpace.value == 7) space],
        settings.saveImageSpace,
      ),
    ];
  }

  List<Widget> _directionTiles(ReadSetting settings) {
    final separate = settings.usesOrientationSpecificDirection;
    final portrait = separate && settings.portraitReadDirection.value == ReadDirection.top2bottomList;
    final landscape = separate && settings.landscapeReadDirection.value == ReadDirection.top2bottomList;
    final global = !separate && settings.readDirection.value == ReadDirection.top2bottomList;
    final list = settings.isInListReadDirection;
    return [
      if (GetPlatform.isMobile) ...[
        settingDropdown('deviceOrientation', settings.deviceDirection.value, DeviceDirection.values, settings.saveDeviceDirection),
        settingSwitch('enableOrientationSpecificReadDirection', settings.enableOrientationSpecificReadDirection,
            settings.saveEnableOrientationSpecificReadDirection, hint: 'enableOrientationSpecificReadDirectionHint'.tr),
      ],
      if (separate) ...[
        settingDropdown('portraitReadDirection', settings.portraitReadDirection.value, ReadDirection.values, settings.savePortraitReadDirection)
            .fadeIn(const Key('portraitReadDirection')),
        settingDropdown('landscapeReadDirection', settings.landscapeReadDirection.value, ReadDirection.values, settings.saveLandscapeReadDirection)
            .fadeIn(const Key('landscapeReadDirection')),
      ] else
        settingDropdown('readDirection', settings.readDirection.value, ReadDirection.values, settings.saveReadDirection),
      settingSwitch('autoDetectWebtoon', settings.autoDetectWebtoon, settings.saveAutoDetectWebtoon, hint: 'autoDetectWebtoonHint'.tr),
      if (portrait || landscape || global)
        ListTile(
          title: Text('notchOptimization'.tr),
          subtitle: Text('notchOptimizationHint'.tr),
          trailing: Switch(value: settings.notchOptimization.value, onChanged: settings.saveNotchOptimization),
        ),
      if (portrait)
        _numberInput('portraitImageRegionWidthRatio', settings.portraitImageRegionWidthRatio, settings.savePortraitImageRegionWidthRatio)
            .fadeIn(const Key('portraitImageRegionWidthRatio')),
      if (landscape)
        _numberInput('landscapeImageRegionWidthRatio', settings.landscapeImageRegionWidthRatio, settings.saveLandscapeImageRegionWidthRatio)
            .fadeIn(const Key('landscapeImageRegionWidthRatio')),
      if (global) _numberInput('imageRegionWidthRatio', settings.imageRegionWidthRatio, settings.saveImageRegionWidthRatio),
      if (list) ...[
        _preload('preloadDistanceInOnlineMode', settings.preloadDistance, settings.savePreloadDistance, distance: true),
        _preload('preloadDistanceInLocalMode', settings.preloadDistanceLocal, settings.savePreloadDistanceLocal, distance: true),
      ],
      if (!settings.isEveryInListReadDirection) ...[
        _preload('preloadPageCount', settings.preloadPageCount, settings.savePreloadPageCount),
        _preload('preloadPageCountInLocalMode', settings.preloadPageCountLocal, settings.savePreloadPageCountLocal),
      ],
      if (separate) ...[
        if (ReadSetting.isDoubleColumnDirection(settings.portraitReadDirection.value))
          settingSwitch('portraitDisplayFirstPageAlone', settings.portraitDisplayFirstPageAlone, settings.savePortraitDisplayFirstPageAlone)
              .fadeIn(const Key('portraitDisplayFirstPageAlone')),
        if (ReadSetting.isDoubleColumnDirection(settings.landscapeReadDirection.value))
          settingSwitch('landscapeDisplayFirstPageAlone', settings.landscapeDisplayFirstPageAlone, settings.saveLandscapeDisplayFirstPageAlone)
              .fadeIn(const Key('landscapeDisplayFirstPageAlone')),
      ] else if (settings.isInDoubleColumnReadDirection)
        settingSwitch('displayFirstPageAloneGlobally', settings.displayFirstPageAlone, settings.saveDisplayFirstPageAlone)
            .fadeIn(const Key('displayFirstPageAloneGlobally')),
      if (list) ...[
        settingDropdown('autoModeStyle', settings.autoModeStyle.value, AutoModeStyle.values, settings.saveAutoModeStyle)
            .fadeIn(const Key('autoModeStyle')),
        settingDropdown('turnPageMode', settings.turnPageMode.value, TurnPageMode.values, settings.saveTurnPageMode, hint: 'turnPageModeHint'.tr)
            .fadeIn(const Key('turnPageMode')),
      ],
    ];
  }

  Widget _preload(String title, RxInt field, ValueChanged<int> save, {bool distance = false}) {
    return settingDropdown(
      title,
      field.value,
      ReadSetting.preloadChoices,
      save,
      unit: distance ? Text('ScreenHeight'.tr, style: UIConfig.settingPageListTileTrailingTextStyle(context)) : null,
    ).fadeIn(Key(title));
  }

  Widget _numberInput(String title, RxInt field, Future<void> Function(int) save, {bool kilobytes = false}) {
    final controller = _inputs.putIfAbsent(title, () => TextEditingController(text: field.value.toString()));
    final max = kilobytes ? ReadSetting.maxImageKilobyteLimit : 100;
    Future<void> submit() async {
      final next = int.tryParse(controller.text);
      if (next == null || next < 1 || next > max) {
        return;
      }
      try {
        await save(next);
        if (mounted) {
          toast('saveSuccess'.tr);
        }
      } catch (error, stack) {
        log.error('Failed to save $title', error, stack);
        if (mounted) {
          toast('saveFailed'.tr);
        }
      }
    }

    return settingControl(title, (context, stacked) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: kilobytes ? 72 : 50,
            child: TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(isDense: true),
              textAlign: TextAlign.center,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                IntRangeTextInputFormatter(minValue: 1, maxValue: max),
              ],
              onSubmitted: kilobytes ? null : (_) => submit(),
            ),
          ),
          kilobytes ? Text('KB', style: UIConfig.settingPageListTileTrailingTextStyle(context)) : const Text('%'),
          IconButton(
            onPressed: submit,
            icon: Icon(Icons.check, color: UIConfig.resumePauseButtonColor(context)),
          ),
        ],
      );
    });
  }

  Widget _brightness(ReadSetting settings) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          const Icon(Icons.brightness_6),
          const SizedBox(width: 16),
          Text(settings.customBrightness.value.toString()),
          Expanded(
            child: Slider(
              value: settings.customBrightness.value.toDouble(),
              max: 100,
              onChanged: (value) => settings.saveCustomBrightness(value.toInt()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _zoomFactors(ReadSetting settings) {
    final number = NumberFormat.decimalPattern(Get.locale?.languageCode);
    return ListTile(
      title: Text('doubleTapZoomFactor'.tr),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('doubleTapZoomFactorHint'.tr),
          Wrap(
            spacing: 8,
            children: [
              for (final factor in ReadSetting.doubleTapZoomFactors)
                ChoiceChip(
                  label: Text('${number.format(factor)}×'),
                  selected: factor == settings.doubleTapZoomFactor.value,
                  onSelected: (selected) {
                    if (selected) {
                      settings.saveDoubleTapZoomFactor(factor);
                    }
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _modifierLabel(ReaderWheelZoomModifier modifier) => switch (modifier) {
        ReaderWheelZoomModifier.control => GetPlatform.isMacOS ? '⌃ Control' : 'Ctrl',
        ReaderWheelZoomModifier.alt => GetPlatform.isMacOS ? '⌥ Option' : 'Alt',
        ReaderWheelZoomModifier.shift => 'Shift',
        ReaderWheelZoomModifier.meta => GetPlatform.isMacOS ? '⌘ Command' : (GetPlatform.isWindows ? 'Win' : 'Super'),
        ReaderWheelZoomModifier.disabled => 'wheelZoomOff'.tr,
      };

  Widget _subpage(String title, String route, Widget page) {
    return ListTile(
      title: Text(title.tr),
      subtitle: Text('${title}Hint'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () {
        final navigator = Navigator.of(context);
        if (navigator == Navigator.of(context, rootNavigator: true) ||
            [left, right, leftV2, rightV2].any((side) => navigator.widget.key == Get.keys[side])) {
          toRoute(route);
          return;
        }

        // Stay inside the reader drawer's own navigator.
        final slide = preferenceSetting.enableSwipeBackGesture.value && styleSetting.isInMobileLayout;
        navigator.push(PageRouteBuilder<void>(
          pageBuilder: (_, __, ___) => page,
          transitionsBuilder: (_, animation, __, child) {
            if (!slide) {
              return FadeTransition(opacity: animation, child: child);
            }
            return SlideTransition(
              position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: animation, curve: Curves.easeInOut)),
              child: child,
            );
          },
          transitionDuration: UIConfig.defaultPageRouteTransitionDuration,
        ));
      },
    );
  }

  Widget _viewerPath(ReadSetting settings) {
    return ListTile(
      title: Text('thirdPartyViewerPath'.tr),
      subtitle: Text(settings.thirdPartyViewerPath.value ?? ''),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () async {
        FilePickerResult? result;
        try {
          result = await FilePicker.platform.pickFiles();
        } on Exception catch (error) {
          log.error('Pick 3-rd party viewer failed', error);
          log.uploadError(error);
        }
        if (result == null || result.files.length != 1) {
          return;
        }
        final path = result.files.single.path;
        if (path != null) {
          settings.saveThirdPartyViewerPath(path);
        }
      },
    );
  }
}
