import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/mixin/scroll_status_listener.dart';
import 'package:jhentai/src/mixin/scroll_status_listener_state.dart';
import 'package:jhentai/src/mixin/window_widget_mixin.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/pages/read/read_page_thumbnails.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/widget/tap_zone_guide_overlay.dart';
import 'package:window_manager/window_manager.dart';

import '../../config/ui_config.dart';
import '../../service/gallery_download/download_path_resolver.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/macos_reader_super_resolution.dart';
import '../../setting/advanced_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/route_util.dart';
import '../../utils/toast_util.dart';
import '../../widget/eh_image.dart';
import 'reader_canvas.dart';
import 'reader_copy_pages_dialog.dart';
import 'reader_file_previews.dart';
import 'reader_shortcuts.dart';
import 'reader_text_panel.dart';
import '../../widget/eh_read_page_stack.dart';
import '../../widget/eh_thumbnail.dart';
import '../../widget/loading_state_indicator.dart';
import 'layout/horizontal_double_column/horizontal_double_column_layout.dart';
import 'layout/base/reader_upscale_image.dart';
import 'layout/base/online_reader_body.dart';
import 'layout/base/reader_original_pages.dart';
import 'layout/vertical_list/vertical_list_layout.dart';

/// Hosts the read page of one gallery, and replaces it with the one of another gallery when user switches to the previous or next
/// gallery, so that the route is kept and there is no page transition.
class ReadPage extends StatefulWidget {
  const ReadPage({super.key});

  @override
  State<ReadPage> createState() => _ReadPageHostState();
}

class _ReadPageHostState extends State<ReadPage> {
  /// Null while switching gallery
  late ReadPageInfo? readPageInfo = ModalRoute.settingsOf(context)!.arguments as ReadPageInfo;

  /// [ReadPageLogic] and layout logics are singletons, so dispose those of the old gallery in one frame, and create new ones in the
  /// next frame.
  void switchGallery(ReadPageInfo newReadPageInfo) {
    setState(() => readPageInfo = null);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => readPageInfo = newReadPageInfo);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (readPageInfo == null) {
      return const ReaderCanvas(child: SizedBox.expand());
    }

    return _ReadPageBody(key: ObjectKey(readPageInfo), readPageInfo: readPageInfo!, onSwitchGallery: switchGallery);
  }
}

class _ReadPageBody extends StatefulWidget {
  final ReadPageInfo readPageInfo;
  final ValueChanged<ReadPageInfo> onSwitchGallery;

  const _ReadPageBody({super.key, required this.readPageInfo, required this.onSwitchGallery});

  @override
  State<_ReadPageBody> createState() => _ReadPageBodyState();
}

class _ReadPageBodyState extends State<_ReadPageBody> with ScrollStatusListener, WindowListener, WindowWidgetMixin {
  late final ReadPageLogic logic;
  late final ReadPageState state;
  ReaderFilePreviews? _filePreviews;

  @override
  void initState() {
    logic = Get.put<ReadPageLogic>(ReadPageLogic(readPageInfo: widget.readPageInfo));
    logic.switchGalleryHandler = widget.onSwitchGallery;
    state = logic.state;

    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    logic.setOnlineRouteCurrent(ModalRoute.isCurrentOf(context) ?? true);
  }

  @override
  void dispose() {
    _filePreviews?.dispose();
    logic.closeOnlineReader();

    /// Normally [ReadPageLogic] is deleted by GetX when the route is disposed. But the route is kept when switching gallery, delete
    /// it now to make room for the one of the new gallery.
    if (logic.isSwitchingGallery) {
      Get.delete<ReadPageLogic>(force: true);
    }

    super.dispose();
  }

  @override
  ScrollStatusListerState get scrollStatusListerState => state;

  @override
  Brightness? get titleBarBrightness => Brightness.dark;

  @override
  Color? get titleBarColor => Colors.black;

  @override
  double get fullScreenTopPadding => 0;

  bool _dismissTextPanel() {
    if (logic.pageText == null) {
      return false;
    }
    logic.closePageText();
    state.focusNode.requestFocus();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    Widget child = AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
        statusBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: ReaderShortcuts(
        focusNode: state.focusNode,
        allowReload: () => !state.isMenuOpen && !state.showTapZoneGuide,
        allowAction: (action) => (!state.showTapZoneGuide && logic.pageText == null) || action == ReadAction.back,
        dismissPanel: _dismissTextPanel,
        pan: GetPlatform.isMacOS ? logic.panZoomedPage : null,
        actions: {
          ReadAction.toNext: logic.toNext,
          ReadAction.toPrev: logic.toPrev,
          ReadAction.toLeft: logic.toLeft,
          ReadAction.toRight: logic.toRight,
          ReadAction.back: () {
            if (state.showTapZoneGuide) {
              logic.dismissTapZoneGuide();
            } else if (!_dismissTextPanel()) {
              backRoute();
            }
          },
          ReadAction.toggleMenu: logic.toggleMenu,
          ReadAction.toggleFirstPageAlone: logic.handleM,
          ReadAction.toggleFullScreen: toggleFullScreen,
          if (state.readPageInfo.mode == ReadMode.online) ReadAction.reloadCurrentOnlinePage: logic.reloadCurrentOnlinePage,
        },
        child: DefaultTextStyle(
          style: DefaultTextStyle.of(context).style.copyWith(
                color: UIConfig.readPageForeGroundColor,
                fontSize: 12,
                decoration: TextDecoration.none,
              ),
          child: Container(
            color: Colors.black,
            child: Stack(
              children: [
                EHReadPageStack(
                  children: [
                    buildGestureRegion(),
                    ReaderCanvas(child: buildLayout()),
                    GetBuilder<ReadPageLogic>(
                      id: logic.guideOverlayId,
                      builder: (_) => state.showTapZoneGuide
                          ? TapZoneGuideOverlay(onDismiss: logic.dismissTapZoneGuide)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
                buildRightBottomInfo(context),
                buildSwitchGalleryHint(context),
                buildTopMenu(context),
                buildBottomMenu(context),
                if (ReaderOriginalPages.isSupported)
                  Positioned.fill(
                    child: GetBuilder<ReadPageLogic>(
                      id: logic.pageTextId,
                      builder: (_) {
                        final session = logic.pageText;
                        return session == null
                            ? const SizedBox.shrink()
                            : ReaderTextPanel(key: ObjectKey(session), session: session, onClose: _dismissTextPanel);
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    if (state.readPageInfo.mode == ReadMode.online || ReaderOriginalPages.isSupported) {
      child = PopScope(onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          logic.closeOnlineReader();
        }
      }, child: child);
    }

    return GetBuilder<ReadPageLogic>(
      id: logic.pageId,
      builder: (_) {
        if (readSetting.enableImmersiveMode.isFalse) {
          return buildWindow(child: child);
        }
        return child;
      },
    );
  }

  @override
  Widget buildWindow({required Widget child}) {
    return GetPlatform.isWindows
        ? buildWindowsTitle(child)
        : GetPlatform.isLinux
            ? buildLinuxTitle(child)
            : GetPlatform.isMacOS
                ? buildMaxOSTitle(child)
                : child;
  }

  /// Main region to display images
  Widget buildLayout() {
    Widget child = GetBuilder<ReadPageLogic>(
      id: logic.layoutId,
      builder: (_) {
        checkScrollLayout();
        return LayoutBuilder(
          builder: (context, constraints) {
            // A covering route also rebuilds the reader. Dropping fitted sizes
            // for the same viewport would collapse a long page to its placeholder.
            if (state.displayRegionSize != constraints.biggest) {
              state.displayRegionSize = constraints.biggest;
              logic.clearImageContainerSized();
            }

            if (logic.effectiveReadDirection == ReadDirection.top2bottomList) {
              return VerticalListLayout();
            }
            if (logic.isInListReadDirection) {
              return HorizontalListLayout();
            }
            if (logic.isInDoubleColumnReadDirection) {
              return HorizontalDoubleColumnLayout();
            }
            return HorizontalPageLayout();
          },
        );
      },
    );

    if (MacosReaderSuperResolution.isSupported) {
      final layout = child;
      child = Obx(() => ReaderUpscaleScope(
            session: logic.configureReaderUpscale(readSetting.autoUpscaleReaderPages.value ? readSetting.readerUpscaleWidthLimit.value : null),
            child: layout,
          ));
    }
    if (UIConfig.isMacOS) {
      child = Listener(
        onPointerDown: (_) => logic.interruptSliderJump(),
        onPointerPanZoomStart: (_) {
          if (logic.isSliderJump) {
            logic.followReaderScroll();
          }
        },
        child: child,
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        logic.handleScrollNotification(notification);
        return false;
      },
      child: wrapScrollListener(child),
    );
  }

  /// Tell user which gallery will be opened when turning page beyond the first or last page
  Widget buildSwitchGalleryHint(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: max(MediaQuery.of(context).viewPadding.bottom, UIConfig.readPageBottomSpacingHeight) + 56,
      child: IgnorePointer(
        child: GetBuilder<ReadPageLogic>(
          id: logic.switchGalleryHintId,
          builder: (_) {
            SwitchGalleryHint? hint = state.switchGalleryHint;

            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: hint == null ? const SizedBox.shrink() : _buildSwitchGalleryHintCard(hint),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSwitchGalleryHintCard(SwitchGalleryHint hint) {
    String boundaryText = hint.next ? 'alreadyLastPage'.tr : 'alreadyFirstPage'.tr;
    String actionText = hint.gallery == null
        ? (hint.next ? 'noNextGallery'.tr : 'noPrevGallery'.tr)
        : (hint.next ? 'turnPageAgainToReadNextGallery'.tr : 'turnPageAgainToReadPrevGallery'.tr);

    return Center(
      key: ValueKey('${hint.next}::${hint.gallery?.title}'),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.symmetric(horizontal: 24),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.85),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hint.gallery == null ? Icons.block : (hint.next ? Icons.skip_next : Icons.skip_previous),
              color: UIConfig.readPageForeGroundColor,
              size: 28,
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$boundaryText · $actionText', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  if (hint.gallery != null)
                    Text(
                      hint.gallery!.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, height: 1.4),
                    ).marginOnly(top: 4),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// right-bottom info
  Widget buildRightBottomInfo(BuildContext context) {
    return Positioned(
      bottom: 0,
      right: 0,
      child: Obx(
        () {
          if (readSetting.showStatusInfo.isFalse) {
            return const SizedBox();
          }

          Widget child = DefaultTextStyle(
            style: DefaultTextStyle.of(context).style.copyWith(
                  color: UIConfig.readPageForeGroundColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.none,
                ),
            child: Container(
              decoration: BoxDecoration(
                color: GetPlatform.isMacOS && readSetting.readerBackground.value != ReaderBackground.black
                    ? Colors.black.withValues(alpha: 0.72)
                    : UIConfig.readPageRightBottomRegionColor,
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(8)),
              ),
              alignment: Alignment.center,

              /// keep the text out of the right system inset, e.g. the vertical status bar of iPhone Duo's inner screen,
              /// except in immersive mode, where the status bar is hidden
              padding: EdgeInsets.only(
                right: readSetting.enableImmersiveMode.isTrue ? 32 : max(32, MediaQuery.paddingOf(context).right + 8),
                bottom: 1,
                top: 3,
                left: 6,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _buildPageNoInfo().marginOnly(right: 10),
                  _buildCurrentTime().marginOnly(right: 10),
                  if (!GetPlatform.isDesktop) _buildBatteryLevel(),
                ],
              ),
            ),
          );

          return GetBuilder<ReadPageLogic>(
            id: logic.rightBottomInfoId,
            builder: (_) => state.isMenuOpen ? child.fadeOut() : child.fadeIn(),
          );
        },
      ),
    );
  }

  Widget _buildPageNoInfo() {
    return GetBuilder<ReadPageLogic>(
      id: logic.pageNoId,
      builder: (_) => Text('${logic.sliderValue.toInt()}/${state.readPageInfo.pageCount}'),
    );
  }

  Widget _buildCurrentTime() {
    return GetBuilder<ReadPageLogic>(
      id: logic.currentTimeId,
      builder: (_) => Text(DateFormat('HH:mm').format(DateTime.now())),
    );
  }

  Widget _buildBatteryLevel() {
    return GetBuilder<ReadPageLogic>(
      id: logic.batteryId,
      builder: (_) => Text('${state.batteryLevel}%'),
    );
  }

  /// gesture for turn page and pop menu
  Widget buildGestureRegion() {
    return GetBuilder<ReadPageLogic>(
      id: logic.tapZoneId,
      builder: (_) {
        TapZoneConfig config = readSetting.tapZoneConfig;
        List<int> columnFlex = [
          config.leftColumnWidthRatio,
          config.middleColumnWidthRatio,
          config.rightColumnWidthRatio,
        ];
        List<int> rowFlex = [
          config.topRowHeightRatio,
          config.middleRowHeightRatio,
          config.bottomRowHeightRatio,
        ];
        Widget buildCell(int index) {
          final back = config.actions[index] == TapZoneAction.back;
          void tap() => logic.handleTapZone(index, context);
          final gesture = GestureDetector(
            onTap: tap,
            // In the margins there may be no image gesture to win a hold.
            onLongPress: back ? () {} : null,
            excludeFromSemantics: back,
            behavior: HitTestBehavior.opaque,
          );
          return Expanded(
            flex: columnFlex[index % 3],
            child: back ? Semantics(label: TapZoneAction.back.i18nKey.tr, button: true, onTap: tap, child: gesture) : gesture,
          );
        }

        return Column(
          children: [
            for (int row = 0; row < 3; row++)
              Expanded(
                flex: rowFlex[row],
                child: Row(
                  children: [
                    for (int col = 0; col < 3; col++) buildCell(row * 3 + col),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  bool get _showResolutionProgress =>
      GetPlatform.isDesktop &&
      state.readPageInfo.gid != null &&
      (state.readPageInfo.mode == ReadMode.downloaded || state.readPageInfo.mode == ReadMode.archive) &&
      state.readPageInfo.useSuperResolution;

  // Leave room for the back button, title spacing and the reader actions.
  bool _compactMenus(BuildContext context) {
    if (!GetPlatform.isMacOS) {
      return false;
    }
    final media = MediaQuery.of(context);
    // Reserve two more button widths for the AI progress counter.
    final actions = _showResolutionProgress ? 6 : 4;
    return media.size.width - media.padding.horizontal < actions * kToolbarHeight + 2 * kMinInteractiveDimension;
  }

  Widget _readerActions(BuildContext context) {
    PopupMenuItem<VoidCallback> action(IconData icon, String label, VoidCallback callback, {bool? enabled}) {
      return PopupMenuItem(
        value: callback,
        child: Semantics(
          toggled: enabled,
          child: Row(children: [
            Icon(icon, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(label, maxLines: 3, overflow: TextOverflow.ellipsis)),
            if (enabled == true) const Icon(Icons.check, size: 18),
          ]),
        ),
      );
    }

    return ExcludeFocus(
      excluding: !state.isMenuOpen,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        child: PopupMenuButton<VoidCallback>(
          icon: const Icon(Icons.more_vert, color: UIConfig.readPageButtonColor),
          onSelected: (callback) {
            if (mounted && state.isMenuOpen) {
              callback();
            }
          },
          itemBuilder: (_) {
            final locked = logic.singlePageZoom.locked.value;
            return [
              if (logic.isInSinglePageReadDirection)
                action(locked ? Icons.lock : Icons.lock_open, (locked ? 'unlockSinglePageZoom' : 'lockSinglePageZoom').tr, logic.singlePageZoom.toggleLock, enabled: locked),
              if (_showResolutionProgress)
                action(Icons.auto_awesome, 'AI${logic.getSuperResolutionProgress()}', logic.handleTapSuperResolutionButton, enabled: state.useSuperResolution),
              if (logic.isInDoubleColumnReadDirection)
                action(Icons.looks_one, 'displayFirstPageAlone'.tr, logic.toggleDisplayFirstPageAlone, enabled: state.displayFirstPageAlone),
              action(Icons.schedule, 'readerAutoTurn'.tr, logic.toggleAutoMode, enabled: state.autoMode),
              if (MacosReaderSuperResolution.isSupported)
                action(Icons.auto_awesome_outlined, 'autoUpscaleReaderPages'.tr,
                    () => readSetting.saveAutoUpscaleReaderPages(!readSetting.autoUpscaleReaderPages.value),
                    enabled: readSetting.autoUpscaleReaderPages.value),
              if (ReaderOriginalPages.isSupported) ...[
                action(Icons.text_fields, 'readerTextTools'.tr, () => logic.openPageText(state.readPageInfo.currentImageIndex)),
                action(Icons.copy_all_outlined, 'readerCopyPages'.tr, _copyPages),
              ],
              if (readSetting.enableBottomMenu.isFalse)
                action(Icons.settings, 'readSetting'.tr, () => logic.openReadSetting(context)),
            ];
          },
        ),
      ),
    );
  }

  /// top menu
  Widget buildTopMenu(BuildContext context) {
    return GetBuilder<ReadPageLogic>(
      id: logic.topMenuId,
      builder: (_) {
        // Slide the whole app bar (leading/title/actions together) in from the
        // top instead of animating its height. Growing the height only animates
        // the middle/trailing slots; the leading is laid out at full toolbar
        // height and pops in place.
        final double menuHeight = UIConfig.appBarHeight + context.mediaQuery.padding.top;
        return AnimatedPositioned(
          duration: const Duration(milliseconds: 200),
          curve: Curves.ease,
          top: state.isMenuOpen ? 0 : -menuHeight,
          height: menuHeight,
          left: 0,
          right: 0,
          child: AppBar(
            backgroundColor: UIConfig.readPageMenuColor,
            title: Text(state.readPageInfo.galleryTitle, style: const TextStyle(color: UIConfig.readPageButtonColor)),
            leading: const BackButton(color: UIConfig.readPageButtonColor),
            actions: _compactMenus(context) ? [_readerActions(context)] : [
              if (GetPlatform.isMacOS)
                Obx(() {
                  if (!logic.isInSinglePageReadDirection) {
                    return const SizedBox.shrink();
                  }
                  final locked = logic.singlePageZoom.locked.value;
                  return IconButton(
                    tooltip: (locked ? 'unlockSinglePageZoom' : 'lockSinglePageZoom').tr,
                    isSelected: locked,
                    icon: const Icon(Icons.lock_open, color: UIConfig.readPageButtonColor),
                    selectedIcon: Icon(Icons.lock, color: UIConfig.readPageActiveButtonColor(context)),
                    onPressed: logic.singlePageZoom.toggleLock,
                  );
                }),
              if (_showResolutionProgress)
                TextButton(
                  child: GetBuilder<SuperResolutionService>(
                    id: '${SuperResolutionService.superResolutionId}::${state.readPageInfo.gid}',
                    builder: (_) => Text(
                      'AI' + logic.getSuperResolutionProgress(),
                      style: TextStyle(
                        fontSize: 18,
                        color: state.useSuperResolution ? UIConfig.readPageActiveButtonColor(context) : UIConfig.readPageButtonColor,
                      ),
                    ),
                  ),
                  onPressed: logic.handleTapSuperResolutionButton,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(56, 56),
                  ),
                ),
              Obx(() {
                if (!logic.isInDoubleColumnReadDirection) {
                  return const SizedBox();
                }
                return ElevatedButton(
                  child: Icon(
                    Icons.looks_one,
                    // ElevatedButton M3 default iconSize (18) shrinks a bare child Icon; pin size explicitly
                    size: 24,
                    color: state.displayFirstPageAlone ? UIConfig.readPageActiveButtonColor(context) : UIConfig.readPageButtonColor,
                  ),
                  onPressed: logic.toggleDisplayFirstPageAlone,
                  style: ElevatedButton.styleFrom(
                    elevation: 0,
                    padding: const EdgeInsets.all(0),
                    surfaceTintColor: Colors.transparent,
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    minimumSize: const Size(56, 56),
                  ),
                );
              }),
              GetBuilder<ReadPageLogic>(
                id: logic.autoModeId,
                builder: (_) => ElevatedButton(
                  child: Icon(Icons.schedule, size: 24, color: state.autoMode ? UIConfig.readPageActiveButtonColor(context) : UIConfig.readPageButtonColor),
                  onPressed: logic.toggleAutoMode,
                  style: ElevatedButton.styleFrom(
                    elevation: 0,
                    padding: const EdgeInsets.all(0),
                    surfaceTintColor: Colors.transparent,
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    minimumSize: const Size(56, 56),
                  ),
                ),
              ),
              if (MacosReaderSuperResolution.isSupported)
                Obx(() => IconButton(
                      tooltip: 'autoUpscaleReaderPages'.tr,
                      isSelected: readSetting.autoUpscaleReaderPages.value,
                      icon: const Icon(Icons.auto_awesome_outlined, color: UIConfig.readPageButtonColor),
                      selectedIcon: Icon(Icons.auto_awesome, color: UIConfig.readPageActiveButtonColor(context)),
                      onPressed: () => readSetting.saveAutoUpscaleReaderPages(!readSetting.autoUpscaleReaderPages.value),
                    )),
              if (readSetting.enableBottomMenu.isFalse)
                IconButton(
                  tooltip: 'readSetting'.tr,
                  icon: const Icon(Icons.settings, size: 24, color: UIConfig.readPageButtonColor),
                  onPressed: () => logic.openReadSetting(context),
                  constraints: const BoxConstraints.tightFor(width: 56, height: 56),
                ),
            ],
          ),
        );
      },
    );
  }

  /// bottom menu
  static const _bottomMenuDuration = Duration(milliseconds: 200);

  Widget buildBottomMenu(BuildContext context) {
    return GetBuilder<ReadPageLogic>(
      id: logic.bottomMenuId,
      builder: (_) => Obx(
        () => AnimatedPositioned(
          duration: _bottomMenuDuration,
          curve: Curves.ease,
          bottom: state.isMenuOpen
              ? 0
              : (readSetting.showThumbnails.isTrue ? -UIConfig.readPageBottomThumbnailsRegionHeight : 0) -
                  UIConfig.readPageBottomSliderHeight -
                  (readSetting.enableBottomMenu.isTrue ? UIConfig.readPageBottomActionHeight : 0) -
                  max(MediaQuery.of(context).viewPadding.bottom, UIConfig.readPageBottomSpacingHeight),
          left: 0,
          right: 0,
          child: ColoredBox(
            color: UIConfig.readPageMenuColor,

            /// menu background stays edge-to-edge, while its content avoids the left and right system insets,
            /// except in immersive mode, where the status bar is hidden and the menu takes the full width
            child: SafeArea(
              top: false,
              bottom: false,
              left: readSetting.enableImmersiveMode.isFalse,
              right: readSetting.enableImmersiveMode.isFalse,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (readSetting.showThumbnails.isTrue)
                    ReadPageThumbnails(
                      logic: logic,
                      thumbnailBuilder: state.readPageInfo.mode == ReadMode.online ? _buildThumbnailInOnlineMode : _buildThumbnailInLocalMode,
                    ),
                  _buildSlider(),
                  if (readSetting.enableBottomMenu.isTrue) _buildBottomAction(),
                  SizedBox(height: max(MediaQuery.of(context).viewPadding.bottom, UIConfig.readPageBottomSpacingHeight)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnailInOnlineMode(BuildContext context, int index) {
    return GetBuilder<ReadPageLogic>(
      id: '${logic.onlineImageId}::$index',
      builder: (_) {
        if (state.thumbnails[index] == null) {
          return GetBuilder<ReadPageLogic>(
            id: logic.previewStateId(index),
            initState: (_) => logic.beginPreview(index),
            builder: (_) {
              if (state.parseImageHrefsStates[index] == LoadingState.loading) {
                return ValueListenableBuilder(
                  valueListenable: state.thumbnailPositionsListener.itemPositions,
                  child: Center(child: UIConfig.loadingAnimation(context)),
                  builder: (_, items, child) => items.any((item) => item.index == index && item.itemTrailingEdge > 0 && item.itemLeadingEdge < 1)
                      ? child!
                      : const SizedBox.shrink(),
                );
              }
              final error = logic.previewError(index);
              if (error == null) {
                return const SizedBox.shrink();
              }
              return Center(
                child: IconButton(
                  tooltip: error,
                  onPressed: () => logic.beginPreview(index, retry: true),
                  icon: const Icon(Icons.refresh, color: Colors.white70),
                ),
              );
            },
          );
        }

        return LayoutBuilder(
          builder: (_, constraints) => OnlineReaderPreview(
            key: ObjectKey(state.thumbnails[index]),
            reader: logic,
            index: index,
            builder: (load) => EHThumbnail(
              thumbnail: state.thumbnails[index]!,
              onlineReaderLoad: load,
              containerHeight: constraints.maxHeight,
              containerWidth: constraints.maxWidth,
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        );
      },
    );
  }

  Widget _buildThumbnailInLocalMode(BuildContext context, int index) {
    return GetBuilder<GalleryDownloadService>(
      id: '${galleryDownloadService.downloadImageId}::${state.readPageInfo.gid}::$index',
      builder: (_) {
        if (state.images[index]?.downloadStatus != DownloadStatus.downloaded) {
          return Center(child: UIConfig.loadingAnimation(context));
        }
        final image = state.images[index]!;
        Widget preview(String? revision) => EHImage(
            galleryImage: image,
            containerHeight: UIConfig.readPageThumbnailHeight,
            containerWidth: UIConfig.readPageThumbnailWidth,
            borderRadius: BorderRadius.circular(8),
            maxBytes: 1024 * 50,
            disableAnimation: true,
            filePreviewRevision: revision,
            completedWidgetBuilder: revision == null ? null : (_filePreviews ??= ReaderFilePreviews()).remember,
            // Leave most of the slide for reading and decoding local files.
            filePreviewFadeDuration: _bottomMenuDuration ~/ 3,
          );
        if (!GetPlatform.isMacOS || state.readPageInfo.mode != ReadMode.local || image.path == null || advancedSetting.inNoImageMode.value) {
          return preview(null);
        }
        final path = DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(image.path!);
        return ReaderPreviewRevision(key: ValueKey(path), path: path, builder: preview);
      },
    );
  }

  Widget _buildProgressSlider() {
    final slider = Slider(
      min: 1,
      max: state.readPageInfo.pageCount.toDouble(),
      value: logic.sliderValue,
      thumbColor: UIConfig.readPageForeGroundColor,
      onChangeStart: UIConfig.isMacOS ? logic.startSlide : null,
      onChanged: logic.handleSlide,
      onChangeEnd: logic.handleSlideEnd,
    );
    return UIConfig.isMacOS ? Listener(onPointerCancel: (_) => logic.cancelSlide(), child: slider) : slider;
  }

  Widget _buildSlider() {
    final compact = _compactMenus(context);
    return GetBuilder<ReadPageLogic>(
      id: logic.sliderId,
      builder: (_) => SizedBox(
        height: UIConfig.readPageBottomSliderHeight,
        width: double.infinity,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(logic.isInRight2LeftDirection ? state.readPageInfo.pageCount.toString() : logic.sliderValue.toInt().toString())
                .marginOnly(left: compact ? 8 : 36, right: 4),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ExcludeFocus(
                    child: Material(
                      color: Colors.transparent,
                      child: RotatedBox(
                        quarterTurns: logic.isInRight2LeftDirection ? 2 : 0,
                        child: _buildProgressSlider(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Text(logic.isInRight2LeftDirection ? logic.sliderValue.toInt().toString() : state.readPageInfo.pageCount.toString())
                .marginOnly(right: compact ? 8 : ReaderOriginalPages.isSupported ? 4 : 36, left: 4),
            if (!compact && ReaderOriginalPages.isSupported)
              ExcludeFocus(
                excluding: !state.isMenuOpen,
                child: Shortcuts(
                  shortcuts: const {
                    SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                    SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
                  },
                  child: Material(
                    type: MaterialType.transparency,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: 'readerTextTools'.tr,
                        icon: const Icon(Icons.text_fields, color: UIConfig.readPageButtonColor),
                        onPressed: () => logic.openPageText(state.readPageInfo.currentImageIndex),
                      ),
                      IconButton(
                        tooltip: 'readerCopyPages'.tr,
                        icon: const Icon(Icons.copy_all_outlined, color: UIConfig.readPageButtonColor),
                        onPressed: _copyPages,
                      ),
                    ]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _copyPages() async {
    final pages = logic.originalPages;
    final info = state.readPageInfo;
    final result = await showDialog<ReaderPageCopyResult>(
      context: context,
      builder: (_) => ReaderCopyPagesDialog(pages: pages, pageCount: info.pageCount, initialIndex: info.currentImageIndex),
    );
    if (mounted && result != null) {
      final message = result.status == ReaderPageCopyStatus.copied
          ? 'readerCopyDone'.trParams({'count': '${result.copiedCount}'})
          : 'readerCopyCancelled'.tr;
      toast(message, isShort: false);
    }
  }

  Widget _buildBottomAction() {
    final ReadDirection effectiveDirection = logic.effectiveReadDirection;

    return SizedBox(
      height: UIConfig.readPageBottomActionHeight,
      width: double.infinity,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          Material(
            color: Colors.transparent,
            child: PopupMenuButton<ReadDirection>(
              initialValue: effectiveDirection,
              icon: const Icon(Icons.height, color: UIConfig.readPageButtonColor),
              itemBuilder: (_) => ReadDirection.values
                  .map(
                    (e) => PopupMenuItem<ReadDirection>(child: Text(e.name.tr), value: e),
                  )
                  .toList(),
              onSelected: (ReadDirection value) => logic.saveReadDirection(value),
            ),
          ),
          Material(
            color: Colors.transparent,
            child: PopupMenuButton<DeviceDirection>(
              initialValue: readSetting.deviceDirection.value,
              icon: const Icon(Icons.screen_rotation, color: UIConfig.readPageButtonColor),
              itemBuilder: (_) => DeviceDirection.values
                  .map(
                    (e) => PopupMenuItem<DeviceDirection>(child: Text(e.name.tr), value: e),
                  )
                  .toList(),
              onSelected: (DeviceDirection value) {
                readSetting.saveDeviceDirection(value);
                logic.onEffectiveSettingChanged();
              },
            ),
          ),
          Material(
            color: Colors.transparent,
            child: IconButton(
              tooltip: 'readSetting'.tr,
              icon: const Icon(Icons.settings, color: UIConfig.readPageButtonColor),
              onPressed: () => logic.openReadSetting(context),
            ),
          ),
        ],
      ),
    );
  }
}
