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
import 'package:url_launcher/url_launcher.dart';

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
import '../../model/search_resume_position.dart';
import '../../model/tag_set.dart';
import '../../model/thumbnail_group.dart';
import '../../service/favorite_write_service.dart';
import '../../service/history_service.dart';
import '../../service/gallery_download/download_path_resolver.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/local_config_service.dart';
import '../../service/mac_gallery_links.dart';
import '../../service/read_later_service.dart';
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
import '../mac_gallery_navigation.dart';
import 'details_page_state.dart';
import 'gallery_detail_loader.dart';

typedef DetailsSearchSource = ({SearchConfig config, SearchResumeSite site});

class DetailsPageArgument {
  final GalleryUrl galleryUrl;

  final Gallery? gallery;

  final GalleryDetailsResponse? detailsPageInfo;

  final DetailsSearchSource? searchSource;

  const DetailsPageArgument({required this.galleryUrl, this.gallery, this.detailsPageInfo, this.searchSource});

  @override
  String toString() {
    return 'DetailsPageArgument{galleryUrl: $galleryUrl, gallery: $gallery, detailsPageInfo: $detailsPageInfo}';
  }
}

/// A system request may display one book on its original site. It may not
/// refresh local library records or create a history entry on its own.
class ExternalDetailsPageArgument extends DetailsPageArgument {
  ExternalDetailsPageArgument(this.request) : super(galleryUrl: request.gallery);

  final MacGalleryRequest request;

  @override
  String toString() => 'ExternalDetailsPageArgument';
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

  static DetailsPageLogic? get current =>
      UIConfig.isMacOS ? _stack.lastWhereOrNull((logic) => logic._selected && (logic._route?.isActive ?? true)) : _stack.lastOrNull;

  bool _selected = true;
  bool _isTab = false;
  bool get isTab => _isTab;
  ModalRoute<dynamic>? get detailRoute => _route;

  static DetailsPageLogic? forRoute(Route<dynamic> route) => _stack.lastWhereOrNull((logic) => logic._selected && logic._route == route);

  MacDetailAccount? _account;
  bool _fresh = false;
  Worker? _sessionWatcher;
  final accessRevoked = false.obs;

  bool get privateBook => !state.galleryUrl.isEH || !state.contentUrl.isEH;
  bool get canAccess => !isClosed && !accessRevoked.value &&
      (_account == null || !privateBook || (_account!.isCurrent && (_external?.request.allowed ?? true)));

  void _checkAccount() {
    if (isClosed || canAccess || accessRevoked.value) {
      return;
    }
    // Revocation is permanent even if the original member signs in again.
    accessRevoked.value = true;
    cancelPendingRead();
    _detailLoad?.cancel();
    _favoriteOperation?.cancel();
  }

  // A rebuilt controller must not trust a previous account's detail form.
  DetailsPageState? get restorableState => _favoriteSourceRevision == ehRequest.favoriteSessionRevision.value ? state : null;

  late final DetailsPageArgument argument;

  void selectTab(bool selected) {
    _selected = selected;
    if (!selected) {
      cancelPendingRead();
      // The service checks this token up to the POST boundary. Once sent,
      // both the write and its verification have their own lifetimes.
      _favoriteOperation?.cancel();
    }
  }

  bool get _visible => _selected && canAccess && (_route == null || isRouteVisible(_route!));

  final DetailsPageState state = DetailsPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  DetailsPageLogic() {
    _stack.add(this);
  }

  DetailsPageLogic.preview();

  ModalRoute<dynamic>? _route;
  ReadLaterEntry? _readLaterEntry;
  CancelToken? _detailLoad;
  Future<void>? _readLaterWrite;
  final int _favoriteSourceRevision = ehRequest.favoriteSessionRevision.value;
  StreamSubscription<FavoriteGalleryChange>? _favoriteChanges;
  CancelToken? _favoriteOperation;
  ({FavoriteWriteItem item, FavoriteSession session})? _confirmedFavorite;
  GalleryDownloadInfo? _retainedDownload;
  int _readRequest = 0;
  int? _openingReader;
  ExternalDetailsPageArgument? _external;

  bool get busyForExternalNavigation =>
      canAccess &&
      (_openingReader == _readRequest ||
          _favoriteOperation != null ||
          _readLaterWrite != null ||
          state.favoriteState == LoadingState.loading ||
          state.ratingState == LoadingState.loading ||
          state.tagSelection?.selecting == true);

  VoidCallback? searchCategoryAction(String category) {
    final route = _route;
    if (route == null) {
      return null;
    }
    final source = argument.searchSource;
    final config = (source?.config ?? SearchConfig()).forGalleryCategory(category);
    return config == null ? null : () => _searchFromDetails(config, site: source?.site);
  }

  void searchSelectedTags(GalleryDetail details, SearchConfig config) {
    if (identical(state.galleryDetails, details)) {
      _searchFromDetails(config);
    }
  }

  void _searchFromDetails(SearchConfig config, {SearchResumeSite? site}) {
    if (_route == null || !_visible) {
      return;
    }
    newSearch(
      rewriteSearchConfig: config,
      forceNewRoute: true,
      searchSite: site ?? (state.galleryUrl.isEH ? SearchResumeSite.eh : SearchResumeSite.ex),
    );
  }

  bool get openedFromReadLater => _readLaterEntry != null;

  void cancelPendingRead() => _readRequest++;

  void bindRoute(ModalRoute<dynamic> route, {DetailsPageArgument? tab, DetailsPageState? saved, MacDetailAccount? account, bool fresh = false}) {
    if (_route != null) {
      return;
    }
    _route = route;
    argument = tab ?? route.settings.arguments as DetailsPageArgument;
    _isTab = tab != null;
    _fresh = fresh;
    _selected = !_isTab;

    state.galleryUrl = argument.galleryUrl;
    final listing = argument.gallery;
    state.gallery = listing?.galleryUrl.url == argument.galleryUrl.url ? listing : null;
    state.galleryDetails = argument.detailsPageInfo?.galleryDetails;
    state.apikey = argument.detailsPageInfo?.apikey;
    if (saved != null) {
      state.restoreBook(saved);
    }
    if (UIConfig.isMacOS) {
      _favoriteChanges = ehRequest.favoriteWrites.changes.listen(_onFavoriteChange);
    }
    final source = argument;
    if (source is ExternalDetailsPageArgument) {
      _external = source;
    }
    if (source is ReadLaterDetailsPageArgument) {
      _readLaterEntry = source.entry;
    }
    if (_isTab || _readLaterEntry != null) {
      _detailLoad = CancelToken();
    }
    if (UIConfig.isMacOS) {
      _account = account ?? MacDetailAccount();
      _sessionWatcher = everAll([userSetting.ipbMemberId, ehRequest.favoriteSessionRevision, ehRequest.ranklistAccountRevision], (_) => _checkAccount());
      _checkAccount();
    }
  }

  @override
  void onReady() async {
    super.onReady();

    final route = _route;
    if (route == null || !canAccess || (_isTab && !route.isActive)) {
      return;
    }
    final download = galleryDownloadService.galleryDownloadInfos[state.galleryUrl.gid];
    final argument = this.argument;
    if (argument.detailsPageInfo case final info? when UIConfig.isMacOS && route.isActive) {
      ehRequest.favoriteTotals.opened(info.galleryDetails);
    }
    final openingLink = argument is LinkedDetailsPageArgument && !argument._claimed && route.isActive;
    if (openingLink) {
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
    }

    if (download != null && !identical(_retainedDownload, download)) {
      try {
        await loadThumbnailImages(download);
      } catch (error, stack) {
        log.error('Load downloaded thumbnails failed', error, stack);
      }
    }
    if (!openingLink && canAccess && _detailLoad?.isCancelled != true && state.galleryMetadata == null && (state.galleryDetails == null || state.apikey == null)) {
      // An EX response cached by the former account cannot back a new tab.
      getDetails(useCacheIfAvailable: !_fresh);
    }
  }

  // Keep the selected task resident for this detail and its thumbnail page, including after a same-GID replacement.
  Future<void> loadThumbnailImages(GalleryDownloadInfo download) {
    if (isClosed || !identical(galleryDownloadService.galleryDownloadInfos[download.gid], download)) {
      return Future.value();
    }
    if (identical(_retainedDownload, download)) {
      return download.ensureImagesLoaded(retained: true);
    }
    _retainedDownload?.releaseImages(owner: runtimeType.toString());
    _retainedDownload = download;
    return download.retainImages(owner: runtimeType.toString());
  }

  // Removing a tab precedes GetBuilder teardown by a frame. Invalidate
  // only its external reads immediately, even while a socket is opening.
  void cancelExternalLoads() {
    if (_external != null) {
      _detailLoad?.cancel();
    }
  }

  @override
  void onClose() {
    _sessionWatcher?.dispose();
    _detailLoad?.cancel();
    _favoriteOperation?.cancel();
    unawaited(_favoriteChanges?.cancel());
    _retainedDownload?.releaseImages(owner: runtimeType.toString());
    _retainedDownload = null;
    super.onClose();
    _stack.remove(this);
  }

  String get mainTitleText {
    if (accessRevoked.value) {
      return 'needLoginToOperate'.tr;
    }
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

  Set<GalleryPetition> get petitions {
    final details = state.galleryDetails;
    if (details == null ||
        state.loadingState == LoadingState.loading ||
        state.loadingState == LoadingState.error ||
        state.galleryMetadata != null ||
        state.contentUrl.url != state.galleryUrl.url ||
        details.galleryUrl.url != state.galleryUrl.url) {
      return const {};
    }
    return details.petitions;
  }

  Future<void> viewPetition(GalleryPetition petition) async {
    final details = state.galleryDetails;
    if (!_visible || !petitions.contains(petition)) {
      return;
    }
    final uri = petition.address(state.galleryUrl);
    final confirmed = await Get.dialog<bool>(AlertDialog(
      scrollable: true,
      title: Text(petition.labelKey.tr),
      content: Text('petitionBrowserHint'.trParams({'host': uri.host})),
      actions: [
        TextButton(onPressed: Get.back, child: Text('cancel'.tr)),
        FilledButton(onPressed: () => Get.back(result: true), child: Text('openPetitionInBrowser'.tr)),
      ],
    ));
    if (confirmed != true || !_visible || !identical(details, state.galleryDetails) || !petitions.contains(petition)) {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } on Exception {
      // A missing handler and a platform launch failure have the same recovery.
    }
    if (_visible) {
      toast('openPetitionFailed'.tr);
    }
  }

  Future<bool> isSavedForLater(String url) async {
    await _readLaterWrite;
    return readLaterService.contains(url);
  }

  Gallery? _readLaterDetails(String url) {
    final details = state.galleryDetails;
    if (details != null && state.contentUrl.url == url && details.galleryUrl.url == url) {
      final gallery = details.toGallery();
      if (gallery.hasRated) {
        gallery.rating = details.realRating;
        gallery.hasRated = false;
      }
      return gallery;
    }
    return null;
  }

  void changeReadLater(String url, String title, {required bool save}) {
    if (_readLaterWrite != null || _route == null || !_visible || state.galleryUrl.url != url) {
      return;
    }

    Future<void> write() async {
      String feedback;
      try {
        if (save) {
          await readLaterService.add(galleryUrl: url, title: title, gallery: _readLaterDetails(url) ?? state.gallery);
        } else {
          await readLaterService.remove(url);
        }
        feedback = save ? 'inReadLater' : 'notInReadLater';
      } catch (_) {
        feedback = 'readLaterUpdateFailed';
      }
      if (_visible && state.galleryUrl.url == url) {
        toast(feedback.tr);
      }
    }

    _readLaterWrite = write().whenComplete(() => _readLaterWrite = null);
  }

  String get uploader => state.galleryDetails?.uploader ?? state.gallery?.uploader ?? state.galleryMetadata?.uploader ?? '';

  Future<void> getDetails({bool refreshPageImmediately = true, bool useCacheIfAvailable = true}) async {
    if (!canAccess || state.loadingState == LoadingState.loading) {
      return;
    }

    state.loadingState = LoadingState.loading;
    if (refreshPageImmediately) {
      updateSafely([loadingStateId]);
    }

    if (_external == null) {
      log.info('Get gallery details: ${state.galleryUrl.gid}');
    }

    final favoriteAtRequest = _confirmedFavorite;
    ({GalleryDetail galleryDetails, String apikey})? detailPageInfo;
    try {
      detailPageInfo = await _getDetailsWithRedirectAndFallback(useCache: useCacheIfAvailable);
    } on DioException catch (e) {
      if (_detailLoad?.isCancelled == true) {
        return;
      }
      log.error('Get Gallery Detail Failed', _external == null ? e.errorMsg : e.type, e.stackTrace);
      return _detailLoadFailed(e.errorMsg ?? '', refreshPageImmediately);
    } on EHSiteException catch (e) {
      if (!canAccess) {
        return;
      }
      if (e.type == EHSiteExceptionType.galleryDeleted && _readLaterEntry == null && _external == null) {
        return _handleGalleryDeleted(refreshPageImmediately, e);
      }

      log.error('Get Gallery Detail Failed', _external == null ? e.message : e.type);
      return _detailLoadFailed(e.message, refreshPageImmediately);
    } catch (e, s) {
      log.error('Get Gallery Detail Failed', _external == null ? e : e.runtimeType, s);
      return _detailLoadFailed(e.toString(), refreshPageImmediately);
    }

    _checkAccount();
    if (!canAccess || (_detailLoad != null && _route?.isActive != true)) {
      return;
    }

    state.tagSelection = null;
    state.galleryDetails = detailPageInfo.galleryDetails;
    if (UIConfig.isMacOS && !isClosed && _route?.isActive == true) {
      ehRequest.favoriteTotals.opened(detailPageInfo.galleryDetails);
    }
    // A list action may have been verified while this older detail request was in flight.
    final confirmed = _confirmedFavorite;
    if (confirmed != null && confirmed != favoriteAtRequest && confirmed.session == ehRequest.favoriteSession) {
      _applyConfirmedFavorite(confirmed.session, confirmed.item);
    }
    state.apikey = detailPageInfo.apikey;
    state.nextPageIndexToLoadThumbnails = 1;
    state.additionalThumbnails.clear();
    state.loadingThumbnailsState = LoadingState.idle;

    await tagTranslationService.translateTagsIfNeeded(state.galleryDetails!.tags);

    if (!canAccess) {
      return;
    }
    colorWatchedTags(state.galleryDetails!.tags);

    state.galleryDetails!.comments = await localBlockRuleService.executeRules(state.galleryDetails!.comments);
    if (!canAccess) {
      return;
    }

    state.loadingState = LoadingState.success;
    updateSafely(_judgeUpdateIds());

    if (_external != null) {
      return;
    }
    final entry = _readLaterEntry;
    if (entry != null) {
      final gallery = _readLaterDetails(entry.galleryUrl.url);
      if (gallery != null) {
        unawaited(readLaterService.rememberGallery(entry, gallery).catchError((Object _) {
          // A snapshot is optional. Opening the book again can retry the write.
        }));
      }
    }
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
    if (!canAccess) {
      return;
    }
    if (_readLaterEntry != null && state.galleryDetails == null) {
      state.errorMessage = message.isEmpty ? 'getGalleryDetailFailed'.tr : message;
    } else if (_detailLoad == null || _visible) {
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
    } catch (error, stack) {
      final message = switch (error) {
        DioException e => e.errorMsg ?? '',
        EHSiteException e => e.message,
        _ => error.toString(),
      };
      log.error('Get Gallery Metadata Failed', error, stack);
      return _detailLoadFailed(message, refreshPageImmediately);
    }

    if (!canAccess) {
      return;
    }
    state.copyRighter = exception.message;
    state.nextPageIndexToLoadThumbnails = 1;

    state.loadingState = LoadingState.success;
    updateSafely(_judgeUpdateIds4MetaData());
  }

  Future<void> loadMoreThumbnails() async {
    final route = _route;
    final argument = route == null ? null : this.argument;
    // A short preview can lay out its last tile while the linked reader is opening above it.
    if (route != null && (!_visible || (argument is LinkedDetailsPageArgument && argument.pendingRead != null))) {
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
        final external = _external;
        final response = external != null
            ? await _loadExternalPage(external, EHSpiderParser.detailPage2RangeAndThumbnails, page: index)
            : await ehRequest.requestDetailPage(
                galleryUrl: gallery.galleryUrl.url,
                thumbnailsPageIndex: index,
                parser: EHSpiderParser.detailPage2RangeAndThumbnails,
                cancelToken: _isTab ? _detailLoad : null,
              );
        if (isClosed || !identical(gallery, state.galleryDetails)) {
          return;
        }
        group = gallery.rememberThumbnailGroup(index, response);
      }
    } catch (error, stack) {
      if (isClosed || (_external != null && _detailLoad?.isCancelled == true) || !identical(gallery, state.galleryDetails)) {
        return;
      }
      final message = switch (error) {
        DioException e => e.errorMsg ?? '',
        EHSiteException e => e.message,
        _ => error.toString(),
      };
      log.error('failToGetThumbnails'.tr, _external == null ? error : error.runtimeType, stack);
      if (_visible) {
        snack('failToGetThumbnails'.tr, message, isShort: true);
      }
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

  void _onFavoriteChange(FavoriteGalleryChange change) {
    final item = change.item;
    if (!canAccess ||
        !item.isConfirmed ||
        change.session.revision != _favoriteSourceRevision ||
        change.session.isEH != state.galleryUrl.isEH ||
        item.gallery.url != state.galleryUrl.url ||
        change.session != ehRequest.favoriteSession) {
      return;
    }
    _applyConfirmedFavorite(change.session, item);
    updateSafely([favoriteId]);
  }

  void _applyConfirmedFavorite(FavoriteSession session, FavoriteWriteItem item) {
    _confirmedFavorite = (item: item, session: session);
    state.gallery
      ?..favoriteTagIndex = item.category
      ..favoriteTagName = item.categoryName;
    _sourceFavoriteDetails
      ?..favoriteTagIndex = item.category
      ..favoriteTagName = item.categoryName;
  }

  String? syncedFavoriteName(int index) => favoriteSetting.managedName((isEH: state.galleryUrl.isEH, revision: _favoriteSourceRevision), index);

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
    if (!canAccess || (_isTab && !_visible)) {
      return;
    }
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
      final result = await Get.dialog<FavoriteDialogResult>(
        EHFavoriteDialog(
          loadFavorite: currentFavIndex == null
              ? null
              : () async {
                  final note = await ehRequest.requestPopupPage<GalleryNote>(
                    state.galleryUrl.gid,
                    state.galleryUrl.token,
                    'addfav',
                    EHSpiderParser.favoritePopup2GalleryNote,
                  );
                  return FavoritePopupValue(currentFavIndex, note.note);
                },
        ),
      );

      if (result == null) {
        return;
      }

      operation = (
        isDelete: result.target.category == null,
        favIndex: result.target.category ?? result.original.category!,
        note: result.target.note,
        remember: result.remember,
      );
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
    bool sameGallery() => canAccess && state.galleryUrl.url == gallery.url;
    bool visible() => sameGallery() && _visible;
    final token = _favoriteOperation = CancelToken();
    var removing = false;
    try {
      final FavoriteWriteItem item;
      int? rememberCategory;
      final pending = service.pendingVerification(session, gallery);
      if (pending != null) {
        state.favoriteState = LoadingState.loading;
        updateSafely([favoriteId]);
        item = await service.verify(pending, cancelToken: token);
      } else {
        final FavoriteWriteAction action;
        final defaultCategory = userSetting.defaultFavoriteIndex.value;
        if (useDefault && defaultCategory != null) {
          removing = currentCategory == defaultCategory;
          action = removing
              ? FavoriteWriteAction.remove(confirmed: true, expectedCategory: defaultCategory)
              : FavoriteWriteAction.setCategory(defaultCategory);
        } else {
          // An absent category can also mean a mirror, an incomplete listing or a stale edit.
          // After a conflict, reopen with the site's current category and note.
          final newFavorite = session.revision == _favoriteSourceRevision &&
              session.isEH == gallery.isEH &&
              state.favoriteState != LoadingState.error &&
              currentCategory == null &&
              state.gallery?.isFavorite != true &&
              _sourceFavoriteDetails?.showsAddToFavorites == true;
          final choice = await Get.dialog<FavoriteDialogResult>(
            EHFavoriteDialog(loadFavorite: newFavorite ? null : () => service.readPopup(session, gallery, cancelToken: token)),
          );
          if (choice == null || !visible() || service.currentSession != session) {
            return;
          }
          removing = choice.target.category == null;
          if (choice.remember) {
            rememberCategory = choice.target.category ?? choice.original.category;
          }
          action = FavoriteWriteAction.editPopup(original: choice.original, target: choice.target);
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
        if (rememberCategory != null) {
          userSetting.saveDefaultFavoriteIndex(rememberCategory);
        }
        if (_confirmedFavorite?.item != item) {
          _applyConfirmedFavorite(session, item);
        }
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
      if (!_isTab || _visible) {
        snack('ratingFailed'.tr, e.errorMsg ?? '');
      }
      state.ratingState = LoadingState.error;
      updateSafely([ratingId]);
      return;
    } on EHSiteException catch (e) {
      log.error('ratingFailed'.tr, e.message);
      if (!_isTab || _visible) {
        snack('ratingFailed'.tr, e.message);
      }
      state.ratingState = LoadingState.error;
      updateSafely([ratingId]);
      return;
    } on FormatException catch (_) {
      /// expired apikey
      state.ratingState = LoadingState.idle;
      if (!_visible) {
        return;
      }
      await handleRefresh();
      if (!_visible) {
        return;
      }
      return handleTapRating();
    } catch (e, s) {
      log.error('ratingFailed'.tr, e, s);
      if (!_isTab || _visible) {
        snack('ratingFailed'.tr, e.toString());
      }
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

    if (!_isTab || _visible) {
      toast('ratingSuccess'.tr, isCenter: false);
    }
  }

  Future<void> handleTapArchive(BuildContext context) async {
    ArchiveStatus? archiveStatus = archiveDownloadService.archiveDownloadInfos[state.galleryUrl.gid]?.archiveStatus;

    /// new download
    if (archiveStatus == null) {
      if (!userSetting.hasLoggedIn()) {
        showLoginToast();
        return;
      }

      final session = ehRequest.archiveSession;
      final selected = state.galleryUrl;
      final scope = archiveDownloadService.actionScope;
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
      if (result == null || isClosed || session != ehRequest.archiveSession || scope != archiveDownloadService.actionScope ||
          selected.gid != state.galleryUrl.gid || selected.token != state.galleryUrl.token || state.galleryDetails == null) {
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
      final reUnlock = archiveDownloadService.prepareArchiveReUnlock(archive);
      bool? ok = await showDialog(context: context, builder: (_) => const ReUnlockDialog());
      if (ok == true && !isClosed) {
        await reUnlock();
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
      final request = ++_readRequest;
      _openingReader = request;
      final List<GalleryImage> images;
      final int index;
      try {
        images = await archiveDownloadService.getUnpackedImages(archive.gid);
        index = await getReadIndexRecord(images.length);
      } finally {
        if (_openingReader == request) {
          _openingReader = null;
        }
      }
      if (_isTab && (request != _readRequest || !_visible)) {
        return;
      }

      ReadDirection? readDirection = isWebtoonGalleryFromTagString(archive.tags) ? ReadDirection.top2bottomList : null;

      toRoute(
        Routes.read,
        arguments: ReadPageInfo(
          mode: ReadMode.archive,
          gid: archive.gid,
          token: archive.token,
          galleryTitle: archive.title,
          galleryUrl: archive.galleryUrl,
          initialIndex: index,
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

    if (_visible && identical(gallery, state.galleryDetails) && pageIndex != null && pageIndex >= 0 && pageIndex < gallery.thumbnailsPageCount) {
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
    final downloads = galleryDownloadService;
    final isUpdatingDependent = downloads.isUpdatingDependent(gid);
    final remove = switch (downloadPageGalleryType) {
      DownloadPageGalleryType.download => downloads.prepareGalleryDeletion(gid, hasUpdatingDependent: isUpdatingDependent),
      DownloadPageGalleryType.archive => archiveDownloadService.prepareArchiveDeletion(gid),
      DownloadPageGalleryType.local => null,
    };
    if (remove == null) {
      return;
    }

    final result = await showDialog<bool>(
      context: context,
      builder: (_) => EHDialog(
        title: 'delete'.tr + '?',
        content: isUpdatingDependent ? 'deleteUpdatingDependentHint'.tr : null,
      ),
    );

    if (result != true || (downloadPageGalleryType == DownloadPageGalleryType.download && !identical(downloads, galleryDownloadService))) {
      return;
    }

    await remove();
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

  bool get canRead => canAccess && (_detailPageCount ?? 0) > 0;

  Future<void> goToReadPage([int? forceIndex, List<NumberedThumbnail>? thumbnails]) => _openReader(forceIndex: forceIndex, thumbnails: thumbnails);

  Future<void> _openReader({int? forceIndex, LinkedGalleryPage? linked, List<NumberedThumbnail>? thumbnails}) async {
    final link = linked?.page;
    // The thumbnail browser belongs to this detail but has its own navigation lifetime.
    final top = currentRightRoute;
    final source = link == null && forceIndex != null && top?.settings.name == Routes.thumbnails ? top : _route;
    if (!_selected || !canAccess || source == null || !isRouteVisible(source)) {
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

    _openingReader = request;
    final stopWatching = RouteDepartureObserver.watch(source, cancelPendingRead);
    try {
      if (gallery != null && (!identical(_retainedDownload, gallery) || gallery.images == null)) {
        try {
          await loadThumbnailImages(gallery);
        } catch (error, stack) {
          log.error('Load downloaded gallery failed', error, stack);
          if (canAccess && request == _readRequest && isRouteVisible(source)) {
            toast('failed'.tr);
          }
          return;
        }
      }
      final available = link == null || gallery == null || await _downloadHasLinkedPage(gallery, link);
      final index = forceIndex ?? await getReadIndexRecord(count);
      final previousReader = FullScreenPageObserver.readerClosed;
      if (previousReader != null) {
        await previousReader;
      }
      if (!canAccess || request != _readRequest || !isRouteVisible(source)) {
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
      if (_openingReader == request) {
        _openingReader = null;
      }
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

  Future<T> _loadExternalPage<T>(ExternalDetailsPageArgument external, HtmlParser<T> parser, {int page = 0}) async {
    final lifetime = _detailLoad!;
    void checkLifetime() {
      _checkAccount();
      if (!canAccess || _route?.isActive != true) {
        lifetime.cancel();
      }
      if (lifetime.isCancelled) {
        throw lifetime.cancelError!;
      }
    }

    bool ready() => MacGalleryNavigation.canLoad && _visible;
    while (true) {
      checkLifetime();
      if (!ready()) {
        await _waitForExternalBook(lifetime, ready);
        continue;
      }
      bool deferred = false;
      try {
        final result = await ehRequest.requestExternalDetailPage(
          gallery: external.galleryUrl,
          parser: parser,
          thumbnailsPageIndex: page,
          cancelToken: lifetime,
          canSend: () {
            deferred = !ready();
            return !deferred;
          },
        );
        checkLifetime();
        return result;
      } on DioException catch (error) {
        // Only a GET stopped *before* submission is resumable. Never repeat
        // a request that reached the server or revive a removed tab.
        if (!deferred || !CancelToken.isCancel(error) || lifetime.isCancelled) {
          rethrow;
        }
      }
    }
  }

  Future<void> _waitForExternalBook(CancelToken lifetime, bool Function() ready) {
    final resumed = Completer<void>();
    final binding = WidgetsBinding.instance;
    final listener = AppLifecycleListener(onResume: binding.ensureVisualUpdate);
    void check(Duration _) {
      if (lifetime.isCancelled || !canAccess || _route?.isActive != true || ready()) {
        listener.dispose();
        resumed.complete();
      } else {
        binding.addPostFrameCallback(check);
      }
    }

    // Wait for a natural unlock, tab selection or removal frame.
    binding.addPostFrameCallback(check);
    return resumed.future;
  }

  Future<GalleryDetailsResponse> _getDetailsWithRedirectAndFallback({bool useCache = true}) async {
    final external = _external;
    if (external != null) {
      final info = await _loadExternalPage(external, EHSpiderParser.detailPage2GalleryAndDetailAndApikey);
      if (info.galleryDetails.galleryUrl.url != external.galleryUrl.url) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'invisibleHints'.tr);
      }
      return info;
    }
    final result = await loadGalleryDetails(
      state.galleryUrl,
      onlyOnEx: _galleryOnlyInExSite,
      exactSiteOnly: _readLaterEntry != null,
      useCache: useCache,
      cancelToken: _detailLoad,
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
