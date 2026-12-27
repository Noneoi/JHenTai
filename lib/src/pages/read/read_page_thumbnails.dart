import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../config/ui_config.dart';
import '../../model/read_page_info.dart';
import '../../service/page_bookmark_service.dart';
import '../../utils/toast_util.dart';
import '../../widget/eh_wheel_speed_controller_for_read_page.dart';
import 'read_page_logic.dart';
import 'read_page_state.dart';

/// The reader's thumbnail strip. Each item represents one source image, including in two-page layouts.
class ReadPageThumbnails extends StatefulWidget {
  const ReadPageThumbnails({super.key, required this.logic, required this.thumbnailBuilder});

  final ReadPageLogic logic;
  final IndexedWidgetBuilder thumbnailBuilder;

  @override
  State<ReadPageThumbnails> createState() => _ReadPageThumbnailsState();
}

class _ReadPageThumbnailsState extends State<ReadPageThumbnails> {
  ReadPageState get reader => widget.logic.state;

  late final int? gid = GetPlatform.isMacOS ? PageBookmarkService.galleryIdFor(reader.readPageInfo) : null;
  late Stream<List<int>> bookmarks = watchBookmarks();
  final Set<int> pendingWrites = {};
  final menuFocus = FocusNode(debugLabel: 'Page bookmarks');
  final _previewWindow = ValueNotifier<Set<int>>(const {});
  double _stripWidth = 0;

  Stream<List<int>> watchBookmarks() => pageBookmarkService.watchPages(gid!, pageCount: reader.readPageInfo.pageCount);

  @override
  void initState() {
    super.initState();
    reader.thumbnailPositionsListener.itemPositions.addListener(_updatePreviews);
  }

  void _updatePreviews() {
    if (!reader.isMenuOpen || !reader.thumbnailsScrollController.isAttached || widget.logic.isClosed) {
      return;
    }
    final position = reader.thumbnailsScrollOffsetController.position;
    final width = position.viewportDimension;
    final narrowed = width < _stripWidth;
    _stripWidth = width;
    final current = reader.readPageInfo.currentImageIndex;
    bool fullyVisible = false;
    // Give large local files one more cell of lead time during motion.
    // Keep online requests and the initial menu at one neighbor per edge.
    final movingFiles = reader.readPageInfo.mode != ReadMode.online && position.isScrollingNotifier.value;
    final indices = <int>{};
    for (final item in reader.thumbnailPositionsListener.itemPositions.value) {
      if (item.index == current && item.itemLeadingEdge >= 0 && item.itemTrailingEdge <= 1) {
        fullyVisible = true;
      }
      indices
        ..add(item.index - 1)
        ..add(item.index)
        ..add(item.index + 1);
      if (movingFiles) {
        indices
          ..add(item.index - 2)
          ..add(item.index + 2);
      }
    }
    // Shrinking a list clamped to the book's end can leave the previous
    // leading index in place and move the selected page out of the viewport.
    if (narrowed && !fullyVisible && _previewWindow.value.contains(current) && !widget.logic.isTouchingThumbnails) {
      widget.logic.alignThumbnails(current, _alignment(width));
      return;
    }
    _previewWindow.value = indices;
    widget.logic.onThumbnailLayout(position.pixels);
  }

  @override
  void dispose() {
    reader.thumbnailPositionsListener.itemPositions.removeListener(_updatePreviews);
    _previewWindow.dispose();
    widget.logic.resetThumbnailScroll();
    menuFocus.dispose();
    super.dispose();
  }

  Future<void> setBookmark(int index, {required bool add}) async {
    if (pendingWrites.contains(index)) {
      return;
    }
    setState(() => pendingWrites.add(index));
    try {
      if (add) {
        await pageBookmarkService.addPage(gid!, index, pageCount: reader.readPageInfo.pageCount);
      } else {
        await pageBookmarkService.removePage(gid!, index, pageCount: reader.readPageInfo.pageCount);
      }
    } catch (_) {
      if (mounted) {
        toast('pageBookmarkUpdateFailed'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => pendingWrites.remove(index));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep pending bookmark writes across menu toggles. Mount the list and
    // subscribe to bookmarks only while the strip is actually shown.
    if (!reader.isMenuOpen || !Visibility.of(context)) {
      widget.logic.resetThumbnailScroll();
      return const SizedBox.shrink();
    }
    return SizedBox(
      height: UIConfig.readPageBottomThumbnailsRegionHeight,
      width: double.infinity,
      child: gid == null
          ? buildList(null)
          : StreamBuilder<List<int>>(
              stream: bookmarks,
              builder: (context, snapshot) {
                final waiting = snapshot.connectionState == ConnectionState.waiting || snapshot.connectionState == ConnectionState.none;
                final pages = waiting ? null : snapshot.data;
                return Material(
                  type: MaterialType.transparency,
                  // Activate the focused control before the reader handles Space as its menu shortcut.
                  child: Shortcuts(
                    shortcuts: const {
                      SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                      SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
                    },
                    child: LayoutBuilder(
                      builder: (_, constraints) => Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: min(96, constraints.maxWidth / 4)),
                            child: buildBookmarkMenu(pages, hasError: !waiting && snapshot.hasError),
                          ),
                          Expanded(child: buildList(pages?.toSet())),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget buildBookmarkMenu(List<int>? pages, {required bool hasError}) {
    final title = 'pageBookmarks'.tr;
    final child = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(hasError ? Icons.refresh : Icons.bookmarks_outlined, size: 20, color: UIConfig.readPageButtonColor),
          const SizedBox(height: 4),
          Text(hasError ? 'reload'.tr : title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: UIConfig.readPageButtonColor)),
        ],
      ),
    );
    if (hasError) {
      return Tooltip(
        message: 'retryPageBookmarks'.tr,
        excludeFromSemantics: true,
        child: Semantics(
          container: true,
          button: true,
          label: 'retryPageBookmarks'.tr,
          child: InkWell(onTap: () => setState(() => bookmarks = watchBookmarks()), child: ExcludeSemantics(child: child)),
        ),
      );
    }
    return MenuAnchor(
      childFocusNode: menuFocus,
      consumeOutsideTap: true,
      menuChildren: [
        if (pages == null || pages.isEmpty)
          MenuItemButton(onPressed: null, child: Text('noPageBookmarks'.tr))
        else
          for (final index in pages)
            MenuItemButton(
              key: ValueKey(index),
              onPressed: () => widget.logic.jump2ImageIndex(index),
              child: Text(pageLabel(index)),
            ),
      ],
      builder: (_, controller, child) => Tooltip(
        message: title,
        excludeFromSemantics: true,
        child: TextButton(
          focusNode: menuFocus,
          onPressed: pages == null ? null : () => controller.isOpen ? controller.close() : controller.open(),
          style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: Size.zero),
          child: Semantics(expanded: controller.isOpen, child: child!),
        ),
      ),
      child: child,
    );
  }

  // Fill spare space at the end with preceding cells before the first paint.
  // A short book can only supply the cells before the selected original.
  double _alignment(double width) {
    if (width <= 0) {
      return 0;
    }
    const stride = ReadPageLogic.thumbnailStride;
    final info = reader.readPageInfo;
    final remaining = (info.pageCount - info.currentImageIndex) * stride - ReadPageLogic.thumbnailGap;
    return (width - remaining).clamp(0.0, info.currentImageIndex * stride) / width;
  }

  Widget buildList(Set<int>? pages) {
    final list = LayoutBuilder(
      builder: (context, constraints) => Obx(
        () => EHWheelSpeedControllerForReadPage(
          scrollOffsetController: reader.thumbnailsScrollOffsetController,
          child: ScrollablePositionedList.separated(
            scrollDirection: Axis.horizontal,
            reverse: widget.logic.isInRight2LeftDirection,
            physics: const ClampingScrollPhysics(),
            minCacheExtent: MediaQuery.sizeOf(context).width,
            initialScrollIndex: reader.readPageInfo.currentImageIndex,
            initialAlignment: _alignment(constraints.maxWidth),
            itemCount: reader.readPageInfo.pageCount,
            itemScrollController: reader.thumbnailsScrollController,
            itemPositionsListener: reader.thumbnailPositionsListener,
            scrollOffsetController: reader.thumbnailsScrollOffsetController,
            itemBuilder: (context, index) => GetBuilder<ReadPageLogic>(
              id: widget.logic.thumbnailNoId,
              builder: (_) => buildItem(context, index, pages),
            ),
            separatorBuilder: (_, __) => const SizedBox(width: ReadPageLogic.thumbnailGap),
          ),
        ),
      ),
    );
    return Listener(
      onPointerDown: widget.logic.startThumbnailInteraction,
      onPointerUp: widget.logic.endThumbnailInteraction,
      onPointerCancel: widget.logic.endThumbnailInteraction,
      onPointerPanZoomStart: widget.logic.startThumbnailInteraction,
      onPointerPanZoomEnd: widget.logic.endThumbnailInteraction,
      child: ScrollConfiguration(behavior: _ThumbnailScrollBehavior(widget.logic), child: list),
    );
  }

  String pageLabel(int index) => 'readerPageNumber'.trParams({'page': '${index + 1}'});

  Widget buildItem(BuildContext context, int index, Set<int>? pages) {
    final isCurrent = reader.readPageInfo.currentImageIndex == index;
    final image = SizedBox(
      height: UIConfig.readPageThumbnailHeight,
      width: UIConfig.readPageThumbnailWidth,
      child: _ThumbnailPreview(
        key: ValueKey(index),
        index: index,
        current: isCurrent,
        window: _previewWindow,
        builder: widget.thumbnailBuilder,
      ),
    );
    void jump() => widget.logic.jump2ImageIndex(index);
    final pageNumber = Container(
      constraints: const BoxConstraints(minWidth: 24),
      padding: gid == null ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: isCurrent ? UIConfig.readPageBottomCurrentImageHighlightBackgroundColor(context) : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
      ),
      alignment: Alignment.center,
      child: Text(
        '${index + 1}',
        style: TextStyle(
          fontSize: gid == null ? 9 : 11,
          color: isCurrent ? UIConfig.readPageBottomCurrentImageHighlightForegroundColor(context) : UIConfig.readPageForeGroundColor,
        ),
      ),
    );
    return SizedBox(
      width: UIConfig.readPageThumbnailWidth,
      child: Column(
        children: [
          const SizedBox(height: 6),
          if (gid == null)
            GestureDetector(behavior: HitTestBehavior.opaque, onTap: jump, child: image)
          else
            Semantics(
              container: true,
              button: true,
              selected: isCurrent,
              label: pageLabel(index),
              child: InkWell(onTap: jump, child: ExcludeSemantics(child: image)),
            ),
          const SizedBox(height: 4),
          if (gid == null)
            Center(child: SizedBox(width: 24, child: pageNumber))
          else
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(child: ExcludeSemantics(child: FittedBox(fit: BoxFit.scaleDown, child: pageNumber))),
                  buildBookmarkToggle(index, pages),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget buildBookmarkToggle(int index, Set<int>? pages) {
    final saved = pages?.contains(index) ?? false;
    final action = (saved ? 'removePageBookmark' : 'bookmarkPage').trParams({'page': '${index + 1}'});
    return SizedBox(
      width: 32,
      height: 26,
      child: Tooltip(
        message: action,
        excludeFromSemantics: true,
        child: IconButton(
          isSelected: saved,
          icon: Icon(saved ? Icons.bookmark : Icons.bookmark_border, semanticLabel: action),
          color: saved ? Colors.amber.shade300 : Colors.white70,
          disabledColor: Colors.white38,
          iconSize: 18,
          padding: EdgeInsets.zero,
          onPressed: pages == null || pendingWrites.contains(index) ? null : () => setBookmark(index, add: !saved),
        ),
      ),
    );
  }
}

/// The list lays out two extra screens on each side for animated jumps.
/// Request the current preview immediately and other images as they approach
/// the viewport. Keep loaded previews for the lifetime of the list item.
class _ThumbnailPreview extends StatefulWidget {
  const _ThumbnailPreview({super.key, required this.index, required this.current, required this.window, required this.builder});

  final int index;
  final bool current;
  final ValueNotifier<Set<int>> window;
  final IndexedWidgetBuilder builder;

  @override
  State<_ThumbnailPreview> createState() => _ThumbnailPreviewState();
}

class _ThumbnailPreviewState extends State<_ThumbnailPreview> {
  late bool requested = widget.current;

  @override
  void initState() {
    super.initState();
    if (!requested) {
      widget.window.addListener(checkPosition);
    }
  }

  @override
  void didUpdateWidget(_ThumbnailPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!requested && widget.current) {
      widget.window.removeListener(checkPosition);
      requested = true;
    }
  }

  void checkPosition() {
    if (widget.window.value.contains(widget.index)) {
      widget.window.removeListener(checkPosition);
      setState(() => requested = true);
    }
  }

  @override
  void dispose() {
    widget.window.removeListener(checkPosition);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => requested ? widget.builder(context, widget.index) : const SizedBox.shrink();
}

class _ThumbnailScrollBehavior extends MaterialScrollBehavior {
  const _ThumbnailScrollBehavior(this.logic);

  final ReadPageLogic logic;

  @override
  Set<PointerDeviceKind> get dragDevices => UIConfig.scrollBehaviourWithoutScrollBarWithMouse.dragDevices;

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    // Scope this to the two scrollables of this strip. A scrollable nested
    // inside an item must keep its own gesture handling.
    ScrollablePositionedList? list;
    FadeTransition? transition;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is ScrollablePositionedList) {
        list = widget;
        return false;
      }
      if (widget is FadeTransition) {
        transition ??= widget;
      }
      return widget is! Scrollable;
    });
    final strip = list;
    final opacity = transition?.opacity;
    final controller = details.controller;
    if (strip == null || strip.itemScrollController != logic.state.thumbnailsScrollController || opacity == null || controller == null || !controller.hasClients) {
      return child;
    }
    final position = controller.position;
    logic.registerThumbnailList(position, strip);

    bool acceptsInput() => controller.hasClients && controller.position == position && logic.acceptsThumbnailInput(position, opacity.value);

    return _ThumbnailHitTest(
      acceptsInput: acceptsInput,
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent && event.scrollDelta != Offset.zero && acceptsInput()) {
            logic.takeOverThumbnails(position);
          }
        },
        onPointerPanZoomStart: (_) {
          if (acceptsInput()) {
            logic.takeOverThumbnails(position);
          }
        },
        child: child,
      ),
    );
  }
}

// FadeTransition still hit-tests an invisible list. Use the same halfway
// handoff as the list's pointer-down cancellation, without rebuilding on ticks.
class _ThumbnailHitTest extends SingleChildRenderObjectWidget {
  const _ThumbnailHitTest({required this.acceptsInput, required super.child});

  final bool Function() acceptsInput;

  @override
  _RenderThumbnailHitTest createRenderObject(BuildContext context) => _RenderThumbnailHitTest(acceptsInput);

  @override
  void updateRenderObject(BuildContext context, _RenderThumbnailHitTest renderObject) => renderObject.acceptsInput = acceptsInput;
}

class _RenderThumbnailHitTest extends RenderProxyBox {
  _RenderThumbnailHitTest(this.acceptsInput);

  bool Function() acceptsInput;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => acceptsInput() && super.hitTest(result, position: position);
}
