import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_mixin.dart';
import 'package:jhentai/src/service/super_resolution_service.dart' as srs;
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/grouped_list.dart';
import '../../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../../model/gallery_image.dart';
import '../../../../routes/routes.dart';
import '../../../../service/gallery_download/gallery_download_service.dart';
import '../../../../service/super_resolution_service.dart';
import '../../../../setting/performance_setting.dart';
import '../../../../utils/date_util.dart';
import '../../../../utils/route_util.dart';
import '../../../../widget/eh_gallery_category_tag.dart';
import '../../../../widget/eh_image.dart';
import '../../../details/details_page_logic.dart';
import '../../../layout/mobile_v2/notification/tap_menu_button_notification.dart';
import '../../download_base_page.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import '../../mixin/gallery/gallery_download_controls.dart';
import '../../mixin/gallery/gallery_download_page_logic_mixin.dart';
import '../../mixin/gallery/gallery_download_page_state_mixin.dart';
import '../../mixin/gallery/gallery_download_selection.dart';
import 'gallery_list_download_page_logic.dart';
import 'gallery_list_download_page_state.dart';

class GalleryListDownloadPage extends StatelessWidget with Scroll2TopPageMixin, MultiSelectDownloadPageMixin, GalleryDownloadPageMixin {
  GalleryListDownloadPage({Key? key, this.onBodyReady}) : super(key: key);

  final VoidCallback? onBodyReady;

  // Bound the extra card shells constructed while filtering a mostly collapsed library.
  static const int _maxPreparedHiddenRows = 32;

  final GalleryListDownloadPageLogic logic = Get.put<GalleryListDownloadPageLogic>(GalleryListDownloadPageLogic(), permanent: true);
  final GalleryListDownloadPageState state = Get.find<GalleryListDownloadPageLogic>().state;

  @override
  MultiSelectDownloadPageLogicMixin get multiSelectDownloadPageLogic => logic;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => state;

  @override
  GalleryDownloadPageLogicMixin get galleryDownloadPageLogic => logic;

  @override
  GalleryDownloadPageStateMixin get galleryDownloadPageState => state;

  @override
  Widget build(BuildContext context) {
    return withGallerySelectionShortcuts(
      Scaffold(
        appBar: buildAppBar(context),
        body: buildBody(context),
        floatingActionButton: buildFloatingActionButton(),
        bottomNavigationBar: buildGalleryBottomBar(
          openGroups: () => logic.downloadService.allGroups.where(state.displayGroups.contains).toList(),
          onGroupChanged: logic.setBatchGroup,
        ),
      ),
    );
  }

  AppBar buildAppBar(BuildContext context) {
    return AppBar(
      centerTitle: true,
      leading: styleSetting.isInV2Layout
          ? IconButton(
              icon: isRouteAtTop(Routes.download) ? const Icon(Icons.arrow_back) : const Icon(Icons.menu, size: 20),
              onPressed: () {
                if (isRouteAtTop(Routes.download)) {
                  backRoute(currentRoute: Routes.download);
                } else {
                  TapMenuButtonNotification().dispatch(context);
                }
              },
            )
          : null,
      titleSpacing: 0,
      title: const DownloadPageSegmentControl(galleryType: DownloadPageGalleryType.download),
      actions: [
        PopupMenuButton(
          itemBuilder: (context) {
            return [
              PopupMenuItem(
                value: 0,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.grid_view),
                    const SizedBox(width: 12),
                    Flexible(child: Text('switch2GridMode'.tr)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 1,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.done_all),
                    const SizedBox(width: 12),
                    Flexible(child: Text('multiSelect'.tr)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 2,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.play_arrow),
                    const SizedBox(width: 12),
                    Flexible(child: Text((usesMacosDownloadSelection ? 'resumeAllDownloadGroups' : 'resumeAllTasks').tr)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 3,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.pause),
                    const SizedBox(width: 12),
                    Flexible(child: Text((usesMacosDownloadSelection ? 'pauseAllDownloadGroups' : 'pauseAllTasks').tr)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 4,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.search),
                    const SizedBox(width: 12),
                    Flexible(child: Text('search'.tr)),
                  ],
                ),
              ),
            ];
          },
          onSelected: (value) {
            if (value == 0) {
              DownloadPageBodyTypeChangeNotification(bodyType: DownloadPageBodyType.grid).dispatch(context);
            }
            if (value == 1) {
              logic.enterSelectMode();
            }
            if (value == 2) {
              logic.downloadService.resumeAllDownloadGallery();
            }
            if (value == 3) {
              logic.downloadService.pauseAllDownloadGallery();
            }
            if (value == 4) {
              toRoute(Routes.downloadSearch);
            }
          },
        ),
      ],
    );
  }

  Widget buildBody(BuildContext context) {
    return GetBuilder<GalleryDownloadService>(
      id: logic.downloadService.galleryCountChangedId,
      builder: (_) => GetBuilder<GalleryListDownloadPageLogic>(
        id: logic.bodyId,
        builder: (_) => NotificationListener<UserScrollNotification>(
          onNotification: logic.onUserScroll,
          child: FutureBuilder(
            future: state.displayGroupsCompleter.future,
            builder: (_, __) {
              if (!state.displayGroupsCompleter.isCompleted) {
                return const Center();
              }
              onBodyReady?.call();
              final galleries = usesMacosDownloadSelection ? logic.filteredGalleries : logic.downloadService.galleries;
              final animationLimit = performanceSetting.maxGalleryNum4Animation.value;
              final counts = <String, int>{};
              if (usesMacosDownloadSelection) {
                for (final gallery in galleries) {
                  counts[gallery.group] = (counts[gallery.group] ?? 0) + 1;
                }
              }
              final hiddenAnimatedRows = counts.entries
                  .where((group) => !state.displayGroups.contains(group.key) && group.value <= animationLimit)
                  .fold<int>(0, (total, group) => total + group.value);
              final list = GroupedList<String, GalleryDownloadInfo>(
                maxGalleryNum4Animation: animationLimit,
                scrollController: state.scrollController,
                controller: state.groupedListController,
                groups: Map.fromEntries(logic.downloadService.allGroups.map((e) => MapEntry(e, state.displayGroups.contains(e)))),
                elements: galleries,
                elementGroup: (gallery) => gallery.group,
                groupBuilder: (context, groupName, isOpen) {
                  final count = usesMacosDownloadSelection ? counts[groupName] ?? 0 : logic.downloadService.galleriesWithGroup(groupName).length;
                  return _groupBuilder(context, groupName, isOpen, count).marginAll(5);
                },
                elementBuilder: (context, group, gallery, isOpen) => usesMacosDownloadSelection
                    ? _MacGalleryListItem(page: this, gallery: gallery, isOpen: isOpen, prepareCard: hiddenAnimatedRows <= _maxPreparedHiddenRows)
                    : _itemBuilder(context, gallery),
                groupUniqueKey: (group) => group,
                elementUniqueKey: (gallery) => gallery.gid.toString(),
              );
              if (!usesMacosDownloadSelection) {
                return list;
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [GalleryDownloadFilterBar(logic: logic, empty: galleries.isEmpty), Expanded(child: list)],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _groupBuilder(BuildContext context, String groupName, bool isOpen, int count) {
    void toggle() => logic.toggleDisplayGroups(groupName);
    final header = GestureDetector(
      onTap: toggle,
      onLongPress: () => logic.handleLongPressGroup(groupName),
      onSecondaryTap: () => logic.handleLongPressGroup(groupName),
      child: Container(
        height: UIConfig.groupListHeight,
        decoration: BoxDecoration(
          color: UIConfig.groupListColor(context),
          boxShadow: [if (!Get.isDarkMode) UIConfig.groupListShadow(context)],
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          children: [
            const SizedBox(width: UIConfig.downloadPageGroupHeaderWidth, child: Center(child: Icon(Icons.folder_open))),
            Expanded(child: Text('$groupName($count)', maxLines: 1, overflow: TextOverflow.ellipsis)),
            GroupOpenIndicator(isOpen: isOpen).marginOnly(right: 8),
          ],
        ),
      ),
    );
    return usesMacosDownloadSelection ? GalleryDownloadFocusTarget(onActivate: toggle, child: header) : header;
  }

  Widget _itemBuilder(BuildContext context, GalleryDownloadInfo gallery, {Widget? cover, bool showDetails = true, bool enableSlide = true}) {
    return Slidable(
      key: Key(gallery.gid.toString()),
      enabled: enableSlide,
      endActionPane: showDetails ? _buildEndActionPane(context, gallery) : null,
      child: GestureDetector(
        onSecondaryTapDown: (details) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: details.globalPosition),
        onLongPressStart: (details) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: details.globalPosition),
        child: _buildCard(context, gallery, cover, showDetails).marginAll(5),
      ),
    );
  }

  ActionPane _buildEndActionPane(BuildContext context, GalleryDownloadInfo gallery) {
    return ActionPane(
      motion: const DrawerMotion(),
      extentRatio: 0.4,
      children: [
        SlidableAction(
          icon: Icons.bookmark,
          backgroundColor: UIConfig.downloadPageActionBackGroundColor(context),
          onPressed: (_) => logic.handleChangeGroup(gallery),
        ),
        SlidableAction(
          icon: Icons.sort,
          backgroundColor: UIConfig.downloadPageActionBackGroundColor(context),
          onPressed: (BuildContext context) => logic.showPrioritySheet(gallery, context),
        ),
        SlidableAction(
          icon: Icons.delete,
          foregroundColor: UIConfig.alertColor(context),
          backgroundColor: UIConfig.downloadPageActionBackGroundColor(context),
          onPressed: (BuildContext context) => logic.handleRemoveItem(gallery, true, context),
        )
      ],
    );
  }

  Widget _buildCard(BuildContext context, GalleryDownloadInfo gallery, Widget? cover, bool showDetails) {
    final textScale = usesMacosDownloadSelection ? MediaQuery.textScalerOf(context).scale(UIConfig.downloadPageCardTitleSize) / UIConfig.downloadPageCardTitleSize : 1.0;
    return GetBuilder<GalleryListDownloadPageLogic>(
      id: '${logic.itemCardId}::${gallery.gid}',
      builder: (_) => Container(
        height: UIConfig.downloadPageCardHeight * textScale.clamp(1.0, double.infinity),
        decoration: state.selectedGids.contains(gallery.gid)
            ? BoxDecoration(
                color: UIConfig.downloadPageCardSelectedColor(context),
                borderRadius: BorderRadius.circular(UIConfig.downloadPageCardBorderRadius),
              )
            : null,
        child: Row(
          children: [
            cover ?? _buildCover(context, gallery),
            if (showDetails) _buildInfo(context, gallery),
          ],
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context, GalleryDownloadInfo gallery, {Key? key, bool showLoading = true}) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (usesMacosDownloadSelection && state.inMultiSelectMode) {
          logic.handleTapItem(gallery);
          return;
        }
        toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: GalleryUrl.parse(gallery.galleryUrl)));
      },
      child: GetBuilder<GalleryDownloadService>(
        id: '${logic.downloadService.downloadImageUrlId}::${gallery.gid}::0',
        builder: (_) {
          GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;

          // Closed rows still listen for the first downloaded image so it can load before expansion.
          if (image?.downloadStatus != DownloadStatus.downloaded) {
            if (!showLoading) {
              return const SizedBox.shrink();
            }
            return SizedBox(
              width: UIConfig.downloadPageCoverWidth,
              height: UIConfig.downloadPageCoverHeight,
              child: Center(child: UIConfig.loadingAnimation(context)),
            );
          }

          return EHImage(
            galleryImage: image!,
            containerWidth: UIConfig.downloadPageCoverWidth,
            containerHeight: UIConfig.downloadPageCoverHeight,
            borderRadius: BorderRadius.circular(UIConfig.downloadPageCardBorderRadius),
            fit: BoxFit.fitWidth,
            maxBytes: 2 * 1024 * 1024,
          );
        },
      ),
    );
  }

  Widget _buildInfo(BuildContext context, GalleryDownloadInfo gallery) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => logic.handleTapItem(gallery),
        child: Stack(
          children: [
            Container(
              padding: const EdgeInsets.only(left: 6, right: 10, bottom: 6, top: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildInfoHeader(context, gallery),
                  const Expanded(child: SizedBox()),
                  _buildInfoCenter(context, gallery),
                  const Expanded(child: SizedBox()),
                  _buildInfoFooter(context, gallery),
                ],
              ),
            ),
            if (state.selectedGids.contains(gallery.gid)) const Positioned(child: Center(child: Icon(Icons.check_circle))),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoHeader(BuildContext context, GalleryDownloadInfo gallery) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          gallery.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: UIConfig.downloadPageCardTitleSize, height: 1.2),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (gallery.uploader != null)
              Flexible(
                child: Text(
                  gallery.uploader!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
                ),
              ),
            Flexible(
              child: Text(
                preferenceSetting.showUtcTime.isTrue ? gallery.publishTime : DateUtil.transformUtc2LocalTimeString(gallery.publishTime),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
              ),
            ),
          ],
        ).marginOnly(top: 5),
      ],
    );
  }

  Widget _buildInfoCenter(BuildContext context, GalleryDownloadInfo gallery) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        EHGalleryCategoryTag(category: gallery.category),
        const Expanded(child: SizedBox()),
        _buildIsOriginal(context, gallery),
        _buildSuperResolutionLabel(context, gallery),
        _buildPriority(context, gallery),
        _buildButton(context, gallery),
      ],
    );
  }

  Widget _buildIsOriginal(BuildContext context, GalleryDownloadInfo gallery) {
    bool isOriginal = gallery.downloadOriginalImage;
    if (!isOriginal) {
      return const SizedBox();
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 6),
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: UIConfig.resumePauseButtonColor(context)),
      ),
      child: Text(
        'original'.tr,
        style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold, fontSize: 9),
      ),
    );
  }

  Widget _buildSuperResolutionLabel(BuildContext context, GalleryDownloadInfo gallery) {
    return GetBuilder<srs.SuperResolutionService>(
      id: '${srs.SuperResolutionService.superResolutionId}::${gallery.gid}',
      builder: (_) {
        srs.SuperResolutionInfo? superResolutionInfo = superResolutionService.get(gallery.gid, srs.SuperResolutionType.gallery);

        if (superResolutionInfo == null) {
          return const SizedBox();
        }

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 6),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: superResolutionInfo.status == srs.SuperResolutionStatus.success ? null : BorderRadius.circular(4),
            border: Border.all(color: UIConfig.resumePauseButtonColor(context)),
            shape: superResolutionInfo.status == srs.SuperResolutionStatus.success ? BoxShape.circle : BoxShape.rectangle,
          ),
          child: Text(
            superResolutionInfo.status == srs.SuperResolutionStatus.paused
                ? 'AI'
                : superResolutionInfo.status == srs.SuperResolutionStatus.success
                    ? 'AI'
                    : 'AI(${superResolutionInfo.imageStatuses.fold<int>(0, (previousValue, element) => previousValue + (element == srs.SuperResolutionStatus.success ? 1 : 0))}/${superResolutionInfo.imageStatuses.length})',
            style: TextStyle(
              fontSize: 9,
              color: UIConfig.resumePauseButtonColor(context),
              decoration: superResolutionInfo.status == srs.SuperResolutionStatus.paused ? TextDecoration.lineThrough : null,
            ),
          ),
        );
      },
    );
  }

  Widget _buildPriority(BuildContext context, GalleryDownloadInfo gallery) {
    int? priority = logic.downloadService.galleryDownloadInfos[gallery.gid]?.priority;
    if (priority == null) {
      return const SizedBox();
    }

    switch (priority) {
      case 1:
        return Text('①', style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold)).marginSymmetric(horizontal: 6);
      case 2:
        return Text('②', style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold)).marginSymmetric(horizontal: 6);
      case 3:
        return Text('③', style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold)).marginSymmetric(horizontal: 6);
      case GalleryDownloadService.defaultDownloadGalleryPriority:
        return const SizedBox();
      case 5:
        return Text('⑤', style: TextStyle(color: UIConfig.resumePauseButtonColor(context), fontWeight: FontWeight.bold)).marginSymmetric(horizontal: 6);
      default:
        return const SizedBox();
    }
  }

  Widget _buildButton(BuildContext context, GalleryDownloadInfo gallery) {
    return GetBuilder<GalleryDownloadService>(
      id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
      filter: (service) => service.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus ?? DownloadStatus.none,
      builder: (_) {
        DownloadStatus downloadStatus = logic.downloadService.galleryDownloadInfos[gallery.gid]!.downloadProgress.downloadStatus;
        if (!state.inMultiSelectMode && logic.canCheckPageFiles(gallery)) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.done, size: 26, color: UIConfig.resumePauseButtonColor(context), semanticLabel: 'downloaded'.tr),
              buildGalleryMenuButton(gallery),
            ],
          );
        }
        if (usesMacosDownloadSelection && downloadStatus != DownloadStatus.downloaded) {
          return GalleryTransferButton(gallery: gallery, service: logic.downloadService, grid: false, interactive: !state.inMultiSelectMode);
        }
        return GestureDetector(
          onTap: () {
            if (usesMacosDownloadSelection && state.inMultiSelectMode) {
              logic.handleTapItem(gallery);
              return;
            }
            downloadStatus == DownloadStatus.paused
                ? logic.downloadService.resumeDownloadGallery(gallery)
                : logic.downloadService.pauseDownloadGallery(gallery);
          },
          child: Icon(
            downloadStatus == DownloadStatus.paused
                ? Icons.play_arrow
                : downloadStatus == DownloadStatus.downloading
                    ? Icons.pause
                    : Icons.done,
            size: 26,
            color: UIConfig.resumePauseButtonColor(context),
            semanticLabel: downloadStatus == DownloadStatus.downloaded ? 'downloaded'.tr : null,
          ),
        );
      },
    );
  }

  Widget _buildInfoFooter(BuildContext context, GalleryDownloadInfo gallery) {
    return GetBuilder<GalleryDownloadService>(
      id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
      builder: (_) {
        GalleryDownloadProgress downloadProgress = logic.downloadService.galleryDownloadInfos[gallery.gid]!.downloadProgress;
        if (usesMacosDownloadSelection && downloadProgress.downloadStatus == DownloadStatus.downloaded) {
          final pageIndex = logic.galleryReadProgress(gallery)?.pageIndex;
          if (pageIndex == null) {
            return const SizedBox.shrink();
          }
          return Align(
            alignment: AlignmentDirectional.centerEnd,
            child: GalleryLastReadPage(pageIndex: pageIndex, pageCount: gallery.pageCount, color: UIConfig.downloadPageCardTextColor(context)),
          );
        }
        return Column(
          children: [
            Row(
              children: [
                if (usesMacosDownloadSelection)
                  Expanded(
                    child: GalleryDownloadActivityLabel(
                      service: logic.downloadService,
                      gid: gallery.gid,
                      style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
                    ),
                  )
                else if (downloadProgress.downloadStatus == DownloadStatus.downloading)
                  GetBuilder<GalleryDownloadService>(
                    id: '${logic.downloadService.galleryDownloadSpeedComputerId}::${gallery.gid}',
                    builder: (_) => Text(
                      gallery.speedComputer.speed,
                      style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
                    ),
                  ),
                if (!usesMacosDownloadSelection) const Spacer(),
                Text(
                  '${downloadProgress.curCount}/${downloadProgress.totalCount}',
                  style: TextStyle(fontSize: UIConfig.downloadPageCardTextSize, color: UIConfig.downloadPageCardTextColor(context)),
                ),
              ],
            ),
            if (downloadProgress.downloadStatus != DownloadStatus.downloaded)
              SizedBox(
                height: 3,
                child: LinearProgressIndicator(
                  value: downloadProgress.curCount / downloadProgress.totalCount,
                  color: UIConfig.downloadPageProgressIndicatorColor(context),
                ),
              ).marginOnly(top: 4),
          ],
        );
      },
    );
  }
}

class _MacGalleryListItem extends StatefulWidget {
  const _MacGalleryListItem({required this.page, required this.gallery, required this.isOpen, required this.prepareCard});

  final GalleryListDownloadPage page;
  final GalleryDownloadInfo gallery;
  final bool isOpen;
  final bool prepareCard;

  @override
  State<_MacGalleryListItem> createState() => _MacGalleryListItemState();
}

class _MacGalleryListItemState extends State<_MacGalleryListItem> {
  final _coverKey = GlobalKey();
  late final bool _prepareCard = widget.prepareCard;
  bool _hasOpened = false;
  Set<int>? _activePointers;

  void _trackPointer(PointerDownEvent event) => (_activePointers ??= <int>{}).add(event.pointer);
  void _forgetPointer(PointerEvent event) => _activePointers?.remove(event.pointer);

  @override
  void didUpdateWidget(_MacGalleryListItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isOpen && !widget.isOpen) {
      // A held press keeps its original hit test even after this row is hidden or reopened.
      _activePointers?.forEach(WidgetsBinding.instance.cancelPointer);
      final slidable = Slidable.of(_coverKey.currentContext!);
      if (slidable != null && slidable.actionPaneType.value != ActionPaneType.none) {
        slidable.close(duration: Duration.zero);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isOpen) {
      _hasOpened = true;
    }
    final cover = widget.page._buildCover(context, widget.gallery, key: _coverKey, showLoading: _hasOpened);
    if (!_hasOpened && !_prepareCard) {
      return ExcludeFocus(child: cover);
    }
    return ExcludeFocus(
      excluding: !widget.isOpen,
      child: GalleryDownloadFocusTarget(
        onActivate: () => widget.page.logic.handleTapItem(widget.gallery),
        child: IgnorePointer(
          ignoring: !widget.isOpen,
          child: Listener(
            onPointerDown: _trackPointer,
            onPointerUp: _forgetPointer,
            onPointerCancel: _forgetPointer,
            child: widget.page._itemBuilder(context, widget.gallery, cover: cover, showDetails: _hasOpened, enableSlide: widget.isOpen),
          ),
        ),
      ),
    );
  }
}
