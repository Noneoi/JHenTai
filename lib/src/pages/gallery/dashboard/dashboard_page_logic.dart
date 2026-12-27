import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_state.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';

import '../../../consts/eh_consts.dart';
import '../../../exception/eh_site_exception.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../model/gallery_page.dart';
import '../../../network/eh_request.dart';
import '../../../network/ranklist_request_gate.dart';
import '../../../pages/home_page.dart';
import '../../../routes/routes.dart';
import '../../../service/log.dart';
import '../../../setting/preference_setting.dart';
import '../../../setting/style_setting.dart';
import '../../../utils/eh_spider_parser.dart';
import '../../../utils/route_util.dart';
import '../../../utils/snack_util.dart';
import '../../../widget/loading_state_indicator.dart';
import '../../layout/mobile_v2/mobile_layout_page_v2_logic.dart';

class DashboardPageLogic extends BasePageLogic with WidgetsBindingObserver {
  final String ranklistId = 'ranklistId';
  final String popularListId = 'popularListId';
  final String galleryListId = 'galleryListId';

  CancelToken? _ranklistRequest;
  Worker? _ranklistAccountWorker;

  @override
  bool get autoLoadForFirstTime => false;

  @override
  bool get useSearchConfig => true;

  @override
  String get searchConfigKey => 'DashboardPageLogic';

  @override
  DashboardPageState state = DashboardPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Future<void> onInit() {
    WidgetsBinding.instance.addObserver(this);
    _ranklistAccountWorker = ever(ehRequest.ranklistAccountRevision, (_) {
      cancelRanklistLoad();
      state.ranklistGalleries = [];
      state.ranklistLoadingState = LoadingState.error;
      update([ranklistId]);
    });
    return super.onInit();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _ranklistAccountWorker?.dispose();
    cancelRanklistLoad();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      cancelRanklistLoad();
    }
  }

  void cancelRanklistLoad() => _ranklistRequest?.cancel();

  bool get _canLoadRanklist {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (isClosed || (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return false;
    }
    if (!Get.isRegistered<MobileLayoutPageV2Logic>()) {
      return true;
    }
    final rootRoute = Get.currentRoute.split('?').first;
    if (rootRoute == Routes.dashboard || (rootRoute == Routes.home && !styleSetting.isInMobileLayout && leftRouting.current == Routes.dashboard)) {
      return true;
    }
    final layout = Get.find<MobileLayoutPageV2Logic>().state;
    return (rootRoute == Routes.home || rootRoute == Routes.mobileLayoutV2) &&
        preferenceSetting.simpleDashboardMode.isFalse &&
        layout.selectedNavigationIndex == 0 &&
        layout.icons[layout.selectedDrawerTabIndex].routeName == Routes.dashboard;
  }

  @override
  Future<void> onReady() async {
    loadMore();
    loadRanklist(explicit: false);
    loadPopular();
  }

  Future<void> loadRanklist({bool explicit = true}) async {
    if (_ranklistRequest != null) {
      return;
    }
    if (!_canLoadRanklist) {
      if (!isClosed && state.ranklistLoadingState == LoadingState.idle) {
        state.ranklistLoadingState = LoadingState.error;
        update([ranklistId]);
      }
      return;
    }

    final request = _ranklistRequest = CancelToken();
    final route = Get.routing.route;
    final stopWatchingRoute = route?.navigator == null ? null : RouteDepartureObserver.watch(route!, request.cancel);
    final prevState = state.ranklistLoadingState;
    state.ranklistLoadingState = LoadingState.loading;
    if (prevState == LoadingState.error || prevState == LoadingState.noData) {
      update([ranklistId]);
    }

    log.info('Get ranklist data');

    try {
      final galleriesAndPageInfo = await ehRequest.requestRanklistPage(
        ranklistType: RanklistType.day,
        pageNo: 0,
        parser: EHSpiderParser.ranklistPage2GalleryPageInfo,
        cancelToken: request,
        allowAfterCooldown: explicit,
        canStart: () => _canLoadRanklist,
      );
      if (request.isCancelled || !_canLoadRanklist) {
        return;
      }
      final galleries = await super.postHandleNewGalleries(galleriesAndPageInfo[0], cleanDuplicate: false);
      if (!request.isCancelled && _canLoadRanklist) {
        state.ranklistGalleries = galleries;
        state.ranklistLoadingState = LoadingState.success;
      }
    } on DioException catch (e) {
      if (!request.isCancelled && _canLoadRanklist) {
        log.error('getRanklistFailed'.tr, e.errorMsg);
        snack('getRanklistFailed'.tr, e.errorMsg ?? '', isShort: true);
        state.ranklistLoadingState = LoadingState.error;
      }
    } on RanklistCooldown catch (e) {
      if (!request.isCancelled && _canLoadRanklist) {
        state.ranklistLoadingState = LoadingState.error;
        final site = ehRequest.ranklistSiteDeadline;
        final remaining = (site ?? e.until).difference(DateTime.now()).inMilliseconds;
        if (remaining > 0 && Get.context != null) {
          snack('getRanklistFailed'.tr, (site == null ? 'rankSavedCooldown' : 'rankCooldown').trParams({'seconds': '${(remaining + 999) ~/ 1000}'}));
        }
      }
    } on EHSiteException catch (e) {
      if (!request.isCancelled && _canLoadRanklist) {
        log.error('getRanklistFailed'.tr, e.message);
        snack('getRanklistFailed'.tr, e.message, isShort: true);
        state.ranklistLoadingState = LoadingState.error;
      }
    } finally {
      stopWatchingRoute?.call();
      _ranklistRequest = null;
      if (state.ranklistLoadingState == LoadingState.loading) {
        state.ranklistLoadingState = prevState == LoadingState.idle ? LoadingState.error : prevState;
      }
      if (!isClosed) {
        update([ranklistId]);
      }
    }
  }

  Future<void> loadPopular() async {
    if (state.popularLoadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.popularLoadingState;
    state.popularLoadingState = LoadingState.loading;
    if (prevState == LoadingState.error || prevState == LoadingState.noData) {
      update([popularListId]);
    }

    log.info('Get popular list data');

    GalleryPageInfo galleriesPage;
    try {
      galleriesPage = await ehRequest.requestGalleryPage(
        url: EHConsts.EPopular,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );
    } on DioException catch (e) {
      log.error('getPopularListFailed'.tr, e.errorMsg);
      snack('getPopularListFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.popularLoadingState = LoadingState.error;
      update([popularListId]);
      return;
    } on EHSiteException catch (e) {
      log.error('getPopularListFailed'.tr, e.message);
      snack('getPopularListFailed'.tr, e.message, isShort: true);
      state.popularLoadingState = LoadingState.error;
      update([popularListId]);
      return;
    }

    state.popularGalleries = await super.postHandleNewGalleries(galleriesPage.galleries, cleanDuplicate: false);

    state.popularLoadingState = LoadingState.success;
    update([popularListId]);
  }

  /// pull-down to refresh ranklist & popular & galleries, we need to sync loading state manually because [handleRefresh] doesn't
  /// refresh loading state
  Future<void> handleRefreshTotalPage() async {
    state.loadingState = LoadingState.loading;
    update([loadingStateId]);

    loadRanklist();
    loadPopular();

    await super.handleRefresh(updateId: galleryListId);

    state.loadingState = state.refreshState;
    update([loadingStateId]);
  }
}
