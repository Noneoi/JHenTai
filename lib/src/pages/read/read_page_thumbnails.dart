import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../config/ui_config.dart';
import '../../extension/widget_extension.dart';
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

  Stream<List<int>> watchBookmarks() => pageBookmarkService.watchPages(gid!, pageCount: reader.readPageInfo.pageCount);

  @override
  void dispose() {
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
    return SizedBox(
      height: UIConfig.readPageBottomThumbnailsRegionHeight,
      width: double.infinity,
      child: gid == null
          ? buildList(null)
          : StreamBuilder<List<int>>(
              stream: Visibility.of(context) ? bookmarks : null,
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
                    child: Row(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: min(96, MediaQuery.sizeOf(context).width / 4)),
                          child: buildBookmarkMenu(pages, hasError: !waiting && snapshot.hasError),
                        ),
                        Expanded(child: buildList(pages?.toSet())),
                      ],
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

  Widget buildList(Set<int>? pages) {
    return Obx(
      () => EHWheelSpeedControllerForReadPage(
        scrollOffsetController: reader.thumbnailsScrollOffsetController,
        stopScrollWhenCtrlPressed: false,
        child: ScrollablePositionedList.separated(
          scrollDirection: Axis.horizontal,
          reverse: widget.logic.isInRight2LeftDirection,
          physics: const ClampingScrollPhysics(),
          minCacheExtent: MediaQuery.sizeOf(context).width,
          initialScrollIndex: reader.readPageInfo.initialIndex,
          itemCount: reader.readPageInfo.pageCount,
          itemScrollController: reader.thumbnailsScrollController,
          itemPositionsListener: reader.thumbnailPositionsListener,
          scrollOffsetController: reader.thumbnailsScrollOffsetController,
          itemBuilder: (context, index) => GetBuilder<ReadPageLogic>(
            id: widget.logic.thumbnailNoId,
            builder: (_) => buildItem(context, index, pages),
          ),
          separatorBuilder: (_, __) => const SizedBox(width: 6),
        ),
      ).enableMouseDrag(withScrollBar: false),
    );
  }

  String pageLabel(int index) => 'readerPageNumber'.trParams({'page': '${index + 1}'});

  Widget buildItem(BuildContext context, int index, Set<int>? pages) {
    final isCurrent = reader.readPageInfo.currentImageIndex == index;
    final image = SizedBox(
      height: UIConfig.readPageThumbnailHeight,
      width: UIConfig.readPageThumbnailWidth,
      child: widget.thumbnailBuilder(context, index),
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
