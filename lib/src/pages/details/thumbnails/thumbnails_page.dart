import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:get/get.dart';

import '../../../config/ui_config.dart';
import '../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../model/thumbnail_group.dart';
import '../../../service/gallery_download/gallery_download_service.dart';
import '../../../setting/style_setting.dart';
import '../../../widget/eh_image.dart';
import '../../../widget/eh_thumbnail.dart';
import '../../../widget/eh_wheel_speed_controller.dart';
import '../../../widget/loading_state_indicator.dart';
import '../details_page_logic.dart';
import 'thumbnail_group_grid.dart';
import 'thumbnails_page_logic.dart';
import 'thumbnails_page_state.dart';

class ThumbnailsPage extends StatefulWidget {
  const ThumbnailsPage({super.key});

  @override
  State<ThumbnailsPage> createState() => _ThumbnailsPageState();
}

class _ThumbnailsPageState extends State<ThumbnailsPage> {
  ThumbnailsPageLogic? _logic;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_logic != null) {
      return;
    }
    final owner = DetailsPageLogic.current;
    final gallery = owner?.state.galleryDetails;
    final index = ModalRoute.of(context)?.settings.arguments;
    if (owner != null && owner.canAccess && gallery != null && index is int) {
      _logic = ThumbnailsPageLogic(owner, gallery, index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final logic = _logic;
    if (logic == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: Text('getGalleryDetailFailed'.tr)));
    }
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          logic.cancelRequests();
        }
      },
      child: _ThumbnailsView(logic),
    );
  }

  @override
  void dispose() {
    _logic?.onDelete();
    super.dispose();
  }
}

class _ThumbnailsView extends StatelessWidget with Scroll2TopPageMixin {
  final ThumbnailsPageLogic logic;
  static const _origin = ValueKey('thumbnail group origin');

  const _ThumbnailsView(this.logic);

  ThumbnailsPageState get state => logic.state;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<ThumbnailsPageLogic>(
      init: logic,
      global: false,
      autoRemove: false,
      builder: (_) => Scaffold(
        backgroundColor: UIConfig.backGroundColor(context),
        appBar: AppBar(
          title: Text(logic.detailsPageLogic.mainTitleText, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          actions: [
            if (state.hasPrevious) _previousButton(state.groups.first.index - 1),
            IconButton(
              tooltip: 'jumpPageTo'.tr,
              icon: const Icon(Icons.send, size: 21),
              onPressed: state.pageCount > 0 ? () => logic.handleTapJumpButton(_firstVisibleGroup()) : null,
            ),
          ],
          forceMaterialTransparency: true,
        ),
        body: buildBody(),
        floatingActionButton: buildFloatingActionButton(),
      ),
    );
  }

  int _firstVisibleGroup() {
    for (final group in state.groups) {
      final section = logic.sectionKey(group).currentContext?.findRenderObject();
      if (section is RenderSliver && section.geometry?.visible == true) {
        return group.index;
      }
    }
    return state.initialPageIndex;
  }

  Widget _previousButton(int index) {
    final failed = state.previousState == LoadingState.error;
    final button = TextButton.icon(
      onPressed: state.previousState == LoadingState.loading ? null : () => logic.loadPreviousThumbnails(index),
      icon: state.previousState == LoadingState.loading
          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(failed ? Icons.refresh : Icons.expand_less),
      label: Text('previousThumbnailGroup'.tr),
    );
    return failed ? Tooltip(message: "${'failToGetThumbnails'.tr} · ${'reload'.tr}", child: button) : button;
  }

  Widget buildBody() {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) {
          return false;
        }
        if (notification is UserScrollNotification) {
          return logic.onUserScroll(notification);
        }
        if (notification is ScrollUpdateNotification && (notification.scrollDelta ?? 0) > 0 && notification.metrics.extentAfter < 180) {
          logic.appendAfterScroll();
        }
        return false;
      },
      child: EHWheelSpeedController(
        controller: state.scrollController,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Obx(() {
            final columns = styleSetting.crossAxisCountInDetailPage.value;
            final waterfall = styleSetting.isInWaterFlowListMode;
            final nextIndex = state.nextIndex;
            Widget section(ThumbnailGroup group) => SliverMainAxisGroup(
                  key: logic.sectionKey(group),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Row(children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          child: Text('${group.images.first.imageIndex + 1}–${group.images.last.imageIndex + 1}'),
                        ),
                        const Expanded(child: Divider()),
                      ]),
                    ),
                    ThumbnailGroupGrid(
                        group: group, columns: columns, waterfall: waterfall, itemBuilder: (context, image) => _buildTile(context, group, image)),
                  ],
                );
            return CustomScrollView(
              controller: state.scrollController,
              scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
              center: _origin,
              slivers: [
                for (final group in state.groups)
                  if (group.index < state.initialPageIndex && group.images.isNotEmpty) section(group),
                const SliverToBoxAdapter(key: _origin, child: SizedBox.shrink()),
                for (final group in state.groups)
                  if (group.index >= state.initialPageIndex && group.images.isNotEmpty) section(group),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 40),
                    child: LoadingStateIndicator(
                      loadingState: state.nextState,
                      idleWidgetBuilder: () => TextButton.icon(
                        onPressed: () => logic.loadMoreThumbnails(nextIndex),
                        icon: const Icon(Icons.expand_more),
                        label: Text('nextThumbnailGroup'.tr),
                      ),
                      errorWidgetBuilder: () => TextButton.icon(
                        onPressed: () => logic.loadMoreThumbnails(nextIndex),
                        icon: const Icon(Icons.refresh),
                        label: Text("${'failToGetThumbnails'.tr} · ${'reload'.tr}"),
                      ),
                    ),
                  ),
                ),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _buildTile(BuildContext context, ThumbnailGroup group, NumberedThumbnail image) {
    final downloaded = galleryDownloadService.galleryDownloadInfos[logic.gallery.galleryUrl.gid]?.images?.elementAtOrNull(image.imageIndex);
    return InkWell(
      key: ValueKey(image.imageIndex),
      onTap: () => logic.openImage(image.imageIndex, group),
      child: Column(
        children: [
          Expanded(
              child: LayoutBuilder(
            builder: (_, constraints) => downloaded?.downloadStatus == DownloadStatus.downloaded
                ? EHImage(
                    galleryImage: downloaded!,
                    containerHeight: constraints.maxHeight,
                    containerWidth: constraints.maxWidth,
                    borderRadius: BorderRadius.circular(8),
                    maxBytes: 128 * 1024,
                  )
                : EHThumbnail(
                    thumbnail: image.thumbnail,
                    containerHeight: constraints.maxHeight,
                    containerWidth: constraints.maxWidth,
                    borderRadius: BorderRadius.circular(8),
                  ),
          )),
          const SizedBox(height: 3),
          Text('${image.imageIndex + 1}', maxLines: 1, style: TextStyle(color: UIConfig.detailsPageThumbnailIndexColor(context))),
        ],
      ),
    );
  }
}
