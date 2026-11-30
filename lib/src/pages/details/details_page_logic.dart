import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:clipboard/clipboard.dart';
import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/login_required_logic_mixin.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:jhentai/src/widget/eh_add_tag_dialog.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_torrents_dialog.dart';
import 'package:jhentai/src/widget/eh_archive_dialog.dart';
import 'package:jhentai/src/widget/eh_favorite_dialog.dart';
import 'package:jhentai/src/widget/eh_rating_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_stat_dialog.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:share_plus/share_plus.dart';

import '../../enum/config_enum.dart';
import '../../exception/eh_site_exception.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../mixin/update_global_gallery_status_logic_mixin.dart';
import '../../model/gallery_detail.dart';
import '../../model/gallery_image.dart';
import '../../model/gallery_image_page_url.dart';
import '../../model/gallery_read_progress.dart';
import '../../model/gallery_metadata.dart';
import '../../model/gallery_note.dart';
import '../../model/search_config.dart';
import '../../model/tag_set.dart';
import '../../model/thumbnail_group.dart';
import '../../service/favorite_write_service.dart';
import '../../service/history_service.dart';
import '../../service/gallery_download/download_path_resolver.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/local_config_service.dart';
import '../../service/read_later_service.dart';
import '../../service/storage_service.dart';
import '../../setting/read_setting.dart';
import '../../setting/site_setting.dart';
import '../../utils/process_util.dart';
import '../../utils/route_util.dart';
import '../../utils/search_util.dart';
import '../../utils/toast_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/eh_download_dialog.dart';
import '../../widget/eh_download_hh_dialog.dart';
import '../../widget/eh_gallery_history_dialog.dart';
import '../../widget/eh_tag_bottom_sheet.dart';
import '../../widget/eh_tag_dialog.dart';
import '../../widget/jump_page_dialog.dart';
import '../../widget/re_unlock_dialog.dart';
import 'details_page_state.dart';
import 'gallery_detail_loader.dart';

class DetailsPageArgument {
  final GalleryUrl galleryUrl;

  final Gallery? gallery;

  final GalleryDetailsResponse? detailsPageInfo;

  const DetailsPageArgument({required this.galleryUrl, this.gallery, this.detailsPageInfo});

  @override
  String toString() {
    return 'DetailsPageArgument{galleryUrl: $galleryUrl, gallery: $gallery, detailsPageInfo: $detailsPageInfo}';
  }
}

class ReadLaterDetailsPageArgument extends DetailsPageArgument {
  final ReadLaterEntry entry;

  ReadLaterDetailsPageArgument(this.entry) : super(galleryUrl: entry.galleryUrl);
}

typedef LinkedGalleryPage = ({
  GalleryImagePageUrl page,
  GalleryDownloadInfo? download,
});

/// Relayout can rebuild the detail route with the same arguments. Consume its page only once.
class LinkedDetailsPageArgument extends DetailsPageArgument {
  LinkedGalleryPage? pendingRead;
  bool _claimed = false;

  LinkedDetailsPageArgument(GalleryImagePageUrl link, GalleryUrl source, GalleryDetailsResponse info, {GalleryDownloadInfo? download})
      : pendingRead = (page: link, download: download),
        super(galleryUrl: source, detailsPageInfo: info);
}

class DetailsPageLogic extends GetxController with LoginRequiredMixin, Scroll2TopLogicMixin, UpdateGlobalGalleryStatusLogicMixin {
  static const String galleryId = 'galleryId';
  static const String uploaderId = 'uploaderId';
  static const String detailsId = 'detailsId';
  static const String metadataId = 'metadataId';
  static const String languageId = 'languageId';
  static const String pageCountId = 'pageCountId';
  static const String ratingId = 'ratingId';
  static const String favoriteId = 'favoriteId';
  static const String readButtonId = 'readButtonId';
  static const String thumbnailsId = 'thumbnailsId';
  static const String thumbnailId = 'thumbnailId';
  static const String loadingStateId = 'fullPageLoadingStateId';
  static const String loadingThumbnailsStateId = 'loadingThumbnailsStateId';

  /// there may be more than one DetailsPages in route stack at same time, eg: tap a link in a comment.
  /// use this param as a 'tag' to get target [DetailsPageLogic] and [DetailsPageState].
  static final List<DetailsPageLogic> _stack = <DetailsPageLogic>[];

  static DetailsPageLogic? get current => _stack.isEmpty ? null : _stack.last;

  final DetailsPageState state = DetailsPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  DetailsPageLogic() {
    _stack.add(this);
  }

  DetailsPageLogic.preview();

  ModalRoute<dynamic>? _route;
  ReadLaterEntry? _readLaterEntry;
  CancelToken? _readLaterLoad;
  Future<void>? _readLaterWrite;
  CancelToken? _favoriteOperation;
  ({FavoriteWriteItem item, FavoriteSession session})? _confirmedFavorite;
  GalleryDownloadInfo? _retainedDownload;
  int _readRequest = 0;

  bool get openedFromReadLater => _readLaterEntry != null;

  void cancelPendingRead() => _readRequest++;

  void bindRoute(ModalRoute<dynamic> route) {
    if (_route != null) {
      return;
    }
    _route = route;
    final argument = route.settings.arguments as DetailsPageArgument;

    state.galleryUrl = argument.galleryUrl;
    final listing = argument.gallery;
    state.gallery = listing?.galleryUrl.url == argument.galleryUrl.url ? listing : null;
    state.galleryDetails = argument.detailsPageInfo?.galleryDetails;
    state.apikey = argument.detailsPageInfo?.apikey;
    if (argument is ReadLaterDetailsPageArgument) {
      _readLaterEntry = argument.entry;
      _readLaterLoad = CancelToken();
    }
  }

  @override
  void onReady() async {
    super.onReady();

    final route = _route;
    if (route == null || isClosed) {
      return;
    }
    final download = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid];
    if (download != null) {
      _retainDownload(download);
    }

    final argument = route.settings.arguments;
    if (argument is LinkedDetailsPageArgument && !argument._claimed && route.isActive) {
      final pending = argument.pendingRead;
      argument._claimed = true;
      try {
        if (pending != null && isRouteVisible(route)) {
          if (identical(pending.download, download)) {
            await _openReader(forceIndex: pending.page.pageNo - 1, linked: pending);
          } else {
            _showPageUnavailable(pending.page.pageNo);
          }
        }
      } finally {
        argument.pendingRead = null;
        updateSafely([thumbnailsId]);
      }
      return;
    }

    if (download != null) {
      await download.ensureImagesLoaded();
    }
    if (!isClosed && (state.galleryDetails == null || state.apikey == null)) {
      getDetails();
    }
  }

  // Keep the selected task resident for this detail and its thumbnail page, including after a same-GID replacement.
  void _retainDownload(GalleryDownloadInfo download) {
    if (identical(_retainedDownload, download)) {
      return;
    }
    _retainedDownload?.releaseImages(owner: runtimeType.toString());
    _retainedDownload = download;
    download.retainImages(owner: runtimeType.toString());
  }

  Future<void> loadThumbnailImages(GalleryDownloadInfo download) {
    _retainDownload(download);
    return download.ensureImagesLoaded();
  }

  @override
  void onClose() {
    _readLaterLoad?.cancel();
    _favoriteOperation?.cancel();
    _retainedDownload?.releaseImages(owner: runtimeType.toString());
    super.onClose();
    _stack.remove(this);
  }

  String get mainTitleText {
    final title = state.gallery?.title;
    if (title != null) {
      return title;
    }

    final details = state.galleryDetails;
    final metadata = state.galleryMetadata;
    final fallback = _readLaterEntry?.title ?? '';
    if (SiteSetting.preferJapaneseTitle.isTrue) {
      return details?.japaneseTitle ?? details?.rawTitle ?? metadata?.japaneseTitle ?? metadata?.title ?? fallback;
    }
    return details?.rawTitle ?? details?.japaneseTitle ?? metadata?.title ?? metadata?.japaneseTitle ?? fallback;
  }

  Future<bool> isSavedForLater(String url) async {
    await _readLaterWrite;
    return readLaterService.contains(url);
  }

  void changeReadLater(String url, String title, {required bool save}) {
    final route = _route;
    if (_readLaterWrite != null || route == null || !isRouteVisible(route) || state.galleryUrl.url != url) {
      return;
    }

    Future<void> write() async {
      String feedback;
      try {
        if (save) {
          await readLaterService.add(galleryUrl: url, title: title);
        } else {
          await readLaterService.remove(url);
        }
        feedback = save ? 'inReadLater' : 'notInReadLater';
      } catch (_) {
        feedback = 'readLaterUpdateFailed';
      }
      if (!isClosed && isRouteVisible(route) && state.galleryUrl.url == url) {
        toast(feedback.tr);
      }
    }

    _readLaterWrite = write().whenComplete(() => _readLaterWrite = null);
  }

  String get uploader => state.galleryDetails?.uploader ?? state.gallery?.uploader ?? state.galleryMetadata?.uploader ?? '';

  Future<void> getDetails({bool refreshPageImmediately = true, bool useCacheIfAvailable = true}) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    state.loadingState = LoadingState.loading;
    if (refreshPageImmediately) {
      updateSafely([loadingStateId]);
    }

    log.info('Get gallery details:${state.galleryUrl.url}');

    ({GalleryDetail galleryDetails, String apikey})? detailPageInfo;
    try {
      detailPageInfo = await _getDetailsWithRedirectAndFallback(useCache: useCacheIfAvailable);
    } on DioException catch (e) {
      if (_readLaterLoad?.isCancelled == true) {
        return;
      }
      log.error('Get Gallery Detail Failed', e.errorMsg, e.stackTrace);
      return _detailLoadFailed(e.errorMsg ?? '', refreshPageImmediately);
    } on EHSiteException catch (e) {
      if (e.type == EHSiteExceptionType.galleryDeleted && _readLaterEntry == null) {
        return _handleGalleryDeleted(refreshPageImmediately, e);
      }

      log.error('Get Gallery Detail Failed', e.message);
      return _detailLoadFailed(e.message, refreshPageImmediately);
    } catch (e, s) {
      log.error('Get Gallery Detail Failed', e, s);
      return _detailLoadFailed(e.toString(), refreshPageImmediately);
    }

    if (_readLaterEntry != null && (isClosed || _route?.isActive != true)) {
      return;
    }

    state.galleryDetails = detailPageInfo.galleryDetails;
    state.apikey = detailPageInfo.apikey;
    state.nextPageIndexToLoadThumbnails = 1;
    state.additionalThumbnails.clear();
    state.loadingThumbnailsState = LoadingState.idle;

    await tagTranslationService.translateTagsIfNeeded(state.galleryDetails!.tags);

    colorWatchedTags(state.galleryDetails!.tags);

    state.galleryDetails!.comments = await localBlockRuleService.executeRules(state.galleryDetails!.comments);

    state.loadingState = LoadingState.success;
    updateSafely(_judgeUpdateIds());

    SchedulerBinding.instance.scheduleTask(
      () => historyService.record(galleryDetail2GalleryHistoryModel(state.galleryDetails!)),
      Priority.animation,
    );
    SchedulerBinding.instance.scheduleTask(
      () => GalleryDao.updateGalleryTags(state.galleryDetails!.galleryUrl.gid, tagMap2TagString(state.galleryDetails!.tags)),
      Priority.animation,
    );
    SchedulerBinding.instance.scheduleTask(
      () => ArchiveDao.updateArchiveTags(state.galleryDetails!.galleryUrl.gid, tagMap2TagString(state.galleryDetails!.tags)),
      Priority.animation,
    );
  }

  void _detailLoadFailed(String message, bool refreshPageImmediately) {
    if (_readLaterEntry != null && state.galleryDetails == null) {
      state.errorMessage = message.isEmpty ? 'getGalleryDetailFailed'.tr : message;
    } else if (_readLaterEntry == null || (!isClosed && isRouteVisible(_route!))) {
      snack('getGalleryDetailFailed'.tr, message, isShort: true);
    }
    state.loadingState = LoadingState.error;
    if (refreshPageImmediately) {
      updateSafely([loadingStateId]);
    }
  }

  Future<void> _handleGalleryDeleted(bool refreshPageImmediately, EHSiteException exception) async {
    log.trace('Gallery deleted: ${state.galleryUrl.url}, try to get metadata');

    try {
      state.galleryMetadata = await ehRequest.requestGalleryMetadata<GalleryMetadata>(
        gid: state.galleryUrl.gid,
        token: state.galleryUrl.token,
        parser: EHSpiderParser.galleryMetadataJson2GalleryMetadata,
      );
    } on DioException catch (e) {
      log.error('Get Gallery Metadata Failed', e.errorMsg);
      snack('getGalleryDetailFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = LoadingState.error;
      if (refreshPageImmediately) {
        updateSafely([loadingStateId]);
      }
      return;
    } on EHSiteException catch (e) {
      log.error('Get Gallery Metadata Failed', e.message);
      snack('getGalleryDetailFailed'.tr, e.message, isShort: true);
      state.loadingState = LoadingState.error;
      if (refreshPageImmediately) {
        updateSafely([loadingStateId]);
      }
      return;
    } catch (e, s) {
      log.error('Get Gallery Metadata Failed', e, s);
      snack('getGalleryDetailFailed'.tr, e.toString(), isShort: true);
      state.loadingState = LoadingState.error;
      if (refreshPageImmediately) {
        updateSafely([loadingStateId]);
      }
      return;
    }

    state.copyRighter = exception.message;
    state.nextPageIndexToLoadThumbnails = 1;

    state.loadingState = LoadingState.success;
    updateSafely(_judgeUpdateIds4MetaData());
  }

  Future<void> loadMoreThumbnails() async {
    final route = _route;
    final argument = route?.settings.arguments;
    // A short preview can lay out its last tile while the linked reader is opening above it.
    if (route != null && (!isRouteVisible(route) || (argument is LinkedDetailsPageArgument && argument.pendingRead != null))) {
      return;
    }
    final gallery = state.galleryDetails;
    if (gallery == null || state.loadingThumbnailsState == LoadingState.loading || state.loadingThumbnailsState == LoadingState.noMore) {
      return;
    }

    /// no more thumbnails
    if (state.nextPageIndexToLoadThumbnails >= gallery.thumbnailsPageCount) {
      state.loadingThumbnailsState = LoadingState.noMore;
      updateSafely([loadingThumbnailsStateId]);
      return;
    }

    state.loadingThumbnailsState = LoadingState.loading;
    updateSafely([loadingThumbnailsStateId]);

    final index = state.nextPageIndexToLoadThumbnails;
    ThumbnailGroup group;
    try {
      final cached = gallery.thumbnailGroup(index);
      if (cached != null) {
        group = cached;
      } else {
        final response = await ehRequest.requestDetailPage(
          galleryUrl: gallery.galleryUrl.url,
          thumbnailsPageIndex: index,
          parser: EHSpiderParser.detailPage2RangeAndThumbnails,
        );
        if (isClosed || !identical(gallery, state.galleryDetails)) {
          return;
        }
        group = gallery.rememberThumbnailGroup(index, response);
      }
    } catch (error, stack) {
      if (isClosed || !identical(gallery, state.galleryDetails)) {
        return;
      }
      final message = switch (error) {
        DioException e => e.errorMsg ?? '',
        EHSiteException e => e.message,
        _ => error.toString(),
      };
      log.error('failToGetThumbnails'.tr, error, stack);
      snack('failToGetThumbnails'.tr, message, isShort: true);
      state.loadingThumbnailsState = LoadingState.error;
      updateSafely([loadingThumbnailsStateId]);
      return;
    }

    if (group.images.isEmpty) {
      state.loadingThumbnailsState = LoadingState.noMore;
      updateSafely([loadingThumbnailsStateId]);
      return;
    }
    state.additionalThumbnails.addAll(group.images);
    state.nextPageIndexToLoadThumbnails++;

    state.loadingThumbnailsState = state.nextPageIndexToLoadThumbnails >= gallery.thumbnailsPageCount ? LoadingState.noMore : LoadingState.idle;
    updateSafely([thumbnailsId, loadingThumbnailsStateId]);
  }

  Future<void> handleRefresh() async {
    return getDetails(refreshPageImmediately: false, useCacheIfAvailable: false);
  }

  Future<void> handleTapDownload() async {
    GalleryDownloadInfo? galleryDownloadedData = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid];
    GalleryDownloadProgress? downloadProgress = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid]?.downloadProgress;

    /// new download
    if (galleryDownloadedData == null || downloadProgress == null) {
      final choices = downloadSetting.captureGalleryDownloadGroups(galleryDownloadService.allGroups);
      ({String group, bool downloadOriginalImage})? result = await Get.dialog(
        EHDownloadDialog(
          title: 'chooseGroup'.tr,
          currentGroup: choices.initialGroup,
          candidates: choices.groups,
          showDownloadOriginalImageCheckBox: userSetting.hasLoggedIn(),
          downloadOriginalImage: downloadSetting.downloadOriginalImageByDefault.value,
          preferredGroups: downloadSetting.preferredGalleryGroups,
        ),
      );

      if (result == null) {
        return;
      }

      if (state.gallery == null && state.galleryDetails == null) {
        return;
      }

      GalleryDownloadRequest galleryDownloadRequest = GalleryDownloadRequest(
        gid: state.galleryDetails?.galleryUrl.gid ?? state.gallery!.galleryUrl.gid,
        token: state.galleryDetails?.galleryUrl.token ?? state.gallery!.galleryUrl.token,
        title: mainTitleText,
        category: state.galleryDetails?.category ?? state.gallery!.category,
        pageCount: state.galleryDetails?.pageCount ?? state.gallery!.pageCount!,
        galleryUrl: state.galleryDetails?.galleryUrl.url ?? state.gallery!.galleryUrl.url,
        uploader: state.galleryDetails?.uploader ?? state.gallery?.uploader,
        publishTime: state.galleryDetails?.publishTime ?? state.gallery!.publishTime,
        downloadOriginalImage: result.downloadOriginalImage,
        group: result.group,
        tags: state.galleryDetails != null ? tagMap2TagString(state.galleryDetails!.tags) : tagMap2TagString(state.gallery!.tags),
        tagRefreshTime: DateTime.now().toString(),
      );
      final submission = await galleryDownloadService.downloadGallery(galleryDownloadRequest, confirmedGroup: choices.confirm(result.group));
      if (submission.status == GalleryEnqueueResult.queued) {
        updateGalleryDownloadBadges();
        toast('${'beginToDownload'.tr}： ${galleryDownloadRequest.gid}', isCenter: false);
      }
      return;
    }

    if (downloadProgress.downloadStatus == DownloadStatus.paused) {
      galleryDownloadService.resumeDownloadGallery(galleryDownloadedData);
      toast('${'resume'.tr}： ${state.galleryUrl.gid}', isCenter: false);
      return;
    } else if (downloadProgress.downloadStatus == DownloadStatus.downloading) {
      galleryDownloadService.pauseDownloadGallery(galleryDownloadedData);
      toast('${'pause'.tr}： ${state.galleryUrl.gid}', isCenter: false);
    } else if (downloadProgress.downloadStatus == DownloadStatus.downloaded && state.galleryDetails?.newVersionGalleryUrl == null) {
      goToReadPage();
    } else if (downloadProgress.downloadStatus == DownloadStatus.downloaded && state.galleryDetails?.newVersionGalleryUrl != null) {
      galleryDownloadService.updateGallery(galleryDownloadedData, state.galleryDetails!.newVersionGalleryUrl!);
      toast('${'update'.tr}： ${state.galleryUrl.gid}', isCenter: false);
    }
  }

  GalleryDetail? get _sourceFavoriteDetails {
    final details = state.galleryDetails;
    if (UIConfig.isMacOS && (state.contentUrl.url != state.galleryUrl.url || details?.galleryUrl.url != state.galleryUrl.url)) {
      return null;
    }
    return details;
  }

  ({int? index, String? name}) get displayedFavorite {
    final details = _sourceFavoriteDetails;
    final listing = state.gallery;
    final confirmed = _confirmedFavorite;
    if (details == null && listing == null && confirmed != null && ehRequest.favoriteSession == confirmed.session) {
      return (index: confirmed.item.category, name: confirmed.item.categoryName);
    }
    return (index: details?.favoriteTagIndex ?? listing?.favoriteTagIndex, name: details?.favoriteTagName ?? listing?.favoriteTagName);
  }

  Future<void> handleTapFavorite({required bool useDefault}) async {
    if (!checkLogin()) {
      return;
    }

    if (state.favoriteState == LoadingState.loading) {
      return;
    }

    if (!favoriteSetting.inited) {
      favoriteSetting.fetchDataFromEH();
    }

    final currentFavIndex = displayedFavorite.index;

    if (UIConfig.isMacOS) {
      return _handleMacFavorite(useDefault: useDefault, currentCategory: currentFavIndex);
    }

    ({bool isDelete, int favIndex, String note, bool remember}) operation;
    if (useDefault && userSetting.defaultFavoriteIndex.value != null) {
      state.favoriteState = LoadingState.loading;
      updateSafely([favoriteId]);

      /// need to get current favorite note if we have favorite this gallery and we are not unfavoriting it.
      GalleryNote? galleryNote;
      if (currentFavIndex != null && currentFavIndex != userSetting.defaultFavoriteIndex.value) {
        log.info('Get gallery favorite info: ${state.galleryUrl.gid}');
        try {
          galleryNote = await ehRequest.requestPopupPage<GalleryNote>(
            state.galleryUrl.gid,
            state.galleryUrl.token,
            'addfav',
            EHSpiderParser.favoritePopup2GalleryNote,
          );
        } on DioException catch (e) {
          log.error('getGalleryFavoriteInfoFailed'.tr, e.errorMsg);
          snack('getGalleryFavoriteInfoFailed'.tr, e.errorMsg ?? '', isShort: true);
          state.favoriteState = LoadingState.error;
          updateSafely([favoriteId]);
          return;
        } on EHSiteException catch (e) {
          log.error('getGalleryFavoriteInfoFailed'.tr, e.message);
          snack('getGalleryFavoriteInfoFailed'.tr, e.message, isShort: true);
          state.favoriteState = LoadingState.error;
          updateSafely([favoriteId]);
          return;
        } catch (e, s) {
          log.error('getGalleryFavoriteInfoFailed'.tr, e, s);
          snack('getGalleryFavoriteInfoFailed'.tr, e.toString(), isShort: true);
          state.favoriteState = LoadingState.error;
          updateSafely([favoriteId]);
          return;
        }
      }

      operation = (
        isDelete: currentFavIndex == userSetting.defaultFavoriteIndex.value,
        favIndex: userSetting.defaultFavoriteIndex.value!,
        note: galleryNote?.note ?? '',
        remember: false,
      );
    } else {
      /// we need to get current favorite note after opening the dialog if we have favorite this gallery.
      ({bool isDelete, int favIndex, String note, bool remember})? result = await Get.dialog(
        EHFavoriteDialog(
          selectedIndex: currentFavIndex,
          needInitNote: currentFavIndex != null,
          initNoteFuture: () => ehRequest.requestPopupPage<GalleryNote>(
            state.galleryUrl.gid,
            state.galleryUrl.token,
            'addfav',
            EHSpiderParser.favoritePopup2GalleryNote,
          ),
        ),
      );

      if (result == null) {
        return;
      }

      operation = result;
      state.favoriteState = LoadingState.loading;
      updateSafely([favoriteId]);
    }

    if (operation.remember == true) {
      userSetting.saveDefaultFavoriteIndex(operation.favIndex);
    }

    log.info('Favorite gallery: ${state.galleryUrl.gid}');

    try {
      if (operation.isDelete) {
        await ehRequest.requestRemoveFavorite(state.galleryUrl.gid, state.galleryUrl.token);
        favoriteSetting.decrementFavByIndex(operation.favIndex);
        state.gallery
          ?..favoriteTagIndex = null
          ..favoriteTagName = null;
        state.galleryDetails
          ?..favoriteTagIndex = null
          ..favoriteTagName = null;
      } else {
        await ehRequest.requestAddFavorite(state.galleryUrl.gid, state.galleryUrl.token, operation.favIndex, operation.note);
        favoriteSetting.incrementFavByIndex(operation.favIndex);
        favoriteSetting.decrementFavByIndex(currentFavIndex);
        state.gallery
          ?..favoriteTagIndex = operation.favIndex
          ..favoriteTagName = favoriteSetting.favoriteTagNames[operation.favIndex];
        state.galleryDetails
          ?..favoriteTagIndex = operation.favIndex
          ..favoriteTagName = favoriteSetting.favoriteTagNames[operation.favIndex];
      }
    } on DioException catch (e) {
      log.error(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e.errorMsg);
      snack(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.favoriteState = LoadingState.error;
      updateSafely([favoriteId]);
      return;
    } on EHSiteException catch (e) {
      log.error(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e.message);
      snack(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e.message, isShort: true);
      state.favoriteState = LoadingState.error;
      updateSafely([favoriteId]);
      return;
    } catch (e, s) {
      log.error(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e, s);
      snack(operation.isDelete ? 'removeFavoriteFailed'.tr : 'favoriteGalleryFailed'.tr, e.toString(), isShort: true);
      state.favoriteState = LoadingState.error;
      updateSafely([favoriteId]);
      return;
    }

    removeCache();

    state.favoriteState = LoadingState.idle;
    updateSafely([favoriteId]);

    updateGlobalGalleryStatus();

    toast(
      operation.isDelete ? 'removeFavoriteSuccess'.tr : 'favoriteGallerySuccess'.tr,
      isCenter: false,
    );
  }

  Future<void> _handleMacFavorite({required bool useDefault, required int? currentCategory}) async {
    if (_favoriteOperation != null) {
      return;
    }
    final service = ehRequest.favoriteWrites;
    final session = service.currentSession;
    if (session == null) {
      toast('needLoginToOperate'.tr);
      return;
    }
    final gallery = state.galleryUrl;
    final route = _route;
    bool sameGallery() => !isClosed && state.galleryUrl.url == gallery.url;
    bool visible() => sameGallery() && (route == null || isRouteVisible(route));
    final token = _favoriteOperation = CancelToken();
    var removing = false;
    try {
      final FavoriteWriteItem item;
      final pending = service.pendingVerification(session, gallery);
      if (pending != null) {
        state.favoriteState = LoadingState.loading;
        updateSafely([favoriteId]);
        item = await service.verify(pending, cancelToken: token);
      } else {
        final FavoriteWriteAction action;
        final defaultCategory = userSetting.defaultFavoriteIndex.value;
        var remember = false;
        int chosenCategory;
        if (useDefault && defaultCategory != null) {
          removing = currentCategory == defaultCategory;
          chosenCategory = defaultCategory;
          action = removing
              ? FavoriteWriteAction.remove(confirmed: true, expectedCategory: defaultCategory)
              : FavoriteWriteAction.setCategory(defaultCategory);
        } else {
          String? sourceNote;
          // Populate the chooser from the source when only the mirror has supplied a favorite.
          if (currentCategory == null && state.galleryDetails != null && _sourceFavoriteDetails == null) {
            state.favoriteState = LoadingState.loading;
            updateSafely([favoriteId]);
            final popup = await service.readPopup(session, gallery, cancelToken: token);
            if (!visible() || service.currentSession != session) {
              return;
            }
            currentCategory = popup.category;
            sourceNote = popup.note;
          }
          var originalNote = '';
          final choice = await Get.dialog<({bool isDelete, int favIndex, String note, bool remember})>(
            EHFavoriteDialog(
              selectedIndex: currentCategory,
              needInitNote: currentCategory != null,
              initNoteFuture: () async {
                originalNote = sourceNote ?? await service.readNote(session, gallery, cancelToken: token);
                return GalleryNote(note: originalNote);
              },
            ),
          );
          if (choice == null || !visible() || service.currentSession != session) {
            return;
          }
          removing = choice.isDelete;
          chosenCategory = choice.favIndex;
          remember = choice.remember;
          action = removing
              ? FavoriteWriteAction.remove(confirmed: true, expectedCategory: chosenCategory)
              : FavoriteWriteAction.setCategory(
                  chosenCategory,
                  noteEdit: choice.note == originalNote ? null : (original: originalNote, replacement: choice.note),
                );
        }

        if (remember) {
          userSetting.saveDefaultFavoriteIndex(chosenCategory);
        }
        state.favoriteState = LoadingState.loading;
        updateSafely([favoriteId]);
        item = (await service.change(
          [gallery],
          session: session,
          action: action,
          cancelToken: token,
          canStart: visible,
        )).items.single;
      }
      if (!sameGallery() || service.currentSession != session) {
        return;
      }
      if (item.canVerify) {
        _confirmedFavorite = null;
      }
      if (item.isConfirmed) {
        _confirmedFavorite = (item: item, session: session);
        state.gallery
          ?..favoriteTagIndex = item.category
          ..favoriteTagName = item.categoryName;
        _sourceFavoriteDetails
          ?..favoriteTagIndex = item.category
          ..favoriteTagName = item.categoryName;
        updateGlobalGalleryStatus();
        if (visible()) {
          toast((item.category == null ? 'removeFavoriteSuccess' : 'favoriteGallerySuccess').tr, isCenter: false);
        }
      } else if (visible() && item.issue != FavoriteWriteIssue.cancelled) {
        _showFavoriteFailure(item.issue, removing: removing, needsVerification: item.canVerify);
      }
    } on FavoriteRequestFailure catch (failure) {
      if (visible() && service.currentSession == session && failure.issue != FavoriteWriteIssue.cancelled) {
        _showFavoriteFailure(failure.issue, removing: removing);
      }
    } finally {
      token.cancel();
      _favoriteOperation = null;
      if (!isClosed && state.favoriteState == LoadingState.loading) {
        state.favoriteState = LoadingState.idle;
      }
      updateSafely([favoriteId]);
    }
  }

  void _showFavoriteFailure(FavoriteWriteIssue? issue, {required bool removing, bool needsVerification = false}) {
    state.favoriteState = LoadingState.error;
    final reason = switch (issue) {
      _ when needsVerification => 'favoriteWriteUnknown',
      FavoriteWriteIssue.stateChanged => 'favoriteStateChanged',
      FavoriteWriteIssue.authenticationRequired => 'needLoginToOperate',
      FavoriteWriteIssue.sessionChanged || FavoriteWriteIssue.sourceMismatch => 'favoriteSourceChanged',
      _ => 'getGalleryFavoriteInfoFailed',
    };
    snack((removing ? 'removeFavoriteFailed' : 'favoriteGalleryFailed').tr, reason.tr, isShort: true);
  }

  Future<void> handleTapRating() async {
    if (state.apikey == null) {
      return;
    }
    if (state.galleryDetails?.rating == null && state.gallery?.rating == null) {
      return;
    }

    if (!checkLogin()) {
      return;
    }

    double? rating = await Get.dialog(EHRatingDialog(
      rating: state.galleryDetails?.rating ?? state.gallery!.rating,
      hasRated: state.galleryDetails?.hasRated ?? state.gallery!.hasRated,
    ));

    if (rating == null) {
      return;
    }

    log.info('Rate gallery: ${state.galleryUrl.gid}, rating: $rating');

    state.ratingState = LoadingState.loading;
    updateSafely([ratingId]);

    Map<String, dynamic> ratingInfo;
    try {
      ratingInfo = await ehRequest.requestSubmitRating(
        state.galleryUrl.gid,
        state.galleryUrl.token,
        userSetting.ipbMemberId.value!,
        state.apikey!,
        (rating * 2).toInt(),
        EHSpiderParser.galleryRatingResponse2RatingInfo,
      );
    } on DioException catch (e) {
      log.error('ratingFailed'.tr, e.errorMsg);
      snack('ratingFailed'.tr, e.errorMsg ?? '');
      state.ratingState = LoadingState.error;
      updateSafely([ratingId]);
      return;
    } on EHSiteException catch (e) {
      log.error('ratingFailed'.tr, e.message);
      snack('ratingFailed'.tr, e.message);
      state.ratingState = LoadingState.error;
      updateSafely([ratingId]);
      return;
    } on FormatException catch (_) {
      /// expired apikey
      await DetailsPageLogic.current!.handleRefresh();
      return handleTapRating();
    } catch (e, s) {
      log.error('ratingFailed'.tr, e, s);
      snack('ratingFailed'.tr, e.toString());
      state.ratingState = LoadingState.error;
      updateSafely([ratingId]);
      return;
    }

    /// eg: {"rating_avg":0.93000000000000005,"rating_usr":0.5,"rating_cnt":21,"rating_cls":"ir irr"}
    state.gallery?.hasRated = true;
    state.gallery?.rating = ratingInfo['rating_usr'];
    state.galleryDetails?.hasRated = true;
    state.galleryDetails?.rating = ratingInfo['rating_usr'];
    state.galleryDetails?.realRating = ratingInfo['rating_avg'];
    state.galleryDetails?.ratingCount = ratingInfo['rating_cnt'];

    removeCache();

    state.ratingState = LoadingState.idle;
    updateSafely();

    updateGlobalGalleryStatus();

    toast('ratingSuccess'.tr, isCenter: false);
  }

  Future<void> handleTapArchive(BuildContext context) async {
    ArchiveStatus? archiveStatus = archiveDownloadService.archiveDownloadInfos[state.galleryUrl.gid]?.archiveStatus;

    /// new download
    if (archiveStatus == null) {
      if (!userSetting.hasLoggedIn()) {
        showLoginToast();
        return;
      }

      ({bool useBot, bool isOriginal, int size, String group})? result = await Get.dialog(
        EHArchiveDialog(
          title: 'chooseArchive'.tr,
          gid: state.galleryDetails!.galleryUrl.gid,
          token: state.galleryDetails!.galleryUrl.token,
          archivePageUrl: state.galleryDetails!.archivePageUrl,
          currentGroup: downloadSetting.defaultArchiveGroup.value,
          candidates: archiveDownloadService.allGroups,
        ),
      );
      if (result == null) {
        return;
      }

      ArchiveDownloadedData archive = ArchiveDownloadedData(
        gid: state.galleryDetails!.galleryUrl.gid,
        token: state.galleryDetails!.galleryUrl.token,
        title: mainTitleText,
        category: state.galleryDetails!.category,
        pageCount: state.galleryDetails!.pageCount,
        galleryUrl: state.galleryDetails!.galleryUrl.url,
        uploader: state.galleryDetails!.uploader,
        size: result.size,
        coverUrl: state.galleryDetails!.cover.url,
        publishTime: state.galleryDetails!.publishTime,
        archiveStatusCode: ArchiveStatus.unlocking.code,
        archivePageUrl: state.galleryDetails!.archivePageUrl,
        isOriginal: result.isOriginal,
        insertTime: DateTime.now().toString(),
        sortOrder: 0,
        groupName: result.group,
        tags: state.galleryDetails != null ? tagMap2TagString(state.galleryDetails!.tags) : tagMap2TagString(state.gallery!.tags),
        tagRefreshTime: DateTime.now().toString(),
        parseSource: result.useBot ? ArchiveParseSource.bot.code : ArchiveParseSource.official.code,
      );
      archiveDownloadService.downloadArchive(archive);

      updateGalleryDownloadBadges();

      log.info('${'beginToDownloadArchive'.tr}: ${archive.title}');
      toast('${'beginToDownloadArchive'.tr}:  ${archive.title}', isCenter: false);
      return;
    }

    ArchiveDownloadedData archive = archiveDownloadService.archives.firstWhere((a) => a.gid == state.galleryUrl.gid);

    if (archiveStatus == ArchiveStatus.needReUnlock) {
      bool? ok = await showDialog(context: context, builder: (_) => const ReUnlockDialog());
      if (ok ?? false) {
        await archiveDownloadService.cancelArchive(archive.gid);
        await archiveDownloadService.downloadArchive(archive, resume: true, reParse: true);
      }
      return;
    }

    if (archiveStatus == ArchiveStatus.paused) {
      return archiveDownloadService.resumeDownloadArchive(archive.gid);
    }

    if (ArchiveStatus.unlocking.code <= archiveStatus.code && archiveStatus.code < ArchiveStatus.downloaded.code) {
      return archiveDownloadService.pauseDownloadArchive(archive.gid);
    }

    if (archiveStatus == ArchiveStatus.completed) {
      List<GalleryImage> images = await archiveDownloadService.getUnpackedImages(archive.gid);

      ReadDirection? readDirection = isWebtoonGalleryFromTagString(archive.tags) ? ReadDirection.top2bottomList : null;

      toRoute(
        Routes.read,
        arguments: ReadPageInfo(
          mode: ReadMode.archive,
          gid: archive.gid,
          token: archive.token,
          galleryTitle: archive.title,
          galleryUrl: archive.galleryUrl,
          initialIndex: await getReadIndexRecord(images.length),
          pageCount: images.length,
          isOriginal: archive.isOriginal,
          readProgressRecordStorageKey: archive.gid.toString(),
          images: images,
          useSuperResolution: superResolutionService.get(archive.gid, SuperResolutionType.archive) != null,
          readDirection: readDirection,
        ),
      );
    }
  }

  Future<void> handleTapHH() async {
    if (!userSetting.hasLoggedIn()) {
      showLoginToast();
      return;
    }

    String? resolution = await Get.dialog(EHDownloadHHDialog(archivePageUrl: state.galleryDetails!.archivePageUrl));
    if (resolution == null) {
      return;
    }

    log.info('HH Download: ${state.galleryUrl.gid}, resolution: $resolution');

    String result;
    try {
      result = await ehRequest.requestHHDownload(
        url: state.galleryDetails!.archivePageUrl,
        resolution: resolution,
        parser: EHSpiderParser.downloadHHPage2Result,
      );
    } on DioException catch (e) {
      log.error('H@H download error', e.errorMsg);
      snack('failed'.tr, e.errorMsg ?? '');
      return;
    } on EHSiteException catch (e) {
      log.error('H@H download error', e.message);
      snack('failed'.tr, e.message);
      return;
    } catch (e, s) {
      log.error('H@H download error', e, s);
      snack('failed'.tr, e.toString());
      return;
    }

    toast(result, isShort: false);
  }

  void searchSimilar() {
    if (mainTitleText.isEmpty) {
      return;
    }

    newSearch(keyword: 'title:"${(mainTitleText).replaceAll(RegExp(r'\[.*?\]|\(.*?\)|{.*?}'), '').trim()}"', forceNewRoute: true);
  }

  void searchUploader() {
    if (state.galleryDetails?.uploader == null && state.gallery?.uploader == null) {
      return;
    }

    newSearch(keyword: 'uploader:"${state.galleryDetails?.uploader ?? state.gallery!.uploader}"', forceNewRoute: true);
  }

  Future<void> handleTapTorrent() async {
    Get.dialog(EHGalleryTorrentsDialog(gid: state.galleryUrl.gid, token: state.galleryUrl.token));
  }

  Future<void> handleTapStatistic() async {
    Get.dialog(EHGalleryStatDialog(gid: state.galleryUrl.gid, token: state.galleryUrl.token));
  }

  Future<void> handleTapJumpButton() async {
    final gallery = state.galleryDetails;
    if (gallery == null || gallery.pageCount < 1 || gallery.thumbnailsPageCount < 1) {
      return;
    }

    int? pageIndex = await Get.dialog(
      JumpPageDialog(
        totalPageNo: gallery.thumbnailsPageCount,
        currentNo: 1,
      ),
    );

    if (!isClosed && identical(gallery, state.galleryDetails) && pageIndex != null && pageIndex >= 0 && pageIndex < gallery.thumbnailsPageCount) {
      toRoute(Routes.thumbnails, arguments: pageIndex);
    }
  }

  void handleTapHistoryButton(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => EHGalleryHistoryDialog(
        currentGalleryTitle: state.gallery?.title ?? state.galleryDetails?.japaneseTitle ?? state.galleryDetails?.rawTitle ?? '',
        parentUrl: state.galleryDetails?.parentGalleryUrl,
        childrenGalleries: state.galleryDetails?.childrenGalleries,
      ),
    );
  }

  void onCommentVoted(GalleryComment comment, bool isVotingUp, String score) {
    comment.score = score;
    if (isVotingUp) {
      comment.votedUp = !comment.votedUp;
      comment.votedDown = false;
    } else {
      comment.votedDown = !comment.votedDown;
      comment.votedUp = false;
    }

    updateSafely([DetailsPageLogic.detailsId]);

    removeCache();
  }

  Future<void> shareGallery() async {
    final url = state.contentUrl.url;
    log.info('Share gallery:$url');

    if (GetPlatform.isDesktop) {
      await FlutterClipboard.copy(url);
      toast('hasCopiedToClipboard'.tr);
      return;
    }

    Share.share(
      url,
      sharePositionOrigin: Rect.fromLTWH(0, 0, fullScreenWidth, screenHeight * 2 / 3),
    );
  }

  Future<void> handleTapDeleteDownload(BuildContext context, int gid, DownloadPageGalleryType downloadPageGalleryType) async {
    bool isUpdatingDependent = galleryDownloadService.isUpdatingDependent(gid);

    bool? result = await showDialog(
      context: context,
      builder: (_) => EHDialog(
        title: 'delete'.tr + '?',
        content: isUpdatingDependent ? 'deleteUpdatingDependentHint'.tr : null,
      ),
    );

    if (result == null || !result) {
      return;
    }

    if (downloadPageGalleryType == DownloadPageGalleryType.download) {
      await galleryDownloadService.deleteGalleryByGid(gid);
    }

    if (downloadPageGalleryType == DownloadPageGalleryType.archive) {
      await archiveDownloadService.deleteArchive(gid);
    }

    updateGalleryDownloadBadges();
  }

  void showTagDialog(GalleryTag tag) {
    bool useDialog = GetPlatform.isDesktop ||
        PlatformDispatcher.instance.views.first.physicalSize.width / PlatformDispatcher.instance.views.first.devicePixelRatio >= 600;

    if (useDialog) {
      Get.dialog(EHTagDialog(
        tagData: tag.tagData,
        gid: state.galleryDetails!.galleryUrl.gid,
        token: state.galleryDetails!.galleryUrl.token,
        apikey: state.apikey!,
        voteStatus: tag.voteStatus,
        onTagVoted: (bool isVoted, bool isCancel) => onTagVoted(tag, isVoted, isCancel),
      ));
    } else {
      EHTagBottomSheet.show(
        tagData: tag.tagData,
        gid: state.galleryDetails!.galleryUrl.gid,
        token: state.galleryDetails!.galleryUrl.token,
        apikey: state.apikey!,
        voteStatus: tag.voteStatus,
        onTagVoted: (bool isVoted, bool isCancel) => onTagVoted(tag, isVoted, isCancel),
      );
    }
  }

  Future<void> handleAddTag(BuildContext context) async {
    if (state.galleryDetails == null) {
      return;
    }

    if (!checkLogin()) {
      return;
    }

    String? newTag = await showDialog(context: context, builder: (_) => EHAddTagDialog());
    if (newTag == null) {
      return;
    }

    log.info('Add tag:$newTag');

    toast('${'addTag'.tr}: $newTag');

    String? errMsg;
    try {
      errMsg = await ehRequest.voteTag(
        state.galleryUrl.gid,
        state.galleryUrl.token,
        userSetting.ipbMemberId.value!,
        state.apikey!,
        newTag,
        true,
        parser: EHSpiderParser.voteTagResponse2ErrorMessage,
      );
    } on DioException catch (e) {
      log.error('addTagFailed'.tr, e.errorMsg);
      snack('addTagFailed'.tr, e.errorMsg ?? '');
      return;
    } on EHSiteException catch (e) {
      log.error('addTagFailed'.tr, e.message);
      snack('addTagFailed'.tr, e.message);
      return;
    } catch (e, s) {
      log.error('addTagFailed'.tr, e, s);
      snack('addTagFailed'.tr, e.toString());
      return;
    }

    if (!isEmptyOrNull(errMsg)) {
      snack('addTagFailed'.tr, errMsg!, isShort: true);
      return;
    } else {
      toast('addTagSuccess'.tr);
      removeCache();
    }
  }

  void onTagVoted(GalleryTag tag, bool isVoted, bool isCancel) {
    if (isCancel) {
      tag.voteStatus = EHTagVoteStatus.none;
    } else if (tag.voteStatus == EHTagVoteStatus.none) {
      tag.voteStatus = isVoted ? EHTagVoteStatus.up : EHTagVoteStatus.down;
    } else if (tag.voteStatus == EHTagVoteStatus.up) {
      tag.voteStatus = isVoted ? EHTagVoteStatus.up : EHTagVoteStatus.none;
    } else if (tag.voteStatus == EHTagVoteStatus.down) {
      tag.voteStatus = isVoted ? EHTagVoteStatus.none : EHTagVoteStatus.down;
    }

    updateSafely([detailsId]);
    removeCache();
  }

  Future<void> blockUser(GalleryComment comment) async {
    await localBlockRuleService.upsertBlockRule(
      LocalBlockRule(
        groupId: newUUID(),
        target: LocalBlockTargetEnum.comment,
        attribute: LocalBlockAttributeEnum.userName,
        pattern: LocalBlockPatternEnum.equal,
        expression: comment.username!,
      ),
    );
    if (comment.userId != null) {
      await localBlockRuleService.upsertBlockRule(
        LocalBlockRule(
          groupId: newUUID(),
          target: LocalBlockTargetEnum.comment,
          attribute: LocalBlockAttributeEnum.userId,
          pattern: LocalBlockPatternEnum.equal,
          expression: comment.userId!.toString(),
        ),
      );
    }

    state.galleryDetails!.comments = await localBlockRuleService.executeRules(state.galleryDetails!.comments);
    updateSafely([detailsId]);
    toast('success'.tr);
  }

  Future<void> blockUploader(String uploader) async {
    await localBlockRuleService.upsertBlockRule(
      LocalBlockRule(
        groupId: newUUID(),
        target: LocalBlockTargetEnum.gallery,
        attribute: LocalBlockAttributeEnum.uploader,
        pattern: LocalBlockPatternEnum.equal,
        expression: uploader,
      ),
    );
    toast('success'.tr);
  }

  Future<void> blockTitle(String title) async {
    String expression = title.trim();
    if (expression.isEmpty) {
      return;
    }

    LocalBlockRule rule = LocalBlockRule(
      groupId: newUUID(),
      target: LocalBlockTargetEnum.gallery,
      attribute: LocalBlockAttributeEnum.title,
      pattern: LocalBlockPatternEnum.like,
      expression: expression,
    );

    try {
      ({bool success, bool inserted, String? msg}) result = await localBlockRuleService.insertBlockRuleIfAbsent(rule);
      if (!result.success) {
        snack('configureBlockRuleFailed'.tr, result.msg ?? '');
      } else if (result.inserted) {
        toast('success'.tr);
      } else {
        toast('blockRuleAlreadyExists'.tr);
      }
    } catch (e, stack) {
      log.error('Block title failed, expression:$expression', e, stack);
      snack('configureBlockRuleFailed'.tr, e.toString());
    }
  }

  Future<void> handleResetReadProgress() async {
    await readProgressService.deleteReadProgress(state.galleryUrl.gid.toString());
    updateSafely([readButtonId]);
    toast('success'.tr);
  }

  Future<void> blockGallery() async {
    await localBlockRuleService.upsertBlockRule(
      LocalBlockRule(
        groupId: newUUID(),
        target: LocalBlockTargetEnum.gallery,
        attribute: LocalBlockAttributeEnum.gid,
        pattern: LocalBlockPatternEnum.equal,
        expression: state.galleryUrl.gid.toString(),
      ),
    );
    toast('blockGallerySuccess'.tr);
  }

  int? get _detailPageCount => state.galleryDetails?.pageCount ?? state.gallery?.pageCount ?? state.galleryMetadata?.pageCount;

  bool get canRead => (_detailPageCount ?? 0) > 0;

  Future<void> goToReadPage([int? forceIndex, List<NumberedThumbnail>? thumbnails]) => _openReader(forceIndex: forceIndex, thumbnails: thumbnails);

  Future<void> _openReader({int? forceIndex, LinkedGalleryPage? linked, List<NumberedThumbnail>? thumbnails}) async {
    final link = linked?.page;
    // The thumbnail browser belongs to this detail but has its own navigation lifetime.
    final top = currentRightRoute;
    final source = link == null && forceIndex != null && top?.settings.name == Routes.thumbnails ? top : _route;
    if (source == null || !isRouteVisible(source)) {
      return;
    }
    final request = ++_readRequest;
    final detailCount = _detailPageCount ?? 0;
    if (forceIndex != null && (forceIndex < 0 || forceIndex >= detailCount)) {
      _showPageUnavailable(forceIndex + 1);
      return;
    }
    final selectedDownload = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid];
    // A thumbnail outside a shorter local edition can still open the named online page.
    final gallery = link == null && forceIndex != null && selectedDownload != null && forceIndex >= selectedDownload.pageCount ? null : selectedDownload;
    final count = gallery?.pageCount ?? detailCount;
    if (link != null && (link.gid != state.galleryUrl.gid || link.pageNo > count || (gallery != null && gallery.token != state.galleryUrl.token))) {
      _showPageUnavailable(link.pageNo);
      return;
    }
    if (detailCount <= 0 || count <= 0) {
      return;
    }

    // An external viewer opens the directory and cannot select the page named by a link.
    if (forceIndex == null && gallery != null && readSetting.useThirdPartyViewer.isTrue && readSetting.thirdPartyViewerPath.value != null) {
      openThirdPartyViewer(DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery.toGalleryDownloadedData()));
      return;
    }

    final stopWatching = RouteDepartureObserver.watch(source, cancelPendingRead);
    try {
      if (gallery != null) {
        _retainDownload(gallery);
        if (gallery.images == null) {
          await gallery.ensureImagesLoaded();
        }
      }
      final available = link == null || gallery == null || await _downloadHasLinkedPage(gallery, link);
      final index = forceIndex ?? await getReadIndexRecord(count);
      final previousReader = FullScreenPageObserver.readerClosed;
      if (previousReader != null) {
        await previousReader;
      }
      if (isClosed || request != _readRequest || !isRouteVisible(source)) {
        return;
      }
      if (!available || !identical(selectedDownload, galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid])) {
        if (forceIndex != null) {
          _showPageUnavailable(forceIndex + 1);
        }
        return;
      }
      toRoute(
        Routes.read,
        arguments: ReadPageInfo(
          mode: gallery == null ? ReadMode.online : ReadMode.downloaded,
          gid: state.galleryUrl.gid,
          downloadGallery: gallery,
          token: gallery?.token ?? state.galleryUrl.token,
          galleryTitle: gallery?.title ?? mainTitleText,
          galleryUrl: gallery?.galleryUrl ?? state.contentUrl.url,
          initialIndex: index,
          pageCount: count,
          thumbnailGroups: gallery == null ? state.galleryDetails?.thumbnailGroups : null,
          resolvedThumbnails: thumbnails,
          readProgressRecordStorageKey: state.galleryUrl.gid.toString(),
          useSuperResolution: gallery != null && superResolutionService.get(gallery.gid, SuperResolutionType.gallery) != null,
          readDirection: _detectWebtoonReadDirection(),
        ),
      )?.whenComplete(() => Future.delayed(const Duration(milliseconds: 800))).whenComplete(() => updateSafely([readButtonId, thumbnailsId]));
    } finally {
      stopWatching();
    }
  }

  Future<bool> _downloadHasLinkedPage(GalleryDownloadInfo gallery, GalleryImagePageUrl link) async {
    final index = link.pageNo - 1;
    final thumbnail = gallery.imageHrefs.elementAtOrNull(index);
    if (thumbnail != null && !link.matchesThumbnail(thumbnail)) {
      return false;
    }
    final image = gallery.images?.elementAtOrNull(index);
    final hash = image?.imageHash;
    if (hash != null && hash.isNotEmpty && GalleryImagePageUrl.tokenFromHash(hash) != link.imageToken) {
      return false;
    }
    if (image == null) {
      return gallery.downloadProgress.downloadStatus != DownloadStatus.downloaded;
    }
    if (image.downloadStatus != DownloadStatus.downloaded) {
      return true;
    }
    final path = image.path;
    if (path == null) {
      return false;
    }
    final stat = await FileStat.stat(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(path));
    return stat.type == FileSystemEntityType.file && stat.size > 0;
  }

  void _showPageUnavailable(int pageNo) {
    snack('failed'.tr, 'linkedPageUnavailable'.trParams({'page': '$pageNo'}));
  }

  ReadDirection? _detectWebtoonReadDirection() {
    if (state.galleryDetails != null) {
      if (isWebtoonGallery(state.galleryDetails!.tags)) {
        return ReadDirection.top2bottomList;
      }
      return null;
    }
    if (state.gallery != null) {
      if (isWebtoonGallery(state.gallery!.tags)) {
        return ReadDirection.top2bottomList;
      }
      return null;
    }
    if (state.galleryMetadata != null) {
      if (isWebtoonGallery(state.galleryMetadata!.tags)) {
        return ReadDirection.top2bottomList;
      }
      return null;
    }
    return null;
  }

  Future<int> getReadIndexRecord([int? pageCount]) async {
    final gid = state.galleryUrl.gid;
    if (!GetPlatform.isMacOS) {
      return readProgressService.getReadProgress(gid);
    }
    final count = pageCount ?? galleryDownloadService.galleryDownloadInfos[gid]?.pageCount ?? _detailPageCount ?? 0;
    if (count <= 0) {
      return 0;
    }
    final raw = await localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: gid.toString());
    return classifyGalleryReadProgress(raw, count).pageIndex ?? 0;
  }

  Future<GalleryDetailsResponse> _getDetailsWithRedirectAndFallback({bool useCache = true}) async {
    final result = await loadGalleryDetails(
      state.galleryUrl,
      onlyOnEx: _galleryOnlyInExSite,
      exactSiteOnly: _readLaterEntry != null,
      useCache: useCache,
      cancelToken: _readLaterLoad,
    );
    final returned = result.info.galleryDetails.galleryUrl;
    final source = state.galleryUrl;
    if (returned.gid != source.gid || returned.token != source.token || (_readLaterEntry != null && returned.isEH != source.isEH)) {
      throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'invisibleHints'.tr);
    }
    state.contentUrl = result.requested;
    return result.info;
  }

  bool _galleryOnlyInExSite() {
    if (state.gallery == null) {
      return false;
    }

    if (state.gallery!.tags.isEmpty) {
      return false;
    }

    return state.gallery!.tags.values.any((tagList) => tagList.any((tag) => tag.tagData.key == 'lolicon'));
  }

  /// some field in [gallery] sometimes is null
  List<Object> _judgeUpdateIds() {
    List<Object> updateIds = [detailsId, loadingStateId];

    if (state.gallery == null) {
      updateIds.add(galleryId);
      updateIds.add(languageId);
      updateIds.add(pageCountId);
      updateIds.add(uploaderId);
      updateIds.add(favoriteId);
      updateIds.add(ratingId);
      updateIds.add(pageCountId);
      return updateIds;
    }

    /// language is null in Minimal mode
    if (state.galleryDetails?.language != state.gallery?.language) {
      updateIds.add(languageId);
    }

    /// page count is null in favorite page
    if (state.galleryDetails?.pageCount != state.gallery?.pageCount) {
      updateIds.add(pageCountId);
    }

    /// uploader info is null in favorite page
    if (state.galleryDetails?.uploader != state.gallery?.uploader) {
      updateIds.add(uploaderId);
    }

    /// favorite info is null in ranklist page
    if (state.galleryDetails?.isFavorite != state.gallery?.isFavorite ||
        state.galleryDetails?.favoriteTagIndex != state.gallery?.favoriteTagIndex ||
        state.galleryDetails?.favoriteTagName != state.gallery?.favoriteTagName) {
      updateIds.add(favoriteId);
    }

    /// rating info is null in ranklist page
    if (state.galleryDetails?.hasRated != state.gallery?.hasRated || state.galleryDetails?.rating != state.gallery?.rating) {
      updateIds.add(ratingId);
    }

    return updateIds;
  }

  List<Object> _judgeUpdateIds4MetaData() {
    List<Object> updateIds = [detailsId, metadataId, loadingStateId];

    if (state.gallery == null) {
      updateIds.add(galleryId);
      updateIds.add(languageId);
      updateIds.add(pageCountId);
      updateIds.add(uploaderId);
      updateIds.add(favoriteId);
      updateIds.add(ratingId);
      updateIds.add(pageCountId);
      return updateIds;
    }

    /// language is null in Minimal mode
    if (state.galleryMetadata?.language != state.gallery?.language) {
      updateIds.add(languageId);
    }

    /// page count is null in favorite page
    if (state.galleryMetadata?.pageCount != state.gallery?.pageCount) {
      updateIds.add(pageCountId);
    }

    /// uploader info is null in favorite page
    if (state.galleryMetadata?.uploader != state.gallery?.uploader) {
      updateIds.add(uploaderId);
    }

    return updateIds;
  }

  static void colorWatchedTags(LinkedHashMap<String, List<GalleryTag>> fullTags) {
    for (List<GalleryTag> tags in fullTags.values) {
      for (GalleryTag tag in tags) {
        if (tag.color != null || tag.backgroundColor != null) {
          continue;
        }

        ({Color? tagSetBackGroundColor, WatchedTag tag})? tagInfo = myTagsSetting.getOnlineTagSetByTagData(tag.tagData);
        if (tagInfo == null) {
          continue;
        }

        Color? backGroundColor = tagInfo.tag.backgroundColor ?? tagInfo.tagSetBackGroundColor;
        bool hidden = tagInfo.tag.hidden || tagInfo.tag.weight < 0;
        tag.backgroundColor = backGroundColor ?? (hidden ? UIConfig.ehHiddenTagDefaultBackGroundColor : UIConfig.ehWatchedTagDefaultBackGroundColor);
        tag.color = backGroundColor == null
            ? const Color(0xFFF1F1F1)
            : ThemeData.estimateBrightnessForColor(backGroundColor) == Brightness.light
                ? const Color.fromRGBO(9, 9, 9, 1)
                : const Color(0xFFF1F1F1);
      }
    }
  }

  void removeCache() {
    ehRequest.removeCacheByGalleryUrlAndPage(state.contentUrl.url, 0);
  }
}
