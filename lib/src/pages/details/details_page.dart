import 'package:flutter/rendering.dart';
import 'dart:math';

import 'package:animate_do/animate_do.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_rating_bar/flutter_rating_bar.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_page_mixin.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/details/comment/eh_comment.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/utils/uuid_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_detail_dialog.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_thumbnail.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../consts/locale_consts.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/detail_action.dart';
import '../../model/gallery_detail.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../setting/preference_setting.dart';
import '../../setting/style_setting.dart';
import '../../utils/date_util.dart';
import '../../utils/route_util.dart';
import '../../utils/search_util.dart';
import '../../utils/string_uril.dart';
import '../../widget/eh_gallery_category_tag.dart';
import 'details_page_logic.dart';
import 'details_page_state.dart';
import 'details_tags.dart';
import 'mac_detail_actions.dart';
import 'read_later_menu_entry.dart';

class DetailsPage extends StatelessWidget with Scroll2TopPageMixin {
  final String tag = newUUID();
  final bool _isPreview;

  late final DetailsPageLogic logic;
  late final DetailsPageState state;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  DetailsPage({super.key}) : _isPreview = false {
    logic = Get.put(DetailsPageLogic(), tag: tag);
    state = logic.state;
  }

  // The tab host owns this controller across mounts. Registering it against
  // GetX's last pushed route could tie it to a different column or a menu.
  DetailsPage.tab({required super.key}) : _isPreview = false {
    logic = DetailsPageLogic();
    state = logic.state;
  }

  DetailsPage.preview({super.key}) : _isPreview = true;

  bool get _mac => UIConfig.isMacOS && !_isPreview;

  @override
  Widget build(BuildContext context) {
    logic.bindRoute(ModalRoute.of(context)!);
    return GetBuilder<DetailsPageLogic>(
      global: false,
      init: logic,
      builder: (_) => !_mac
          ? _scaffold(context)
          : LayoutBuilder(
              builder: (context, bounds) => Obx(() {
                    if (logic.accessRevoked.value) {
                      return Scaffold(appBar: AppBar(), body: Center(child: Text('needLoginToOperate'.tr)));
                    }
                    final layout = MacDetailActionLayout(bounds.maxWidth, MediaQuery.textScalerOf(context), preferenceSetting.macDetailActions.value);
                    return _scaffold(context, layout);
                  })),
    );
  }

  Widget _scaffold(BuildContext context, [MacDetailActionLayout? layout]) => Scaffold(
        appBar: buildAppBar(context, layout),
        // Read insets below Scaffold, which has removed the top inset for the body.
        body: Builder(
          builder: (context) => MediaQuery.removePadding(
            context: context,
            removeLeft: true,
            removeRight: true,
            child: layout == null ? buildBody(context) : _buildBody(context, layout),
          ),
        ),
        floatingActionButton: buildFloatingActionButton(),
      );

  AppBar buildAppBar(BuildContext context, [MacDetailActionLayout? layout]) {
    if (layout != null) {
      return AppBar(
        toolbarHeight: 46,
        centerTitle: false,
        titleSpacing: 0,
        leadingWidth: 44,
        actionsIconTheme: IconThemeData(size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
        title: GetBuilder<DetailsPageLogic>(
          id: DetailsPageLogic.detailsId,
          global: false,
          init: logic,
          builder: (_) => !layout.showInfoLabel
              ? IconButton(
                  tooltip: 'galleryInformation'.tr,
                  onPressed: state.galleryDetails == null ? null : _showInfo,
                  icon: const Icon(Icons.info_outline, size: 20),
                )
              : TextButton.icon(
                  onPressed: state.galleryDetails == null ? null : _showInfo,
                  icon: const Icon(Icons.info_outline, size: 18),
                  label: Text('galleryInformation'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
        ),
        actions: [
          GetBuilder<DetailsPageLogic>(
            id: DetailsPageLogic.detailsId,
            global: false,
            init: logic,
            builder: (_) {
              final comments = state.galleryDetails?.comments;
              if (comments == null) {
                return const SizedBox.shrink();
              }
              return IconButton(
                tooltip: (comments.isEmpty ? 'noComments' : 'allComments').tr,
                onPressed: () => toRoute(Routes.comment, arguments: comments),
                icon: const Icon(Icons.chat_bubble_outline_rounded, size: 20),
              );
            },
          ),
          if (layout.showCustomizeLabel)
            TextButton.icon(
              onPressed: () => customizeDetailActions(context),
              icon: const Icon(Icons.tune, size: 18),
              label: Text('customizeDetailActions'.tr),
            )
          else
            IconButton(
              tooltip: 'customizeDetailActions'.tr,
              onPressed: () => customizeDetailActions(context),
              icon: const Icon(Icons.tune, size: 20),
            ),
          _buildMenuButton(context, layout),
        ],
      );
    }
    return AppBar(
      title: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.galleryId,
        global: false,
        init: logic,
        builder: (_) => Text(logic.mainTitleText.breakWord, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
      ),
      actions: [_buildMenuButton(context, null)],
    );
  }

  void _showInfo() {
    final details = state.galleryDetails;
    if (details != null) {
      Get.dialog(EHGalleryDetailDialog(galleryDetail: details));
    }
  }

  Widget _buildMenuButton(BuildContext context, MacDetailActionLayout? layout) {
    PopupMenuItem<int> item(String label, IconData icon, VoidCallback onTap, {bool confirm = false}) => PopupMenuItem(
          height: layout == null ? kMinInteractiveDimension : 42,
          onTap: () {
            if (!logic.canAccess) {
              return;
            }
            if (layout != null && confirm) {
              _confirmMenuAction(context, label, onTap);
            } else {
              onTap();
            }
          },
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Flexible(child: Text(label.tr)),
            const SizedBox(width: 8),
            Icon(icon, size: layout != null || label == 'jump' ? 20 : null),
          ]),
        );
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.detailsId,
      global: false,
      init: logic,
      builder: (_) {
        if (layout == null && state.galleryDetails == null && state.galleryMetadata == null) {
          return const SizedBox();
        }
        return PopupMenuButton<int>(
          tooltip: layout == null ? null : 'searchMoreActions'.tr,
          itemBuilder: (_) {
            final details = state.galleryDetails;
            final loaded = details != null || state.galleryMetadata != null;
            final gid = state.galleryUrl.gid;
            final hasGallery = galleryDownloadService.containGallery(gid);
            final hasArchive = archiveDownloadService.containArchive(gid);
            final petitions = layout == null ? const <GalleryPetition>{} : logic.petitions;
            return [
              if (layout != null) _readLaterMenuEntry(),
              if (details != null && details.thumbnailsPageCount > 0 && details.pageCount > 0) item('jump', Icons.send, logic.handleTapJumpButton),
              if (layout != null && layout.menu.isNotEmpty) ...[
                const PopupMenuDivider(),
                for (final action in layout.menu) DetailActionMenuEntry(key: ValueKey(action), child: _action(context, action, DetailActionLocation.menu)),
                const PopupMenuDivider(),
              ],
              if (loaded) item('share', Icons.share, logic.shareGallery),
              if (details != null) item('addTag', Icons.bookmark_border, () => logic.handleAddTag(context)),
              if (details?.parentGalleryUrl != null || (details?.childrenGalleries?.isNotEmpty ?? false))
                item('history', Icons.history, () => logic.handleTapHistoryButton(context)),
              if (petitions.isNotEmpty) ...[
                const PopupMenuDivider(),
                for (final petition in GalleryPetition.values)
                  if (petitions.contains(petition)) item(petition.labelKey, Icons.open_in_new, () => logic.viewPetition(petition)),
              ],
              if (layout != null && loaded) const PopupMenuDivider(),
              if (loaded && (hasGallery || hasArchive))
                item('delete', Icons.delete,
                    () => logic.handleTapDeleteDownload(context, gid, hasGallery ? DownloadPageGalleryType.download : DownloadPageGalleryType.archive)),
              if (details != null) item('blockThisGallery', Icons.block, logic.blockGallery, confirm: true),
              if (loaded) item('resetReadProgress', Icons.restore, logic.handleResetReadProgress, confirm: true),
            ];
          },
          elevation: layout == null ? null : 0,
          shape: layout == null
              ? null
              : RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
          icon: layout != null && !layout.showInfoLabel ? const Icon(Icons.more_horiz) : null,
          child: layout == null || !layout.showInfoLabel
              ? null
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.more_horiz, size: 20),
                    const SizedBox(width: 5),
                    Text('searchMoreActions'.tr, style: Theme.of(context).textTheme.labelLarge),
                  ]),
                ),
        );
      },
    );
  }

  Future<void> _confirmMenuAction(BuildContext context, String label, VoidCallback run) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(label.tr),
        content: Text(logic.mainTitleText, maxLines: 4, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: Text('cancel'.tr)),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Theme.of(dialog).colorScheme.error),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(label.tr),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted && logic.canAccess && DetailsPageLogic.current == logic) {
      run();
    }
  }

  ReadLaterMenuEntry _readLaterMenuEntry() {
    final url = state.galleryUrl.url;
    final title = logic.mainTitleText;
    return ReadLaterMenuEntry(
      canAdd: title.trim().isNotEmpty,
      loadSaved: () => logic.isSavedForLater(url),
      onChange: (save) => logic.changeReadLater(url, title, save: save),
    );
  }

  Widget buildBody(BuildContext context) => _buildBody(context, null);

  Widget _buildBody(BuildContext context, MacDetailActionLayout? layout) {
    if (logic.openedFromReadLater) {
      return GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.loadingStateId,
        global: false,
        init: logic,
        builder: (_) => state.galleryDetails != null
            ? _buildGalleryBody(context, layout)
            : LoadingStateIndicator(
                loadingState: state.loadingState,
                errorWidgetBuilder: () => SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(state.errorMessage ?? 'getGalleryDetailFailed'.tr, textAlign: TextAlign.center),
                      TextButton.icon(
                        onPressed: () => logic.getDetails(useCacheIfAvailable: false),
                        icon: const Icon(Icons.refresh),
                        label: Text('refresh'.tr),
                      ),
                    ],
                  ),
                ),
              ),
      );
    }
    return _buildGalleryBody(context, layout);
  }

  Widget _buildGalleryBody(BuildContext context, MacDetailActionLayout? layout) {
    return NotificationListener<UserScrollNotification>(
      onNotification: logic.onUserScroll,
      child: EHWheelSpeedController(
        controller: state.scrollController,
        child: CustomScrollView(
          key: logic.isTab ? const PageStorageKey('detail-scroll') : null,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
          controller: state.scrollController,
          // The shorter Mac header exposes more previews. Avoid fetching a further group just for the cache.
          scrollCacheExtent: ScrollCacheExtent.pixels(_mac ? 120 : 250),
          slivers: [
            CupertinoSliverRefreshControl(onRefresh: logic.handleRefresh),
            if (layout == null) ...[
              if (preferenceSetting.showAllGalleryTitles.isTrue) _buildSubTitle(context),
              buildDetail(context),
              buildDivider(),
            ] else
              _macHeader(context, layout),
            buildNewVersionHint(),
            if (layout == null) buildActions(context),
            buildCopyRightRemovedHint(),
            buildLoadingDetailsIndicator(),
            buildTags(),
            buildComments(),
            buildThumbnails(),
            buildLoadingThumbnailIndicator(context),
          ],
        ),
      ),
    );
  }

  Widget _macHeader(BuildContext context, MacDetailActionLayout layout) {
    final colors = Theme.of(context).colorScheme;
    final coverHeight = layout.coverWidth * UIConfig.detailsPageCoverHeight / UIConfig.detailsPageCoverWidth;
    final metadata = Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DefaultTextStyle.merge(
        style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
        child: _macMetadata(context),
      ),
    );

    Widget actions(List<DetailAction> list, {bool prominent = false}) {
      if (list.isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: EdgeInsets.only(top: prominent ? 14 : 8),
        child: Row(children: [
          for (final (index, action) in list.indexed) ...[
            if (index > 0) const SizedBox(width: 6),
            Flexible(
              child: SizedBox(
                  width: prominent ? 182 : 144,
                  child: _action(
                      context,
                      action,
                      !prominent
                          ? DetailActionLocation.secondary
                          : index == 0
                              ? DetailActionLocation.primary
                              : DetailActionLocation.tonal)),
            ),
          ],
        ]),
      );
    }

    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(UIConfig.detailPagePadding, 8, UIConfig.detailPagePadding, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _buildCover(context, width: layout.coverWidth, height: coverHeight),
            const SizedBox(width: 16),
            Expanded(
                child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: coverHeight),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _buildTitle(),
                  if (preferenceSetting.showAllGalleryTitles.isTrue) _subtitle(context),
                  const SizedBox(height: 8),
                  Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    _buildCategory(),
                    _buildUploader(context),
                  ]),
                  if (!layout.metadataBelowCover) metadata,
                ]),
                if (layout.besideCover) actions(layout.primary, prominent: true),
              ]),
            )),
          ]),
          if (layout.metadataBelowCover) metadata,
          if (!layout.besideCover) actions(layout.primary, prominent: true),
          actions(layout.secondary),
          Divider(height: 24, color: colors.outlineVariant),
        ]),
      ),
    );
  }

  Widget _macMetadata(BuildContext context) {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.detailsId,
      global: false,
      init: logic,
      builder: (_) {
        final details = state.galleryDetails;
        final size = details?.size ?? state.galleryMetadata?.size;
        return InkWell(
          onTap: details != null ? _showInfo : null,
          borderRadius: BorderRadius.circular(6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 10, runSpacing: 5, crossAxisAlignment: WrapCrossAlignment.center, children: [
              _buildRatingBar(context),
              _buildRealRating(),
              if (details != null) Tooltip(message: 'ratingCount'.tr, child: Text('(${details.ratingCount})')),
              _buildFavoriteCount(16, 5, context),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 14, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              _buildLanguage(16, 5, context),
              _buildPageCount(16, 5, context),
              if (size != null && size.isNotEmpty && size != '${details?.pageCount} pages') _buildSize(16, 5, context),
              _buildPublishTime(16, 5, context),
            ]),
          ]),
        );
      },
    );
  }

  Widget buildDetail(BuildContext context) {
    return SliverToBoxAdapter(
      child: Container(
        height: UIConfig.detailsPageHeaderHeight,
        margin: const EdgeInsets.only(top: 12, left: UIConfig.detailPagePadding, right: UIConfig.detailPagePadding),
        child: Row(
          children: [
            _buildCover(context),
            const SizedBox(width: 10),
            Expanded(child: _buildInfo(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context, {double width = UIConfig.detailsPageCoverWidth, double height = UIConfig.detailsPageCoverHeight}) {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.galleryId,
      global: false,
      init: logic,
      builder: (_) {
        GalleryImage? cover = state.galleryDetails?.cover ?? state.gallery?.cover ?? state.galleryMetadata?.cover;

        if (cover == null) {
          return Container(
            height: height,
            width: width,
            alignment: Alignment.center,
            child: UIConfig.loadingAnimation(context),
          );
        }

        void preview() {
          logic.cancelPendingRead();
          toRoute(Routes.singleImagePage, arguments: cover);
        }

        final image = EHImage(
          galleryImage: cover,
          containerHeight: height,
          containerWidth: width,
          borderRadius: BorderRadius.circular(UIConfig.detailsPageCoverBorderRadius),
          heroTag: cover,
          shadows: _mac
              ? null
              : [
                  BoxShadow(
                    color: UIConfig.detailPageCoverShadowColor(context),
                    blurRadius: 5,
                    offset: const Offset(3, 5),
                  ),
                ],
        );
        if (!GetPlatform.isMacOS || _isPreview) {
          return GestureDetector(onTap: preview, child: image);
        }

        return Obx(() {
          final read = preferenceSetting.readFromCover.value;
          return GetBuilder<DetailsPageLogic>(
            id: DetailsPageLogic.pageCountId,
            global: false,
            init: logic,
            builder: (_) => Stack(
              children: [
                image,
                Positioned.fill(
                  child: Material(
                    type: MaterialType.transparency,
                    child: Tooltip(
                      message: (read ? 'read' : 'previewCover').tr,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(UIConfig.detailsPageCoverBorderRadius),
                        onTap: read ? (logic.canRead ? logic.goToReadPage : null) : preview,
                      ),
                    ),
                  ),
                ),
                if (read)
                  PositionedDirectional(
                    end: 4,
                    bottom: 4,
                    child: IconButton.filledTonal(
                      tooltip: 'previewCover'.tr,
                      icon: const Icon(Icons.zoom_in),
                      onPressed: preview,
                    ),
                  ),
              ],
            ),
          );
        });
      },
    );
  }

  Widget _buildInfo(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTitle(),
        const SizedBox(height: 4),
        _buildUploader(context),
        const Expanded(child: SizedBox()),
        _buildDataInfo(context),
        const SizedBox(height: 4),
        _buildRatingAndCategory(context),
      ],
    );
  }

  Widget _buildTitle() => GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.galleryId,
        global: false,
        init: logic,
        builder: (logic) => _selectableTitle(logic.mainTitleText,
                style: TextStyle(
                  fontSize: _mac ? 20 : UIConfig.detailsPageTitleTextSize,
                  fontWeight: _mac ? FontWeight.w600 : null,
                  letterSpacing: UIConfig.detailsPageTitleLetterSpacing,
                  height: UIConfig.detailsPageTitleTextHeight,
                ),
                maxLines: _mac ? null : 5)
            .enableMouseDrag(withScrollBar: false),
      );

  Widget _selectableTitle(String text, {required TextStyle style, int? maxLines}) => SelectableText(
        text,
        minLines: 1,
        maxLines: maxLines,
        style: style,
        contextMenuBuilder: (context, editable) {
          final toolbar = AdaptiveTextSelectionToolbar.buttonItems(
            buttonItems: editable.contextMenuButtonItems,
            anchors: editable.contextMenuAnchors,
          );
          _appendTitleContextMenuItems(toolbar, editable);
          return toolbar;
        },
      );

  Widget _buildSubTitle(BuildContext context) => SliverToBoxAdapter(
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: UIConfig.detailPagePadding),
          alignment: Alignment.centerLeft,
          child: _subtitle(context),
        ),
      );

  Widget _subtitle(BuildContext context) => GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.detailsId,
        global: false,
        init: logic,
        builder: (_) {
          final title = [
            state.galleryDetails?.japaneseTitle,
            state.galleryDetails?.rawTitle,
            state.galleryMetadata?.title,
            state.galleryMetadata?.japaneseTitle,
          ].nonNulls.where((s) => s.isNotEmpty && s != logic.mainTitleText).firstOrNull;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: UIConfig.detailsPageAnimationDuration),
            child: title == null
                ? const SizedBox.shrink()
                : _selectableTitle(
                    title,
                    maxLines: _mac ? null : 2,
                    style:
                        _mac ? TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant) : UIConfig.detailsPageSubTitleTextStyle(context),
                  ),
          );
        },
      );

  void _appendTitleContextMenuItems(
    AdaptiveTextSelectionToolbar toolbar,
    EditableTextState editableTextState,
  ) {
    TextEditingValue editingValue = editableTextState.currentTextEditingValue;
    if (editingValue.selection.isCollapsed) {
      return;
    }

    String rawSelectedText = editingValue.selection.textInside(editingValue.text);
    toolbar.buttonItems?.add(
      ContextMenuButtonItem(
        label: 'search'.tr,
        onPressed: () {
          ContextMenuController.removeAny();
          newSearch(keyword: rawSelectedText, forceNewRoute: true);
        },
      ),
    );

    String selectedText = rawSelectedText.trim();
    if (_isPreview || selectedText.isEmpty) {
      return;
    }

    toolbar.buttonItems?.add(
      ContextMenuButtonItem(
        label: 'blockTitleLocally'.tr,
        onPressed: () {
          ContextMenuController.removeAny();
          logic.blockTitle(selectedText);
        },
      ),
    );
  }

  Widget _buildUploader(BuildContext context) {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.uploaderId,
      global: false,
      init: logic,
      builder: (_) {
        return GestureDetector(
          onLongPress: isEmptyOrNull(logic.uploader)
              ? null
              : () async {
                  bool? result = await showDialog(context: context, builder: (_) => EHDialog(title: 'blockUploaderLocally'.tr + '?'));
                  if (result == true) {
                    logic.blockUploader(logic.uploader);
                  }
                },
          child: SelectableText(
            logic.uploader,
            style: _mac
                ? TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.primary)
                : TextStyle(fontSize: UIConfig.detailsPageUploaderTextSize, color: UIConfig.detailsPageUploaderTextColor(context)),
            onTap: logic.searchUploader,
            contextMenuBuilder: (BuildContext context, EditableTextState editableTextState) {
              AdaptiveTextSelectionToolbar toolbar = AdaptiveTextSelectionToolbar.editableText(
                editableTextState: editableTextState,
              );

              toolbar.buttonItems?.add(
                ContextMenuButtonItem(
                  label: 'blockUploaderLocally'.tr,
                  onPressed: () {
                    ContextMenuController.removeAny();
                    logic.blockUploader(logic.uploader);
                  },
                ),
              );

              return toolbar;
            },
          ),
        );
      },
    );
  }

  Widget _buildDataInfo(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _showInfo,
      child: styleSetting.isInMobileLayout ? _buildInfoInThreeRows(context) : _buildInfoInTwoRows(),
    );
  }

  Widget _buildInfoInTwoRows() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double iconSize = 10 + constraints.maxWidth / 120;
        final double textSize = 6 + constraints.maxWidth / 120;
        final double space = 4 / 3 + constraints.maxWidth / 300;

        return DefaultTextStyle(
          style: DefaultTextStyle.of(context).style.copyWith(fontSize: textSize),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(flex: 9, child: _buildLanguage(iconSize, space, context)),
                  Expanded(flex: 7, child: _buildFavoriteCount(iconSize, space, context)),
                  Expanded(flex: 10, child: _buildSize(iconSize, space, context)),
                ],
              ),
              SizedBox(height: space),
              Row(
                children: [
                  Expanded(flex: 9, child: _buildPageCount(iconSize, space, context)),
                  Expanded(flex: 7, child: _buildRatingCount(iconSize, space, context)),
                  Expanded(flex: 10, child: _buildPublishTime(iconSize, space, context)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildInfoInThreeRows(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          flex: 1,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildLanguage(UIConfig.detailsPageInfoIconSize, 2, context),
              const SizedBox(height: 2),
              _buildRatingCount(UIConfig.detailsPageInfoIconSize, 2, context),
              const SizedBox(height: 2),
              _buildPageCount(UIConfig.detailsPageInfoIconSize, 2, context),
            ],
          ),
        ),
        Expanded(
          flex: 1,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSize(UIConfig.detailsPageInfoIconSize, 2, context),
              const SizedBox(height: 2),
              _buildFavoriteCount(UIConfig.detailsPageInfoIconSize, 2, context),
              const SizedBox(height: 2),
              _buildPublishTime(UIConfig.detailsPageInfoIconSize, 2, context),
            ],
          ),
        ),
      ],
    );
  }

  Widget _infoField(BuildContext context, String id, IconData icon, double iconSize, double space, String Function() value, {String? tooltip}) {
    return GetBuilder<DetailsPageLogic>(
      id: id,
      global: false,
      init: logic,
      builder: (_) {
        final text = value();
        final label = AnimatedSwitcher(
          duration: const Duration(milliseconds: UIConfig.detailsPageAnimationDuration),
          child: Text(
            text,
            key: ValueKey(text),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _mac ? null : const TextStyle(fontSize: UIConfig.detailsPageInfoTextSize),
          ),
        );
        final row = Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: iconSize, color: _mac ? Theme.of(context).colorScheme.onSurfaceVariant : UIConfig.detailsPageIconColor(context)),
          SizedBox(width: space),
          Flexible(child: label),
        ]);
        return !_mac || tooltip == null ? row : Tooltip(message: tooltip.tr, child: row);
      },
    );
  }

  Widget _buildLanguage(double iconSize, double space, BuildContext context) =>
      _infoField(context, DetailsPageLogic.languageId, Icons.language, iconSize, space, () {
        if (_mac) {
          final language = (state.galleryDetails?.language ?? state.gallery?.language ?? state.galleryMetadata?.language)?.toLowerCase();
          if (language != null && LocaleConsts.language2Abbreviation.containsKey(language)) {
            return language.tr;
          }
        }
        if (state.galleryDetails != null) {
          return state.galleryDetails!.language.capitalizeFirst!;
        }
        if (state.gallery?.language != null) {
          return state.gallery!.language!.capitalizeFirst!;
        }
        if (state.gallery?.tags.isNotEmpty ?? false) {
          return 'Japanese';
        }
        return state.galleryMetadata?.language.capitalizeFirst ?? '...';
      }, tooltip: 'language');

  Widget _buildFavoriteCount(double iconSize, double space, BuildContext context) => _infoField(context, DetailsPageLogic.detailsId, Icons.favorite, iconSize,
      space, () => state.galleryDetails?.favoriteCount?.toString() ?? (state.galleryDetails == null ? '...' : '—'),
      tooltip: 'favoriteCount');

  Widget _buildSize(double iconSize, double space, BuildContext context) =>
      _infoField(context, DetailsPageLogic.detailsId, Icons.archive, iconSize, space, () => state.galleryDetails?.size ?? state.galleryMetadata?.size ?? '...');

  Widget _buildPageCount(double iconSize, double space, BuildContext context) => _infoField(
      context,
      DetailsPageLogic.pageCountId,
      _mac ? Icons.collections_outlined : Icons.collections,
      iconSize,
      space,
      () => (state.galleryDetails?.pageCount ?? state.gallery?.pageCount ?? state.galleryMetadata?.pageCount)?.toString() ?? '...',
      tooltip: 'pageCount');

  Widget _buildRatingCount(double iconSize, double space, BuildContext context) =>
      _infoField(context, DetailsPageLogic.detailsId, Icons.star, iconSize, space, () => state.galleryDetails?.ratingCount.toString() ?? '...');

  Widget _buildPublishTime(double iconSize, double space, BuildContext context) =>
      _infoField(context, DetailsPageLogic.galleryId, _mac ? Icons.calendar_today_outlined : Icons.cloud_upload, iconSize, space, () {
        final time = state.galleryDetails?.publishTime ?? state.gallery?.publishTime ?? state.galleryMetadata?.publishTime;
        if (time == null || time.isEmpty) {
          return '...';
        }
        return preferenceSetting.showUtcTime.isFalse ? DateUtil.transformUtc2LocalTimeString(time) : time;
      }, tooltip: 'publishTime');

  Widget _buildRatingAndCategory(BuildContext context) {
    return Row(
      children: [
        _buildRatingBar(context),
        _buildRealRating(),
        const SizedBox(height: 1),
        const Expanded(child: SizedBox()),
        _buildCategory(),
      ],
    );
  }

  Widget _buildRatingBar(BuildContext context) {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.ratingId,
      global: false,
      init: logic,
      builder: (_) {
        bool hasRated = state.galleryDetails?.hasRated ?? state.gallery?.hasRated ?? false;
        double? rating = state.galleryDetails?.rating ?? state.gallery?.rating ?? state.galleryMetadata?.rating;

        return AnimatedSwitcher(
          duration: const Duration(milliseconds: UIConfig.detailsPageAnimationDuration),
          child: rating == null
              ? RatingBar.builder(
                  unratedColor: UIConfig.galleryRatingStarUnRatedColor(context),
                  initialRating: 0,
                  itemCount: 5,
                  allowHalfRating: true,
                  itemSize: 16,
                  ignoreGestures: true,
                  itemBuilder: (context, index) => const Icon(Icons.star),
                  onRatingUpdate: (_) {},
                )
              : KeyedSubtree(
                  child: RatingBar.builder(
                    unratedColor: UIConfig.galleryRatingStarUnRatedColor(context),
                    initialRating: rating,
                    itemCount: 5,
                    allowHalfRating: true,
                    itemSize: 16,
                    ignoreGestures: true,
                    itemBuilder: (context, index) => Icon(
                      Icons.star,
                      color: hasRated ? UIConfig.galleryRatingStarRatedColor(context) : UIConfig.galleryRatingStarColor,
                    ),
                    onRatingUpdate: (_) {},
                  ),
                ),
        );
      },
    );
  }

  Widget _buildRealRating() {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.detailsId,
      global: false,
      init: logic,
      builder: (_) {
        String realRating = state.galleryDetails?.realRating.toString() ?? state.galleryMetadata?.rating.toString() ?? '...';

        return AnimatedSwitcher(
          duration: const Duration(milliseconds: UIConfig.detailsPageAnimationDuration),
          child: Text(
            realRating,
            key: Key(realRating),
            style: _mac ? const TextStyle(fontWeight: FontWeight.w600) : const TextStyle(fontSize: UIConfig.detailsPageRatingTextSize),
          ),
        );
      },
    );
  }

  Widget _buildCategory() {
    return GetBuilder<DetailsPageLogic>(
      id: UIConfig.isMacOS && !_isPreview ? DetailsPageLogic.detailsId : DetailsPageLogic.galleryId,
      global: false,
      init: logic,
      builder: (_) {
        String? category = state.galleryDetails?.category ?? state.gallery?.category ?? state.galleryMetadata?.category;

        final onSearch = UIConfig.isMacOS && !_isPreview && category != null ? logic.searchCategoryAction(category) : null;
        final badge = _mac && category != null
            ? MacGalleryCategory(category: category, fontSize: 13)
            : EHGalleryCategoryTag(
                enabled: category != null,
                width: category == null ? 56 : null,
                category: category ?? '',
                padding: const EdgeInsets.only(top: 2, bottom: 4, left: 4, right: 4),
                textStyle: const TextStyle(fontSize: UIConfig.detailsPageRatingTextSize, color: UIConfig.galleryCategoryTagTextColor, height: 1),
                borderRadius: 3,
              );
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: UIConfig.detailsPageAnimationDuration),
          child: onSearch == null
              ? badge
              : Tooltip(
                  message: 'searchGalleryCategory'.trParams({'category': category!.tr}),
                  child: TextButton(
                    key: const ValueKey('details-search-category'),
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.all(2),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onSearch,
                    child: badge,
                  ),
                ),
        );
      },
    );
  }

  Widget buildDivider() {
    return const SliverPadding(
      padding: EdgeInsets.only(top: 16, left: UIConfig.detailPagePadding, right: UIConfig.detailPagePadding),
      sliver: SliverToBoxAdapter(child: Divider(height: 1)),
    );
  }

  Widget buildNewVersionHint() {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.detailsId,
        global: false,
        init: logic,
        builder: (_) {
          if (state.galleryDetails?.newVersionGalleryUrl == null) {
            return const SizedBox();
          }

          return Container(
            height: UIConfig.detailsPageNewVersionHintHeight,
            margin: const EdgeInsets.only(top: 12),
            child: FadeIn(
              child: TextButton(
                child: Text('thisGalleryHasANewVersion'.tr),
                onPressed: () => toRoute(
                  Routes.details,
                  arguments: DetailsPageArgument(galleryUrl: state.galleryDetails!.newVersionGalleryUrl!),
                  offAllBefore: false,
                  preventDuplicates: false,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget buildActions(BuildContext context) {
    return SliverToBoxAdapter(
      child: Container(
        height: UIConfig.detailsPageActionsHeight,
        margin: const EdgeInsets.only(top: 20, bottom: 16, left: UIConfig.detailPagePadding, right: UIConfig.detailPagePadding),
        child: LayoutBuilder(
          builder: (_, BoxConstraints constraints) => ListView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            itemExtent: max(UIConfig.detailsPageActionExtent, (constraints.maxWidth - UIConfig.detailPagePadding * 2) / DetailAction.values.length),
            padding: EdgeInsets.zero,
            children: [
              for (final action in DetailAction.values) _action(context, action, DetailActionLocation.stacked),
            ],
          ).enableMouseDrag(withScrollBar: false),
        ),
      ),
    );
  }

  Widget _action(BuildContext context, DetailAction action, DetailActionLocation location) {
    Widget listen(String id, Widget Function() build) => GetBuilder<DetailsPageLogic>(id: id, global: false, init: logic, builder: (_) => build());

    // A popup can outlive the book underneath it during an account change.
    VoidCallback? guarded(VoidCallback? callback) {
      if (callback == null || location != DetailActionLocation.menu) {
        return callback;
      }
      return () {
        if (logic.canAccess) {
          callback();
        }
      };
    }

    Widget button(IconData icon, VoidCallback? onPressed, {String? label, Color? color, VoidCallback? alternate}) =>
        detailActionButton(context, action, location, icon: icon, onPressed: guarded(onPressed), label: label, color: color, alternate: guarded(alternate));

    Widget busy(LoadingState status, Widget Function() idle) => LoadingStateIndicator(
          loadingState: status,
          idleWidgetBuilder: idle,
          errorWidgetSameWithIdle: true,
          loadingWidgetBuilder: location == DetailActionLocation.menu ? () => button(Icons.hourglass_top, null, label: 'loading'.tr) : null,
        );

    Widget build() {
      switch (action) {
        case DetailAction.read:
          return listen(
              DetailsPageLogic.pageCountId,
              () => listen(
                  DetailsPageLogic.readButtonId,
                  () => FutureBuilder<int>(
                        future: logic.getReadIndexRecord(),
                        initialData: 0,
                        builder: (_, snapshot) {
                          final index = snapshot.data ?? 0;
                          return button(Icons.visibility, logic.canRead ? logic.goToReadPage : null, label: index == 0 ? null : 'P${index + 1}');
                        },
                      )));
        case DetailAction.download:
          return listen(
              _mac ? DetailsPageLogic.detailsId : DetailsPageLogic.pageCountId,
              () => GetBuilder<GalleryDownloadService>(
                    id: '${galleryDownloadService.galleryDownloadProgressId}::${state.galleryUrl.gid}',
                    builder: (_) {
                      final disabled = state.galleryDetails?.pageCount == null && state.gallery?.pageCount == null;
                      final progress = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid]?.downloadProgress;
                      final color = UIConfig.resumePauseButtonColor(context);
                      final (text, icon, tint) = switch (progress?.downloadStatus) {
                        null => ('download', Icons.download, null),
                        DownloadStatus.paused => ('resume', Icons.play_circle_outline, color),
                        DownloadStatus.downloading => ('pause', Icons.pause_circle_outline, color),
                        _ when state.galleryDetails?.newVersionGalleryUrl != null => ('update', Icons.auto_awesome, UIConfig.alertColor(context)),
                        _ => ('finished', Icons.done, color),
                      };
                      return button(icon, disabled ? null : logic.handleTapDownload, label: text.tr, color: tint, alternate: () => toRoute(Routes.download));
                    },
                  ));
        case DetailAction.favorite:
          return listen(DetailsPageLogic.favoriteId, () {
            final disabled = state.galleryDetails == null && state.gallery == null;
            final (index: index, name: name) = logic.displayedFavorite;
            Widget favorite() {
              final useDefault = preferenceSetting.enableDefaultFavorite.isTrue;
              return button(
                index == null ? Icons.favorite_border : Icons.favorite,
                disabled ? null : () => logic.handleTapFavorite(useDefault: preferenceSetting.enableDefaultFavorite.isTrue),
                label: _mac && index != null ? logic.syncedFavoriteName(index) ?? name : name,
                color: disabled || index == null ? null : UIConfig.favoriteTagColor[index],
                alternate: disabled || !useDefault ? null : () => logic.handleTapFavorite(useDefault: false),
              );
            }

            return busy(state.favoriteState, () => _mac ? Obx(favorite) : favorite());
          });
        case DetailAction.rating:
          return listen(_mac ? DetailsPageLogic.detailsId : DetailsPageLogic.ratingId, () {
            Widget rating() {
              final disabled = (state.galleryDetails == null && state.gallery == null) || (_mac && state.apikey == null);
              final rated = state.galleryDetails?.hasRated ?? state.gallery?.hasRated ?? false;
              final value = state.galleryDetails?.rating ?? state.gallery?.rating ?? state.galleryMetadata?.rating;
              return busy(
                  state.ratingState,
                  () => button(
                        rated ? Icons.star : Icons.star_border,
                        disabled ? null : logic.handleTapRating,
                        color: !disabled && rated ? UIConfig.alertColor(context) : null,
                        label: rated ? value?.toString() : null,
                      ));
            }

            return _mac ? listen(DetailsPageLogic.ratingId, rating) : rating();
          });
        case DetailAction.archive:
          return listen(
              DetailsPageLogic.detailsId,
              () => GetBuilder<ArchiveDownloadService>(
                    id: '${ArchiveDownloadService.archiveStatusId}::${state.galleryUrl.gid}',
                    builder: (_) {
                      final status = archiveDownloadService.archiveDownloadInfos[state.galleryUrl.gid]?.archiveStatus;
                      final color = UIConfig.resumePauseButtonColor(context);
                      final (icon, tint) = switch (status) {
                        null => (Icons.archive, null),
                        ArchiveStatus.needReUnlock => (Icons.lock_open, UIConfig.alertColor(context)),
                        ArchiveStatus.paused => (Icons.play_circle_outline, color),
                        ArchiveStatus.completed => (Icons.done, color),
                        _ => (Icons.pause_circle_outline, color),
                      };
                      return button(icon, state.galleryDetails == null ? null : () => logic.handleTapArchive(context),
                          label: status?.name.tr, color: tint, alternate: () => toRoute(Routes.download));
                    },
                  ));
        case DetailAction.hh:
          return listen(DetailsPageLogic.detailsId, () => button(Icons.cloud_download, state.galleryDetails == null ? null : logic.handleTapHH));
        case DetailAction.similar:
          return listen(DetailsPageLogic.detailsId, () {
            final disabled = state.gallery == null && state.galleryDetails == null && state.galleryMetadata == null;
            return button(Icons.saved_search, disabled ? null : logic.searchSimilar);
          });
        case DetailAction.torrent:
          return listen(DetailsPageLogic.detailsId, () {
            final count = state.galleryDetails?.torrentCount;
            return button(Icons.file_present, count == null || count == '0' ? null : logic.handleTapTorrent, label: '${action.label}(${count ?? '.'})');
          });
      }
    }

    return KeyedSubtree(key: ValueKey('detail-action-${action.name}'), child: build());
  }

  Widget buildLoadingDetailsIndicator() {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.loadingStateId,
        global: false,
        init: logic,
        builder: (_) => LoadingStateIndicator(
          indicatorRadius: 16,
          idleWidgetBuilder: () => const SizedBox(),
          loadingState: state.loadingState,
          errorTapCallback: () => logic.getDetails(useCacheIfAvailable: false),
        ),
      ),
    );
  }

  Widget buildCopyRightRemovedHint() {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.metadataId,
        global: false,
        init: logic,
        builder: (_) {
          if (state.galleryMetadata == null || state.copyRighter == null) {
            return const SizedBox();
          }
          return Container(
            height: UIConfig.detailsPageCopyRightRemovedHintHeight,
            alignment: Alignment.center,
            child: Text(state.copyRighter!, style: const TextStyle(fontSize: UIConfig.detailsPageCopyRightRemovedHintTextSize)),
          ).fadeIn().marginSymmetric(horizontal: UIConfig.detailPagePadding);
        },
      ),
    );
  }

  Widget buildTags() {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.detailsId,
        global: false,
        init: logic,
        builder: (_) {
          final details = state.galleryDetails;
          if (details == null || details.tags.isEmpty) {
            return const SizedBox();
          }

          return DetailsTags(
            // Votes update the current response in place. A refresh replaces it.
            key: ObjectKey(details),
            selection: logic.isTab ? state.tagSelection ??= DetailsTagSelection() : null,
            tags: details.tags,
            onShowMenu: logic.showTagDialog,
            onSearchSelected: UIConfig.isMacOS && !_isPreview ? (config) => logic.searchSelectedTags(details, config) : null,
          ).fadeIn().marginSymmetric(horizontal: UIConfig.detailPagePadding);
        },
      ),
    );
  }

  Widget buildComments() {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.detailsId,
        global: false,
        init: logic,
        builder: (_) {
          if (state.galleryDetails == null) {
            return const SizedBox();
          }

          bool disableButtons = state.galleryDetails!.comments.any((comment) => comment.fromMe);

          return Column(
            children: [
              if (!_mac)
                SizedBox(
                  height: UIConfig.detailsPageCommentIndicatorHeight,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => toRoute(Routes.comment, arguments: state.galleryDetails!.comments),
                      child: Text(state.galleryDetails!.comments.isEmpty ? 'noComments'.tr : 'allComments'.tr),
                    ),
                  ),
                ),
              if (preferenceSetting.showComments.isTrue && state.galleryDetails!.comments.isNotEmpty)
                GestureDetector(
                  onTap: () => toRoute(Routes.comment, arguments: state.galleryDetails!.comments),
                  child: LayoutBuilder(builder: (context, bounds) {
                    final width = bounds.maxWidth;
                    final count = state.galleryDetails!.comments.length;
                    final scale = MediaQuery.textScalerOf(context);
                    final extent = switch (count) {
                      _ when !_mac => UIConfig.detailsPageCommentsWidth,
                      1 => min(width, 600.0),
                      2 when width >= scale.scale(560) => width / 2,
                      _ => min(width * .9, scale.scale(320)),
                    };
                    return Padding(
                      padding: EdgeInsets.only(top: _mac ? 12 : 0),
                      child: SizedBox(
                        height: _mac ? 58 + scale.scale(78) : UIConfig.detailsPageCommentsRegionHeight,
                        child: ListView.builder(
                          key: logic.isTab ? const PageStorageKey('detail-comments') : null,
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.zero,
                          itemExtent: extent,
                          itemCount: state.galleryDetails!.comments.length,
                          itemBuilder: (BuildContext context, int index) => EHComment(
                            key: ValueKey(state.galleryDetails!.comments[index].score),
                            comment: state.galleryDetails!.comments[index],
                            inDetailPage: true,
                            disableButtons: disableButtons,
                            onVoted: (bool isVotingUp, String score) => logic.onCommentVoted(state.galleryDetails!.comments[index], isVotingUp, score),
                            onBlockUser: () => logic.blockUser(state.galleryDetails!.comments[index]),
                          ),
                        ).enableMouseDrag(withScrollBar: false),
                      ),
                    );
                  }),
                ),
            ],
          ).fadeIn().marginSymmetric(horizontal: UIConfig.detailPagePadding);
        },
      ),
    );
  }

  Widget buildThumbnails() {
    return GetBuilder<DetailsPageLogic>(
      id: DetailsPageLogic.detailsId,
      global: false,
      init: logic,
      builder: (_) => GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.thumbnailsId,
        global: false,
        init: logic,
        builder: (_) => SliverPadding(
          padding: EdgeInsets.only(top: _mac ? 12 : 36, left: UIConfig.detailPagePadding, right: UIConfig.detailPagePadding),
          sliver: state.galleryDetails == null
              ? const SliverToBoxAdapter()
              : SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      if (index == state.previewThumbnailCount - 1 && state.loadingThumbnailsState == LoadingState.idle) {
                        SchedulerBinding.instance.addPostFrameCallback((_) {
                          logic.loadMoreThumbnails();
                        });
                      }

                      final image = state.previewThumbnail(index);
                      final imageIndex = image.imageIndex;
                      GalleryImage? downloadedImage = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid]?.images?.elementAtOrNull(imageIndex);

                      return Column(
                        children: [
                          Expanded(
                            child: Center(
                              child: GestureDetector(
                                onTap: () => logic.goToReadPage(imageIndex, [image]),
                                child: LayoutBuilder(
                                  builder: (_, constraints) => downloadedImage?.downloadStatus == DownloadStatus.downloaded
                                      ? EHImage(
                                          galleryImage: downloadedImage!,
                                          containerHeight: constraints.maxHeight,
                                          containerWidth: constraints.maxWidth,
                                          borderRadius: BorderRadius.circular(8),
                                          maxBytes: 128 * 1024,
                                          disableAnimation: true,
                                        )
                                      : EHThumbnail(
                                          thumbnail: image.thumbnail,
                                          containerHeight: constraints.maxHeight,
                                          containerWidth: constraints.maxWidth,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text((imageIndex + 1).toString(), style: TextStyle(color: UIConfig.detailsPageThumbnailIndexColor(context))),
                        ],
                      );
                    },
                    childCount: state.previewThumbnailCount,
                  ),
                  gridDelegate: styleSetting.crossAxisCountInDetailPage.value == null
                      ? const SliverGridDelegateWithMaxCrossAxisExtent(
                          mainAxisExtent: UIConfig.detailsPageThumbnailHeight,
                          maxCrossAxisExtent: UIConfig.detailsPageThumbnailWidth,
                          mainAxisSpacing: 20,
                          crossAxisSpacing: 5,
                        )
                      : SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: styleSetting.crossAxisCountInDetailPage.value!,
                          mainAxisSpacing: 20,
                          crossAxisSpacing: 5,
                          childAspectRatio: UIConfig.detailsPageGridViewCardAspectRatio,
                        ),
                ),
        ),
      ),
    );
  }

  Widget buildLoadingThumbnailIndicator(BuildContext context) {
    return SliverToBoxAdapter(
      child: GetBuilder<DetailsPageLogic>(
        id: DetailsPageLogic.detailsId,
        global: false,
        init: logic,
        builder: (_) {
          if (state.galleryDetails == null) {
            return const SizedBox();
          }

          return GetBuilder<DetailsPageLogic>(
            id: DetailsPageLogic.loadingThumbnailsStateId,
            global: false,
            init: logic,
            builder: (_) => LoadingStateIndicator(
              loadingState: state.loadingThumbnailsState,
              errorTapCallback: logic.loadMoreThumbnails,
            ),
          ).marginOnly(bottom: 200, top: 20);
        },
      ),
    );
  }
}
