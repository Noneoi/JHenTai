import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:core';
import 'dart:ffi' as ffi;
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:executor/executor.dart';
import 'package:extended_image/extended_image.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart' show GetNavigation;
import 'package:get/get_rx/get_rx.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_download_batch_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/dao/super_resolution_info_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_image_exception.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_response/fetch_image_hashes_vo.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/jh_response_parser.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as path;
import 'package:retry/retry.dart';
import 'package:sqlite3/sqlite3.dart' show SqlError;
import 'package:uuid/uuid.dart';

import '../../consts/eh_consts.dart';
import '../../consts/locale_consts.dart';
import '../../database/dao/gallery_image_dao.dart';
import '../../exception/cancel_exception.dart';
import '../../exception/eh_site_exception.dart';
import '../../model/comic_info.dart';
import '../../model/gallery.dart';
import '../../model/gallery_detail.dart';
import '../../model/gallery_image.dart';
import '../../model/gallery_metadata.dart';
import '../../model/thumbnail_group.dart';
import '../../network/eh_request.dart';
import '../../network/ranklist_request_gate.dart' show SiteRequestCooldown;
import '../../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import '../../utils/eh_executor.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/file_util.dart';
import '../../utils/image_file_type.dart';
import '../../utils/snack_util.dart';
import '../jh_service.dart';
import '../path_service.dart';
import '../read_progress_service.dart';
import 'download_path_resolver.dart';
import 'eh_image_exception_matcher.dart';
import 'gallery_repair_sha256.dart';

part 'gallery_download_task_runner.dart';
part 'gallery_download_queue.dart';
part 'gallery_download_stage.dart';
part 'gallery_download_batch.dart';
part 'gallery_download_notification_events.dart';
part 'gallery_selection_enqueue.dart';
part 'gallery_repair.dart';
part 'gallery_repair_copy_macos.dart';
part 'gallery_repair_disk_macos.dart';
part 'gallery_metadata_store.dart';
part 'gallery_upgrade_migrator.dart';

/// Responsible for local images meta-data and download all images of a gallery
GalleryDownloadService galleryDownloadService = GalleryDownloadService();

class GalleryDownloadService extends GetxController with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  final String downloadImageId = 'downloadImageId';
  final String downloadImageUrlId = 'downloadImageUrlId';
  final String galleryDownloadProgressId = 'galleryDownloadProgressId';
  final String galleryDownloadSpeedComputerId = 'galleryDownloadSpeedComputerId';
  final String galleryDownloadSuccessId = 'galleryDownloadSuccessId';
  final String galleryQueueChangedId = 'galleryQueueChangedId';
  final String galleryQueueStatusChangedId = 'galleryQueueStatusChangedId';

  /// Add `::gid` to listen for changes to just one gallery's activity.
  final String galleryDownloadActivityId = 'galleryDownloadActivityId';

  final _completedGalleryChanges = StreamController<int>.broadcast(sync: true);
  final _terminalEvents = StreamController<GalleryDownloadTerminalEvent>.broadcast();
  final _notificationSummaries = StreamController<GalleryDownloadNotificationSummary>.broadcast();

  /// Membership changes in the set of completed ordinary downloads.
  Stream<int> get completedGalleryChanges => _completedGalleryChanges.stream;

  /// Confirmed outcomes of ordinary downloads in this service session.
  Stream<GalleryDownloadTerminalEvent> get terminalEvents => _terminalEvents.stream;

  /// Live, committed summaries. A batch is consumed in SQLite before emission.
  Stream<GalleryDownloadNotificationSummary> get notificationSummaries => _notificationSummaries.stream;

  late EHExecutor executor;
  late final _GalleryDownloadQueue _downloadQueue = _GalleryDownloadQueue(this);

  List<String> allGroups = [];
  Map<int, GalleryDownloadInfo> galleryDownloadInfos = {};
  final Map<int, Completer<GalleryEnqueueResult>> _defaultEnqueues = {};
  final _selectionEnqueues = <int, Set<_GallerySelectionEntry>>{};
  final _selectionOperations = <Completer<void>, CancelToken>{};
  final Map<int, Future<void>> _queueMutations = {};
  // Batch confirmation distinguishes queue changes from ordinary page writes.
  final Map<int, Future<void>> _queueControlMutations = {};
  final Set<int> _batchRemovingGids = {};
  final Set<Future<void>> _batchDiskWrites = {};
  late final _GalleryRepair _repair = _GalleryRepair(this);
  bool _downloadClosed = false;
  EHExecutor? _ownedExecutor;
  Future<void>? _initialization;
  Future<void>? _shutdownFuture;

  Future<GalleryRepairCheck> checkGalleryRepair(GalleryDownloadInfo gallery) => _repair.check(gallery);

  Future<GalleryRepairResult> repairGalleryPages(
    GalleryRepairCheck check, {
    CancelToken? cancelToken,
    void Function(GalleryRepairProgress)? onProgress,
  }) =>
      _repair.repair(check, cancelToken ?? CancelToken(), onProgress);

  Future<void> runWithGalleryDownloadPathChange(Future<void> Function() change) => _repair.duringPathChange(() async {
        await Future.wait(_batchDiskWrites.toList());
        await change();
      });

  /// Cached sorted snapshot of [galleryDownloadInfos]. Invalidated on any
  /// mutation that affects order (add / delete / group rename / group change
  /// / manual reorder). Re-sorted on next read. Avoids O(N log N) per UI
  /// rebuild — critical for thousands-of-galleries scenarios.
  List<GalleryDownloadInfo>? _galleriesCache;

  /// Sorted view synthesized from [galleryDownloadInfos]. Single source of
  /// truth — the map holds the data; this getter returns a cached sorted
  /// snapshot, rebuilt only when the set or order-affecting fields change.
  List<GalleryDownloadInfo> get galleries {
    return _galleriesCache ??= _rebuildGalleriesCache();
  }

  List<GalleryDownloadInfo> _rebuildGalleriesCache() {
    final List<GalleryDownloadInfo> list = galleryDownloadInfos.values.toList();
    list.sort();
    return list;
  }

  /// Invalidate the sorted cache. Call after any mutation that could affect
  /// order or membership: add, delete, group change, group rename, reorder.
  void _invalidateGalleriesCache() {
    _galleriesCache = null;
  }

  /// Filter galleries by group from the cached sorted [galleries] list —
  /// result preserves the canonical sort order. O(N) walk of the cache,
  /// no extra sort.
  List<GalleryDownloadInfo> galleriesWithGroup(String group) {
    return galleries.where((g) => g.group == group).toList();
  }

  static const int _maxRetryTimes = 3;
  static const int defaultDownloadGalleryPriority = 4;

  /// Backward-compat alias — external callers read this const to locate the
  /// metadata file. The canonical home is now [_GalleryMetadataStore].
  static const String metadataFileName = _GalleryMetadataStore.metadataFileName;
  /// One priority level occupies this many scheduler-priority units. Sized so
  /// the insert-time term below (epoch seconds * 2000, ~3.6e12 in 2026 and
  /// growing ~2000/sec) plus the per-gallery serialNo slot (max 1999) always
  /// fits within a single level — otherwise insert time would swamp the
  /// user-assigned gallery priority and high-priority galleries would download
  /// in insert-time order instead.
  static const int _priorityBase = 1000000000000000;

  final Completer<bool> _completer = Completer();

  Future<bool> get completed => _completer.future;

  Worker? _downloadSettingListener;
  Worker? _galleryLimitListener;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(downloadSetting);

  @override
  Future<void> doInitBean() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    Get.put(this, permanent: true);

    await _instantiateFromDB();
    if (io.Platform.isMacOS && !_downloadClosed) {
      await _recoverNotificationBatches(appDb);
    }
    if (_downloadClosed) {
      _completer.complete(false);
      return;
    }

    log.debug('Gallery download task count: ${galleries.length}');

    _startExecutor();

    _completer.complete(true);

    _downloadSettingListener = everAll(
      [downloadSetting.downloadTaskConcurrency, downloadSetting.maximum, downloadSetting.period],
      (_) {
        updateExecutor();
      },
    );
    _galleryLimitListener = ever(downloadSetting.activeGalleryLimit, (_) => _downloadQueue.updateLimit());

    if (downloadSetting.restoreTasksAutomatically.isTrue) {
      unawaited(restoreTasks());
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @override
  void onClose() {
    unawaited(shutdown());
    super.onClose();
  }

  /// Stops the download queue and persists its last metadata before the
  /// owner releases SQLite and the download directories.
  Future<void> shutdown() => _shutdownFuture ??= _shutdown();

  Future<void> _shutdown() async {
    _downloadClosed = true;
    for (final token in _selectionOperations.values.toSet()) {
      token.cancel();
    }
    _metadataStore.stopTimers();
    _downloadSettingListener?.dispose();
    _galleryLimitListener?.dispose();
    _repair.dispose();
    for (final gallery in galleryDownloadInfos.values) {
      _cancelGalleryTasks(gallery);
      gallery._speedComputer?.dispose();
    }
    unawaited(_completedGalleryChanges.close());
    unawaited(_terminalEvents.close());
    unawaited(_notificationSummaries.close());
    await _initialization;
    await Future.wait([
      if (_ownedExecutor case final owned?) owned.join(withWaiting: true).whenComplete(owned.close),
      if (_restoreTasksFuture case final restoring?) restoring,
      ..._selectionOperations.keys.map((operation) => operation.future),
      ..._queueMutations.values.toSet(),
    ]);
    await _metadataStore.flushOnClose();
  }

  bool containGallery(int gid) => galleryDownloadInfos.containsKey(gid);

  /// Live admission state for a regular download, independent of its saved status.
  GalleryDownloadActivity? galleryDownloadActivity(int gid) {
    final gallery = _findGalleryByGid(gid);
    if (gallery == null) {
      return null;
    }
    return switch (gallery.downloadProgress.downloadStatus) {
      DownloadStatus.paused => GalleryDownloadActivity.paused,
      DownloadStatus.downloaded => GalleryDownloadActivity.completed,
      _ => switch (gallery._downloadWork?.admitted) {
          true => GalleryDownloadActivity.active,
          false => GalleryDownloadActivity.waiting,
          null => GalleryDownloadActivity.idle,
        },
    };
  }

  void _publishGalleryActivity(GalleryDownloadInfo gallery) {
    if (!_downloadClosed) {
      update([galleryDownloadActivityId, '$galleryDownloadActivityId::${gallery.gid}']);
    }
  }

  /// Enqueues a regular gallery download from its card using the current defaults.
  Future<GalleryEnqueueResult> enqueueGalleryWithDefaults(Gallery gallery, {void Function(GalleryDownloadTaskIdentity)? onCreated}) async {
    final GalleryUrl galleryUrl = gallery.galleryUrl;
    final int gid = galleryUrl.gid;
    if (containGallery(gid)) {
      return GalleryEnqueueResult.alreadyExists;
    }

    // Share the card's lookup while keeping the regular download entry point available.
    final pending = _defaultEnqueues[gid];
    if (pending != null) {
      final result = await pending.future;
      return result == GalleryEnqueueResult.queued ? GalleryEnqueueResult.alreadyExists : result;
    }

    final needsMetadata = !_hasRequiredGalleryDownloadFields(gallery.pageCount, gallery.title, gallery.category, gallery.publishTime);
    if (_selectionEnqueues[gid]?.firstWhereOrNull((entry) => entry.result == null) case final selection? when needsMetadata) {
      final status = await selection.done.future;
      return switch (status) {
        GallerySelectionEnqueueStatus.queued || GallerySelectionEnqueueStatus.alreadyExists => GalleryEnqueueResult.alreadyExists,
        GallerySelectionEnqueueStatus.notSubmitted => GalleryEnqueueResult.cancelled,
        _ => GalleryEnqueueResult.failed,
      };
    }

    final enqueue = Completer<GalleryEnqueueResult>();
    final group = downloadSetting.defaultGalleryDownloadGroup(allGroups);
    final downloadOriginal = downloadSetting.downloadOriginalImageByDefault.value;
    _defaultEnqueues[gid] = enqueue;
    unawaited(_enqueueGalleryWithDefaults(gallery, galleryUrl, enqueue, group, downloadOriginal, onCreated).then((result) {
      if (identical(_defaultEnqueues[gid], enqueue)) {
        _defaultEnqueues.remove(gid);
        enqueue.complete(result);
      }
    }));
    return enqueue.future;
  }

  Future<GalleryEnqueueResult> _enqueueGalleryWithDefaults(
    Gallery gallery,
    GalleryUrl galleryUrl,
    Completer<GalleryEnqueueResult> enqueue,
    GalleryDownloadGroupChoice group,
    bool downloadOriginal,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
  ) async {
    try {
      if (!_completer.isCompleted) {
        throw StateError('Gallery download service is not ready');
      }

      int pageCount = gallery.pageCount ?? 0;
      String title = gallery.title;
      String category = gallery.category;
      String publishTime = gallery.publishTime;
      GalleryDetail? detail;
      if (!_hasRequiredGalleryDownloadFields(pageCount, title, category, publishTime)) {
        if (await GalleryDao.containsGallery(galleryUrl.gid)) {
          return GalleryEnqueueResult.alreadyExists;
        }
        if (enqueue.isCompleted) {
          return GalleryEnqueueResult.cancelled;
        }

        try {
          if (ehRequest.activeGalleryMetadataCooldownUntil != null) {
            return GalleryEnqueueResult.failed;
          }
          final page = await ehRequest.requestDetailPage(
            galleryUrl: galleryUrl.url,
            useCacheIfAvailable: false,
            parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
          );
          if (enqueue.isCompleted) {
            return GalleryEnqueueResult.cancelled;
          }
          detail = page.galleryDetails;
          if (!_matchesGalleryIdentity(detail.galleryUrl, galleryUrl)) {
            throw StateError('Gallery details have a different identity');
          }

          pageCount = _validGalleryPageCount(pageCount) ? pageCount : detail.pageCount;
          final titles = SiteSetting.preferJapaneseTitle.isTrue
              ? [title, detail.japaneseTitle, detail.rawTitle]
              : [title, detail.rawTitle, detail.japaneseTitle];
          title = titles.nonNulls.firstWhereOrNull((candidate) => candidate.trim().isNotEmpty) ?? '';
          category = category.trim().isEmpty ? detail.category : category;
          publishTime = publishTime.trim().isEmpty ? detail.publishTime : publishTime;
          if (!_hasRequiredGalleryDownloadFields(pageCount, title, category, publishTime)) {
            throw StateError('Missing required gallery download metadata');
          }
        } catch (_) {
          if (!enqueue.isCompleted && (containGallery(galleryUrl.gid) || await GalleryDao.containsGallery(galleryUrl.gid))) {
            return GalleryEnqueueResult.alreadyExists;
          }
          rethrow;
        }
      }

      final submission = await _enqueueGallery(
        GalleryDownloadRequest(
          gid: galleryUrl.gid,
          token: galleryUrl.token,
          galleryUrl: galleryUrl.url,
          title: title,
          category: category,
          pageCount: pageCount,
          publishTime: publishTime,
          uploader: detail?.uploader ?? gallery.uploader,
          downloadOriginalImage: downloadOriginal,
          group: group.name,
          tags: tagMap2TagString(detail?.tags ?? gallery.tags),
          tagRefreshTime: DateTime.now().toString(),
        ),
        detail: detail,
        groupChoice: group,
        canCommit: () => !enqueue.isCompleted,
        onCreated: onCreated,
      );
      return submission.status;
    } catch (e, stackTrace) {
      if (enqueue.isCompleted) {
        return GalleryEnqueueResult.cancelled;
      }
      log.error('Could not enqueue gallery ${galleryUrl.gid}', e, stackTrace);
      return GalleryEnqueueResult.failed;
    }
  }

  Future<GalleryDownloadSubmission> downloadGallery(
    GalleryDownloadRequest request, {
    GalleryDownloadGroupChoice? confirmedGroup,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
  }) async {
    if (containGallery(request.gid)) {
      return const GalleryDownloadSubmission._(GalleryEnqueueResult.alreadyExists);
    }
    if (confirmedGroup?.name.trim().isEmpty == true) {
      return const GalleryDownloadSubmission._(GalleryEnqueueResult.failed);
    }
    try {
      final submission = await _enqueueGallery(request, groupChoice: confirmedGroup, onCreated: onCreated);
      if (submission._group case final group? when confirmedGroup != null) {
        await _rememberConfirmedGroup(group);
      }
      return submission;
    } on io.FileSystemException catch (e) {
      toast('brokenDownloadPathHint'.tr);
      log.error(e);
      log.uploadError(
        e,
        extraInfos: {
          'defaultDownloadPath': downloadSetting.defaultDownloadPath,
          'downloadPath': downloadSetting.downloadPath.value,
          'exists': pathService.getVisibleDir().existsSync(),
        },
      );
      return const GalleryDownloadSubmission._(GalleryEnqueueResult.failed);
    }
  }

  Future<void> _rememberConfirmedGroup(String group) async {
    try {
      await downloadSetting.rememberGalleryDownloadGroup(group);
    } catch (error, stack) {
      log.error('Could not save the last gallery download group', error, stack);
    }
  }

  // Serialize SQLite writes and their corresponding in-memory changes by GID.
  // Card metadata lookups run before entering this queue.
  Future<T> _mutateQueue<T>(int gid, Future<T> Function() mutate, {bool pageWrite = false}) => _mutateQueues([gid], mutate, pageWrite: pageWrite);

  Future<T> _mutateQueues<T>(List<int> gids, Future<T> Function() mutate, {bool pageWrite = false}) async {
    final previous = {
      for (final gid in gids)
        if (_queueMutations[gid] case final pending?) pending,
    };
    final done = Completer<void>();
    for (final gid in gids) {
      _queueMutations[gid] = done.future;
      if (!pageWrite) {
        _queueControlMutations[gid] = done.future;
      }
    }
    try {
      if (previous.isNotEmpty) {
        await Future.wait(previous);
      }
      return await mutate();
    } finally {
      for (final gid in gids) {
        if (identical(_queueMutations[gid], done.future)) {
          _queueMutations.remove(gid);
        }
        if (!pageWrite && identical(_queueControlMutations[gid], done.future)) {
          _queueControlMutations.remove(gid);
        }
      }
      done.complete();
      if (!pageWrite) {
        _downloadQueue.fill();
      }
    }
  }

  Future<void> _mutateMatchingGalleries(
    bool Function(GalleryDownloadInfo) matches,
    Future<void> Function(List<GalleryDownloadInfo>) mutate,
  ) {
    final candidates = galleryDownloadInfos.values.where(matches).toList();
    return _mutateQueues(
      [for (final gallery in candidates) gallery.gid],
      () => mutate(candidates.where((gallery) => identical(_findGalleryByGid(gallery.gid), gallery) && matches(gallery)).toList()),
    );
  }

  Future<GalleryDownloadSubmission> _enqueueGallery(
    GalleryDownloadRequest request, {
    GalleryDetail? detail,
    EHGalleryComicInfo? comicInfo,
    GalleryDownloadGroupChoice? groupChoice,
    bool Function()? canCommit,
    void Function(GalleryDownloadTaskIdentity)? onCreated,
    String? notificationBatch,
  }) {
    bool stopped() => _downloadClosed || canCommit?.call() == false;
    return _mutateQueue(request.gid, () async {
      if (stopped()) {
        return const GalleryDownloadSubmission._(GalleryEnqueueResult.cancelled);
      }
      if (containGallery(request.gid)) {
        return const GalleryDownloadSubmission._(GalleryEnqueueResult.alreadyExists);
      }

      final GalleryDownloadInfo? info;
      try {
        info = await _retryGalleryQueueWrite(
          () => appDb.transaction(() async {
            if (stopped()) {
              throw const _GalleryEnqueueCancelled();
            }
            var group = groupChoice?.name ?? request.group;
            if (groupChoice?.requiresExistingGroup == true) {
              await _reserveGalleryQueueWriter(appDb);
              if (!await GalleryGroupDao.containsGalleryGroup(group)) {
                group = 'default'.tr;
              }
            }
            if (stopped()) {
              throw const _GalleryEnqueueCancelled();
            }
            final gallery = _toGalleryDownloadedData(request, DownloadStatus.downloading, group: group);
            if (!await _insertGalleryAndGroup(gallery)) {
              return null;
            }

            // Finish local preparation before committing an entry the user can see.
            io.Directory(downloadSetting.downloadPath.value).createSync(recursive: true);
            final info = _createGalleryInfo((await GalleryDao.selectQueueEntries(appDb, gids: [gallery.gid])).single);
            await info.ensureImagesLoaded();
            if (stopped()) {
              throw const _GalleryEnqueueCancelled();
            }
            if (notificationBatch != null) {
              await GalleryDownloadBatchDao.addMembers(appDb, notificationBatch, [info._downloadRun]);
              if (stopped()) {
                throw const _GalleryEnqueueCancelled();
              }
            }
            return info;
          }),
          // A second app instance may briefly own SQLite's writer lock. Only
          // retry the local transaction, whose insert still checks the GID.
          canRetry: () => !stopped(),
        );
      } on _GalleryEnqueueCancelled {
        return const GalleryDownloadSubmission._(GalleryEnqueueResult.cancelled);
      }

      if (info == null) {
        return const GalleryDownloadSubmission._(GalleryEnqueueResult.alreadyExists);
      }

      _registerGalleryInfo(info);
      final task = (gid: info.gid, taskId: info.taskId);
      try {
        onCreated?.call(task);
      } catch (error, stack) {
        log.error('Could not report a newly queued gallery', error, stack);
      }
      _queueNewGallery(info, detail: detail, comicInfo: comicInfo);
      _saveGalleryMetadataInDisk(info);

      log.info('Begin to download gallery: ${info.title}, original: ${info.downloadOriginalImage}');
      return GalleryDownloadSubmission._(GalleryEnqueueResult.queued, task: task, group: info.group);
    });
  }

  void _queueNewGallery(GalleryDownloadInfo gallery, {GalleryDetail? detail, EHGalleryComicInfo? comicInfo}) {
    if (_downloadClosed) {
      return;
    }
    if (detail != null || comicInfo != null || downloadSetting.activeGalleryLimit.value == null) {
      unawaited(_generateComicInfoInDisk(gallery, run: gallery._downloadRun, detail: detail, comicInfo: comicInfo));
    } else {
      gallery._checkComicInfoOnStart = true;
    }
    _submitGalleryDownloadTask(gallery);
  }

  void _submitGalleryDownloadTask(GalleryDownloadInfo info, {bool deferAdmission = false}) {
    _downloadQueue.submit(info, 0, _GalleryDownloadTaskRunner(this, info).downloadGallery, deferAdmission: deferAdmission);
  }

  /// Convert a [GalleryDownloadRequest] BO to the DB-row shape for internal
  /// persistence. Status, sortOrder, insertTime, and priority are service-
  /// owned — callers cannot set them.
  GalleryDownloadedData _toGalleryDownloadedData(GalleryDownloadRequest request, DownloadStatus status, {String? group}) {
    /// Compute sanitizedTitle up-front so the row is born with the path that
    /// will be frozen for the lifetime of this download task.
    final int reservedBytes = utf8.encode('${request.gid} - ').length;
    return GalleryDownloadedData(
      gid: request.gid,
      token: request.token,
      title: request.title,
      category: request.category,
      pageCount: request.pageCount,
      galleryUrl: request.galleryUrl,
      oldVersionGalleryUrl: request.oldVersionGalleryUrl,
      uploader: request.uploader,
      publishTime: request.publishTime,
      downloadStatusIndex: status.index,
      insertTime: DateTime.now().toString(),
      downloadOriginalImage: request.downloadOriginalImage,
      priority: request.priority ?? defaultDownloadGalleryPriority,
      sortOrder: request.sortOrder ?? 0,
      groupName: group ?? request.group,
      tags: request.tags,
      tagRefreshTime: request.tagRefreshTime,
      sanitizedTitle: DownloadPathResolver.computeSanitizedGalleryTitle(request.title, reservedBytes),
    );
  }

  Future<void> pauseAllDownloadGallery() => _mutateMatchingGalleries(GalleryBatchAction.pause.accepts, _pauseAllDownloadGallery);

  /// Runs inside the caller's gallery and page status transaction.
  Future<Set<int>> _changeDownloadStatuses(
    List<GalleryDownloadInfo> galleries,
    DownloadStatus from,
    DownloadStatus to, {
    _GalleryStopOrigin? origin,
  }) async {
    final identities = {for (final gallery in galleries) gallery.gid: gallery._downloadRun};
    final changed = <int>{};
    if (origin != null) {
      // A site-wide stop is valid only if the failing attempt still owns
      // its row and is the one that stopped it.
      final gallery = origin.gallery;
      await _reserveGalleryQueueWriter(appDb);
      if (!origin.isCurrent() ||
          identities.remove(gallery.gid) != origin.run ||
          !await origin.isPageCurrent() ||
          await GalleryDao.updateStatusForTask(gallery.gid, origin.run, from.index, to.index) == 0) {
        return changed;
      }
      changed.add(gallery.gid);
    }
    changed.addAll(await GalleryDao.updateStatusesForTasks(identities, from.index, to.index));
    await GalleryImageDao.updateImageStatusByGids(changed, from.index, to.index);
    return changed;
  }

  Future<void> _pauseAllDownloadGallery(List<GalleryDownloadInfo> downloading, {_GalleryStopOrigin? origin}) async {
    if (downloading.isEmpty) {
      return;
    }
    final failedRun = origin == null || origin.gallery._everDownloaded ? null : origin.run;
    final (changed, batches) = await appDb.transaction(() async {
      final changed = await _changeDownloadStatuses(downloading, DownloadStatus.downloading, DownloadStatus.paused, origin: origin);
      final batches = await _settleNotificationMembers(
        [for (final gallery in downloading) if (changed.contains(gallery.gid) && gallery._downloadRun != failedRun) gallery._downloadRun],
        GalleryDownloadBatchOutcome.skipped,
      );
      if (origin != null && failedRun != null && changed.contains(origin.gallery.gid)) {
        batches.addAll(await _settleNotificationMembers([failedRun], GalleryDownloadBatchOutcome.failed));
      }
      return (changed, batches);
    });
    final affected = downloading.where((gallery) => changed.contains(gallery.gid)).toList();
    // Remove all affected galleries before an admission or metadata flush
    // can run, including entries that were waiting for a gallery slot.
    for (final gallery in affected) {
      _pauseGalleryInMemory(gallery);
      _updateImageStatusesInMemory(gallery, DownloadStatus.downloading, DownloadStatus.paused);
    }
    if (origin != null && changed.contains(origin.gallery.gid)) {
      _publishGalleryFailure(origin.gallery, origin.run, origin.message, batches[origin.run]);
    }
    await _publishReadyNotificationBatches(batches.values.toSet());
    for (final gallery in affected) {
      await _flushMetadataSave(gallery);
    }
  }

  GalleryDownloadInfo? _findGalleryByGid(int gid) => galleryDownloadInfos[gid];

  /// Validate a task after an await, including replacement under the same GID.
  ///
  /// A null return means a concurrent path (deleteGallery, completed
  /// download, _pauseOnSiteError, etc.) has mutated or removed the entry —
  /// the caller should bail out of its remaining in-memory mutations to
  /// avoid (a) null-bang crashes from `galleryDownloadInfos[gid]!` and
  /// (b) overwriting the winning path's state with stale values. DB writes
  /// that already landed in the transaction remain authoritative.
  GalleryDownloadInfo? _liveInfoOrSkip(GalleryDownloadInfo gallery, DownloadStatus expected) {
    if (_taskHasBeenRemoved(gallery) || gallery.downloadProgress.downloadStatus != expected) {
      return null;
    }
    return gallery;
  }

  Future<void> pauseDownloadGalleryByGid(int gid) async {
    GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery != null) {
      return pauseDownloadGallery(gallery);
    }
  }

  Future<void> pauseDownloadGallery(GalleryDownloadInfo gallery) =>
      _mutateQueue(gallery.gid, () => _setSingleGalleryStatus(gallery, DownloadStatus.downloading, DownloadStatus.paused));

  /// A new button action follows the same task across attempts. Its effects
  /// and the batch settlement use the run observed under the writer lock.
  Future<void> _setSingleGalleryStatus(
    GalleryDownloadInfo gallery,
    DownloadStatus from,
    DownloadStatus to, {
    bool flushOnPause = true,
  }) async {
    if (_downloadClosed || _taskHasBeenRemoved(gallery)) {
      return;
    }
    final db = appDb;
    final result = await _retryGalleryQueueWrite(
      () => db.transaction(() async {
        await _reserveGalleryQueueWriter(db);
        final entry = (await GalleryDao.selectQueueEntries(db, gids: [gallery.gid])).singleOrNull;
        if (_downloadClosed || entry == null || entry.taskId != gallery.taskId) {
          return null;
        }

        final run = (taskId: entry.taskId, attempt: entry.attempt);
        final current = DownloadStatus.values[entry.gallery.downloadStatusIndex];
        final changed = current == from && await GalleryDao.updateStatusForTask(gallery.gid, run, from.index, to.index) != 0;
        String? batchId;
        if (changed) {
          await GalleryImageDao.updateImageStatusByGallery(gallery.gid, from.index, to.index);
          if (to == DownloadStatus.paused) {
            final batches = await _settleNotificationMembers([run], GalleryDownloadBatchOutcome.skipped);
            batchId = batches[run];
          }
        } else if (current == gallery.downloadProgress.downloadStatus && run == gallery._downloadRun) {
          return null;
        }
        final rows = await GalleryImageDao.selectImagesByGalleryId(gallery.gid);
        return (entry: entry, status: changed ? to : current, changed: changed, rows: rows, batchId: batchId);
      }),
      canRetry: () => !_downloadClosed,
    );
    if (result == null) {
      return;
    }

    final wasCompleted = gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded;
    final startsRun = result.changed && result.status == DownloadStatus.downloading;
    final sameAttempt = gallery._downloadAttempt == result.entry.attempt;
    gallery.downloadProgress.downloadStatus = result.status;
    _cancelGalleryTasks(gallery);
    if (!sameAttempt) {
      gallery.imageHrefs.fillRange(0, gallery.imageHrefs.length, null);
      gallery._speedComputer?.dispose();
      gallery._speedComputer = null;
    }
    gallery._downloadAttempt = result.entry.attempt + (startsRun ? 1 : 0);
    gallery._everDownloaded = result.entry.everDownloaded;
    gallery._databaseScopeBaseline = result.entry.revision + (result.changed ? 1 : 0) - gallery.queueRevision;
    gallery._setImagesFromRows(result.rows, keepRuntimeFields: sameAttempt);
    if (result.status == DownloadStatus.downloaded) {
      gallery.evictImages();
    }
    if (wasCompleted != (result.status == DownloadStatus.downloaded)) {
      _notifyCompletedGalleryChanged(gallery.gid);
    }
    _publishGalleryActivity(gallery);
    update([galleryQueueStatusChangedId, '$galleryDownloadProgressId::${gallery.gid}', '$downloadImageId::${gallery.gid}']);
    if (startsRun && !_downloadClosed) {
      gallery.cancelToken = CancelToken();
      _saveGalleryMetadataInDisk(gallery);
      _submitGalleryDownloadTask(gallery);
    }
    if (result.batchId case final batchId?) {
      await _publishReadyNotificationBatches({batchId});
    }
    if (result.changed && result.status == DownloadStatus.paused) {
      if (flushOnPause) {
        await _flushMetadataSave(gallery);
      } else {
        _saveGalleryMetadataInDisk(gallery);
      }
    }
    // Selection observers apply committed queue changes in a microtask.
    await Future<void>.value();
  }

  Future<void> _pauseFailedDownload(_GalleryStopOrigin origin) async {
    final (gallery: gallery, run: run, message: message, isCurrent: isCurrent, isPageCurrent: isPageCurrent) = origin;
    final outcome = gallery._everDownloaded ? GalleryDownloadBatchOutcome.skipped : GalleryDownloadBatchOutcome.failed;
    final (saved, batchId) = await appDb.transaction(() async {
      await _reserveGalleryQueueWriter(appDb);
      if (!isCurrent() || !await isPageCurrent() || await GalleryDao.updateStatusForTask(
        gallery.gid, run, DownloadStatus.downloading.index, DownloadStatus.paused.index,
      ) == 0) {
        return (false, null);
      }
      await GalleryImageDao.updateImageStatusByGallery(gallery.gid, DownloadStatus.downloading.index, DownloadStatus.paused.index);
      final batches = await _settleNotificationMembers([run], outcome);
      return (true, batches[run]);
    });
    if (!saved) {
      return;
    }

    _pauseGalleryInMemory(gallery);
    _updateImageStatusesInMemory(gallery, DownloadStatus.downloading, DownloadStatus.paused);
    _publishGalleryFailure(gallery, run, message, batchId);
    if (batchId != null) {
      await _publishReadyNotificationBatches({batchId});
    }
    await _flushMetadataSave(gallery, run: run);

    log.info('Pause download gallery: ${gallery.title}');
  }

  void _pauseGalleryInMemory(GalleryDownloadInfo gallery) {
    gallery.downloadProgress.downloadStatus = DownloadStatus.paused;
    _cancelGalleryTasks(gallery);
    _publishGalleryActivity(gallery);
    update([galleryQueueStatusChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
  }

  void _cancelGalleryTasks(GalleryDownloadInfo gallery) {
    final attempts = gallery._pageAttempts;
    gallery._pageAttempts = null;
    gallery._checkCompletionAfterPageRace = false;
    if (attempts != null) {
      for (final attempt in attempts.values) {
        attempt.cancel();
        if (attempt.prioritized && !_downloadClosed) {
          update(['$downloadImageId::${gallery.gid}::${attempt.serialNo}']);
        }
      }
    }
    gallery.cancelToken.cancel();
    _downloadQueue.cancel(gallery);
  }

  void _updateImageStatusesInMemory(GalleryDownloadInfo gallery, DownloadStatus from, DownloadStatus to) {
    for (final image in gallery.images ?? <GalleryImage?>[]) {
      if (image?.downloadStatus == from) {
        image?.downloadStatus = to;
        update(['$downloadImageId::${gallery.gid}']);
      }
    }
  }

  Future<void> resumeAllDownloadGallery() => _mutateMatchingGalleries(GalleryBatchAction.resume.accepts, _resumeAllDownloadGallery);

  Future<void> _resumeAllDownloadGallery(List<GalleryDownloadInfo> paused) async {
    if (paused.isEmpty) {
      return;
    }

    final batchId = _newNotificationBatch(paused.length);
    final changed = await appDb.transaction(() async {
      final changed = await _changeDownloadStatuses(paused, DownloadStatus.paused, DownloadStatus.downloading);
      if (batchId != null) {
        await GalleryDownloadBatchDao.addMembers(appDb, batchId, [
          for (final gallery in paused)
            if (changed.contains(gallery.gid) && !gallery._everDownloaded) gallery._nextDownloadRun,
        ]);
      }
      return changed;
    });
    for (final gallery in paused) {
      if (!changed.contains(gallery.gid)) {
        continue;
      }
      _resumeGalleryInMemory(gallery);
      _updateImageStatusesInMemory(gallery, DownloadStatus.paused, DownloadStatus.downloading);
      _saveGalleryMetadataInDisk(gallery);
      _submitGalleryDownloadTask(gallery);
    }
  }

  Future<void> resumeDownloadGalleryByGid(int gid) async {
    GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery != null) {
      return resumeDownloadGallery(gallery);
    }
  }

  Future<void> resumeDownloadGallery(GalleryDownloadInfo gallery) =>
      _mutateQueue(gallery.gid, () => _setSingleGalleryStatus(gallery, DownloadStatus.paused, DownloadStatus.downloading));

  void _resumeGalleryInMemory(GalleryDownloadInfo gallery) {
    gallery._downloadAttempt++;
    gallery.downloadProgress.downloadStatus = DownloadStatus.downloading;
    gallery.cancelToken = CancelToken();
    update([galleryQueueStatusChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
  }

  Future<void> deleteGalleryByGid(int gid) async {
    GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery != null) {
      return deleteGallery(gallery);
    }
  }

  Future<void> deleteGallery(GalleryDownloadInfo gallery, {bool deleteImages = true}) async {
    await _deleteGallery(gallery, deleteImages: deleteImages);
  }

  Future<bool> _deleteGallery(GalleryDownloadInfo gallery, {required bool deleteImages}) {
    _repair.invalidate(gallery);
    return _mutateQueue(gallery.gid, () async {
      if (_taskHasBeenRemoved(gallery)) {
        return false;
      }
      await _setSingleGalleryStatus(gallery, DownloadStatus.downloading, DownloadStatus.paused, flushOnPause: deleteImages);
      final hadPendingMetadata = _metadataStore._dirty.containsKey(gallery.gid);
      await _metadataStore.cancelAndWait(gallery.gid);

      final diskScope = GalleryBatchDiskScope._capture(
        downloadSetting.downloadPath.value,
        _repair._pathRevision,
        [GalleryBatchTarget(gallery)],
        subdirectory: deleteImages ? null : SuperResolutionService.imageDirName,
      );
      if (deleteImages && diskScope == null) {
        return false;
      }
      final db = appDb;
      final staging = diskScope == null
          ? null
          : _GalleryRemovalStaging(
              diskScope,
              temporaryParent: deleteImages ? null : path.dirname(diskScope._directories[gallery.gid]!.path),
            );
      final Map<GalleryDownloadRun, String>? batches;
      _StagedGalleryImage? restoreSnapshot;
      try {
        batches = await db.transaction(() async {
          await _reserveGalleryQueueWriter(db);
          final entry = (await GalleryDao.selectQueueEntries(db, gids: [gallery.gid])).singleOrNull;
          if (entry == null || entry.taskId != gallery.taskId) {
            return null;
          }
          if (staging != null) {
            final scope = staging.scope;
            final directory = scope._directories[gallery.gid]!;
            final album = path.normalize(DownloadPathResolver.computeGalleryDownloadAbsolutePath(entry.gallery));
            final selected = deleteImages ? album : path.join(album, SuperResolutionService.imageDirName);
            if (directory.path != selected ||
                (directory.identity.type != io.FileSystemEntityType.notFound && !await _hasCurrentDownloadRoot(db, scope._root)) ||
                _repair._pathChanges != 0 ||
                _repair._pathRevision != scope._pathRevision ||
                path.normalize(downloadSetting.downloadPath.value) != scope._root) {
              throw const _GalleryBatchChanged();
            }
            if (!deleteImages &&
                (io.Directory(album).existsSync() || (hadPendingMetadata && scope._rootIdentity.type == io.FileSystemEntityType.directory))) {
              if (!await _hasCurrentDownloadRoot(db, scope._root, allowUnset: true)) {
                throw const _GalleryBatchChanged();
              }
              // A peer may have committed a page after our last flush. Save
              // the surviving album's current rows before removing them.
              final snapshot = restoreSnapshot = await _metadataStore._stageSnapshot(entry.gallery, scope._root, gallery: gallery, scope: scope);
              snapshot.backUpMetadata();
            }
          }
          await GalleryImageDao.deleteImagesWithGid(gallery.gid);
          await SuperResolutionInfoDao.deleteSuperResolutionInfo(gallery.gid, SuperResolutionType.gallery.index);
          await GalleryDao.deleteGallery(gallery.gid);
          final batches = await _settleNotificationMembers(
            [(taskId: entry.taskId, attempt: entry.attempt)],
            GalleryDownloadBatchOutcome.skipped,
          );
          staging?.move(entry);
          if (restoreSnapshot case final snapshot?) {
            _metadataStore._publishSnapshot(snapshot);
          }
          return batches;
        });
      } catch (error) {
        try {
          restoreSnapshot?.rollBackMetadata();
        } finally {
          await staging?.restoreAfterRollback(db);
        }
        if (error is _GalleryBatchChanged) {
          return false;
        }
        rethrow;
      } finally {
        restoreSnapshot?.discard();
      }
      if (batches == null) {
        return false;
      }
      // The directory is staged before the task ID can be replaced.
      superResolutionService.forgetDeletedGallery(gallery.gid);
      _retirePendingEnqueues(gallery.gid);
      _clearGalleryInfoInMemory(gallery);
      await _publishReadyNotificationBatches(batches.values.toSet());
      await staging?.cleanup();
      return true;
    });
  }

  /// Update local downloaded gallery if there's a new version.
  Future<void> updateGallery(GalleryDownloadInfo oldGallery, GalleryUrl newVersionGalleryUrl) async {
    log.info('update gallery: ${oldGallery.title}');

    GalleryDetail newGalleryDetail;
    try {
      ({GalleryDetail galleryDetails, String apikey}) detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(galleryUrl: newVersionGalleryUrl.url, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: _maxRetryTimes,
      );
      newGalleryDetail = detailPageInfo.galleryDetails;
    } on DioException catch (e) {
      log.info('${'updateGalleryError'.tr}, reason: ${e.errorMsg}');
      snack('updateGalleryError'.tr, e.errorMsg ?? '', isShort: true);
      return;
    } on EHSiteException catch (e) {
      log.info('${'updateGalleryError'.tr}, reason: ${e.message}');
      snack('updateGalleryError'.tr, e.message, isShort: true);
      pauseAllDownloadGallery();
      return;
    }

    GalleryDownloadRequest newGalleryRequest = GalleryDownloadRequest(
      gid: newGalleryDetail.galleryUrl.gid,
      token: newGalleryDetail.galleryUrl.token,
      title: newGalleryDetail.japaneseTitle ?? newGalleryDetail.rawTitle,
      category: newGalleryDetail.category,
      pageCount: newGalleryDetail.pageCount,
      galleryUrl: newGalleryDetail.galleryUrl.url,
      uploader: newGalleryDetail.uploader,
      publishTime: newGalleryDetail.publishTime,
      downloadOriginalImage: oldGallery.downloadOriginalImage,
      group: oldGallery.group,
      tags: tagMap2TagString(newGalleryDetail.tags),
      tagRefreshTime: DateTime.now().toString(),
      oldVersionGalleryUrl: oldGallery.galleryUrl,
    );

    downloadGallery(newGalleryRequest);
  }

  Future<void> reDownloadGalleryByGid(int gid) async {
    GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery != null) {
      return reDownloadGallery(gallery);
    }
  }

  Future<void> reDownloadGallery(GalleryDownloadInfo gallery) async {
    log.info('Re-download gallery: ${gallery.gid}');

    GalleryDownloadRequest request = gallery.toGalleryDownloadRequest();
    if (await _deleteGallery(gallery, deleteImages: true)) {
      await downloadGallery(request);
    }
  }

  /// Refreshes the bound task before replacing work for one incomplete page.
  Future<DownloadPageRetryResult> retryIncompletePage(GalleryDownloadInfo gallery, int serialNo) async {
    if (_downloadClosed || !_completer.isCompleted || _taskHasBeenRemoved(gallery) || serialNo < 0 || serialNo >= gallery.pageCount) {
      return DownloadPageRetryResult.unavailable;
    }
    return _mutateQueue(gallery.gid, pageWrite: true, () async {
      if (!await _refreshDownloadFromDatabase(gallery, serialNo: serialNo)) {
        return DownloadPageRetryResult.unavailable;
      }
      final status = gallery.downloadProgress.downloadStatus;
      if (status == DownloadStatus.downloaded || gallery.imageAtSync(serialNo)?.downloadStatus == DownloadStatus.downloaded) {
        return DownloadPageRetryResult.completed;
      }
      if (status == DownloadStatus.paused) {
        return DownloadPageRetryResult.paused;
      }
      if (status != DownloadStatus.downloading || gallery.cancelToken.isCancelled) {
        return DownloadPageRetryResult.unavailable;
      }
      if (isPageRetryInProgress(gallery, serialNo)) {
        return DownloadPageRetryResult.alreadyQueued;
      }
      _GalleryDownloadTaskRunner(this, gallery).replaceImageAttempt(serialNo, prioritize: true);
      update(['$downloadImageId::${gallery.gid}::$serialNo']);
      return DownloadPageRetryResult.queued;
    });
  }

  /// Called under the local gallery mutation lock. The task and image reads
  /// share one SQLite snapshot, including when a peer advances the attempt.
  Future<bool> _refreshDownloadFromDatabase(GalleryDownloadInfo gallery, {int? serialNo}) async {
    bool isBound() => !_downloadClosed && !_taskHasBeenRemoved(gallery);
    if (!isBound()) {
      return false;
    }
    final gid = gallery.gid;
    final progress = gallery.downloadProgress;
    final ({GalleryQueueEntry entry, List<ImageData> rows, bool allPages})? snapshot;
    try {
      final db = appDb;
      snapshot = await db.transaction(() async {
        final entry = (await GalleryDao.selectQueueEntries(db, gids: [gid])).singleOrNull;
        if (entry == null || entry.taskId != gallery.taskId) {
          return null;
        }
        if (serialNo != null &&
            gallery.images != null &&
            entry.attempt == gallery._downloadAttempt &&
            entry.gallery.downloadStatusIndex == progress.downloadStatus.index) {
          final row = await GalleryImageDao.selectImage(gid, serialNo);
          return (entry: entry, rows: [if (row != null) row], allPages: false);
        }
        final rows = await GalleryImageDao.selectImagesByGalleryId(gid);
        return (entry: entry, rows: rows, allPages: true);
      });
    } catch (error, stack) {
      log.error('Refresh gallery download failed, gid: $gid', error, stack);
      return false;
    }
    if (!isBound()) {
      return false;
    }
    if (snapshot == null) {
      _clearGalleryInfoInMemory(gallery);
      if (gallery.imagesRetained) {
        update([for (int i = 0; i < gallery.pageCount; i++) '$downloadImageId::$gid::$i']);
      }
      return false;
    }

    final (entry: entry, rows: rows, allPages: allPages) = snapshot;
    final oldStatus = progress.downloadStatus;
    final oldCount = progress.curCount;
    final status = DownloadStatus.values[entry.gallery.downloadStatusIndex];
    final attemptChanged = entry.attempt != gallery._downloadAttempt;
    final runChanged = attemptChanged || status != oldStatus;
    if (runChanged) {
      progress.downloadStatus = status;
      // Follow a peer's attempt for display. A local resume installs a fresh worker token.
      _cancelGalleryTasks(gallery);
      if (attemptChanged) {
        gallery.imageHrefs.fillRange(0, gallery.pageCount, null);
        gallery._speedComputer?.dispose();
        gallery._speedComputer = null;
      }
      gallery._downloadAttempt = entry.attempt;
      gallery._databaseScopeBaseline = entry.revision - gallery.queueRevision;
    }
    gallery._everDownloaded = entry.everDownloaded;

    final changedPages = <int>[];
    if (allPages) {
      if (gallery.images != null) {
        final rowsByIndex = {for (final row in rows) row.serialNo: row};
        for (int index = 0; index < gallery.pageCount; index++) {
          if (gallery._pageRow(index) != rowsByIndex[index]) {
            changedPages.add(index);
          }
        }
      }
      gallery._setImagesFromRows(rows, keepRuntimeFields: true);
    } else {
      final row = rows.singleOrNull;
      if (gallery._pageRow(serialNo!) != row) {
        gallery._setPageFromRow(serialNo, row);
        changedPages.add(serialNo);
      }
    }
    if (runChanged) {
      if ((oldStatus == DownloadStatus.downloaded) != (status == DownloadStatus.downloaded)) {
        _notifyCompletedGalleryChanged(gid);
      }
      _publishGalleryActivity(gallery);
    }
    update([
      if (runChanged) ...[galleryQueueStatusChangedId, '$galleryDownloadSuccessId::$gid'],
      if (runChanged || progress.curCount != oldCount) '$galleryDownloadProgressId::$gid',
      for (final index in changedPages) ...['$downloadImageId::$gid::$index', '$downloadImageUrlId::$gid::$index'],
    ]);
    if (serialNo != null && status == DownloadStatus.downloaded) {
      gallery.evictImages();
    }
    return true;
  }

  bool isPageRetryInProgress(GalleryDownloadInfo gallery, int serialNo) =>
      !_downloadClosed && !_taskHasBeenRemoved(gallery) && (gallery._pageAttempts?[serialNo]?.prioritized ?? false);

  Future<void> reDownloadImage(int gid, int serialNo) async {
    final GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery == null) {
      return;
    }
    _repair.invalidate(gallery);
    final run = gallery._downloadRun;
    final status = gallery.downloadProgress.downloadStatus;
    await _mutateQueue(gid, () => _reDownloadImage(gallery, serialNo, run, status));
  }

  Future<void> _reDownloadImage(GalleryDownloadInfo gallery, int serialNo, GalleryDownloadRun run, DownloadStatus status) async {
    final gid = gallery.gid;
    if (_downloadClosed ||
        _liveInfoOrSkip(gallery, status) == null ||
        gallery._downloadRun != run ||
        (status == DownloadStatus.downloading && gallery.cancelToken.isCancelled) ||
        serialNo < 0 ||
        serialNo >= gallery.pageCount) {
      return;
    }
    await gallery.ensureImagesLoaded();
    final expected = gallery._pageRow(serialNo);
    if (expected == null) {
      return;
    }

    final startsRun = status != DownloadStatus.downloading;
    final activeRun = startsRun ? (taskId: run.taskId, attempt: run.attempt + 1) : run;
    final db = appDb;
    final reloadKey = gallery.imageAtSync(serialNo)?.reloadKey;
    final ImageData? invalidated;
    try {
      invalidated = await db.transaction(() async {
        await _reserveGalleryQueueWriter(db);
        if (_downloadClosed || await GalleryDao.selectGalleryForRun(gid, run, status: status.index) == null) {
          return null;
        }
        if (startsRun && await GalleryDao.updateStatusForTask(gid, run, status.index, DownloadStatus.downloading.index) == 0) {
          return null;
        }
        final page = await _invalidatePageSource(expected, activeRun);
        if (page == null) {
          throw const _PagePublicationRejected();
        }
        return page;
      });
    } on _PagePublicationRejected {
      return;
    }
    if (invalidated == null) {
      return;
    }
    final progress = gallery.downloadProgress;
    final downloaded = progress.hasDownloaded;
    if (status == DownloadStatus.downloaded) {
      progress.hasDownloaded = downloaded;
    }
    if (startsRun) {
      _resumeGalleryInMemory(gallery);
      if (status == DownloadStatus.downloaded) {
        _notifyCompletedGalleryChanged(gid);
      }
    }
    gallery._rememberInvalidatedPage(invalidated);
    if (downloaded[serialNo]) {
      progress.curCount--;
    }
    downloaded[serialNo] = false;
    gallery.speedComputer.resetProgress(serialNo);

    _publishImageChange(gallery, serialNo, activeRun);
    update(['$galleryDownloadSuccessId::${gallery.gid}', '$galleryDownloadProgressId::${gallery.gid}']);
    _GalleryDownloadTaskRunner(this, gallery).replaceImageAttempt(serialNo, refreshUrl: true, reloadKey: reloadKey);
    await _flushMetadataSave(gallery, run: activeRun);
  }

  Future<bool> assignPriority(GalleryDownloadInfo gallery, int priority) => _mutateQueue(gallery.gid, () async {
        if (_taskHasBeenRemoved(gallery) || !await _metadataStore.saveUserChange(gallery, priority: priority)) {
          return false;
        }
        gallery.priority = priority;
        _downloadQueue.updateOrder(gallery, priorityChanged: true);
        update([galleryQueueChangedId]);
        log.info('Assign priority, gid: ${gallery.gid}, priority: $priority');
        return true;
      });

  Future<bool> updateGroupByGid(int gid, String group) async {
    GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    if (gallery != null) {
      return updateGroup(gallery, group);
    }
    return false;
  }

  Future<bool> updateGroup(GalleryDownloadInfo gallery, String group) => _mutateQueue(gallery.gid, () => _updateGroup(gallery, group));

  Future<bool> _updateGroup(GalleryDownloadInfo gallery, String group) async {
    if (!identical(_findGalleryByGid(gallery.gid), gallery)) {
      return false;
    }

    if (!await _metadataStore.saveUserChange(gallery, group: group)) {
      return false;
    }

    if (!allGroups.contains(group)) {
      allGroups.add(group);
    }
    gallery.group = group;
    _invalidateGalleriesCache();
    update([galleryQueueChangedId]);

    return true;
  }

  Future<void> renameGroup(String oldGroup, String newGroup) =>
      _mutateMatchingGalleries((gallery) => gallery.group == oldGroup, (galleries) => _renameGroup(oldGroup, newGroup, galleries));

  Future<void> _renameGroup(String oldGroup, String newGroup, List<GalleryDownloadInfo> galleriesInGroup) async {
    await appDb.transaction(() async {
      if (!allGroups.contains(newGroup) && !await _addGroup(newGroup)) {
        return;
      }

      for (GalleryDownloadInfo g in galleriesInGroup) {
        g.group = newGroup;
        await _updateGalleryInDatabase(
          GalleryDownloadedCompanion(gid: Value(g.gid), groupName: Value(newGroup)),
        );
      }

      await _deleteGroup(oldGroup);
    });

    /// Mark dirty after the transaction commits — `_saveGalleryMetadataInDisk`
    /// schedules a throttled disk write via timer, which must not be armed
    /// inside a DB transaction (the write would race with rollback).
    for (GalleryDownloadInfo g in galleriesInGroup) {
      _saveGalleryMetadataInDisk(g);
    }

    _invalidateGalleriesCache();
    update([galleryQueueChangedId]);
  }

  Future<void> deleteGroup(String group) {
    return _deleteGroup(group).whenComplete(() => update([galleryQueueChangedId]));
  }

  Future<void> updateGalleryOrder(List<GalleryDownloadInfo> galleries) {
    final order = {for (final gallery in galleries) gallery: gallery.sortOrder};
    return _mutateQueues([for (final gallery in order.keys) gallery.gid], () async {
      final saved = await appDb.transaction(() async {
        await _reserveGalleryQueueWriter(appDb);
        final entries = await _readBatchEntries(appDb, order.keys.map((gallery) => gallery.gid));
        final updated = <GalleryDownloadInfo>[];
        for (final gallery in order.keys) {
          if (!_taskHasBeenRemoved(gallery) && entries[gallery.gid]?.taskId == gallery._databaseTaskId) {
            await _updateGalleryInDatabase(
              GalleryDownloadedCompanion(gid: Value(gallery.gid), sortOrder: Value(order[gallery]!)),
            );
            updated.add(gallery);
          }
        }
        return updated;
      });

      for (final gallery in saved) {
        gallery.sortOrder = order[gallery]!;
        _downloadQueue.updateOrder(gallery);
        _saveGalleryMetadataInDisk(gallery);
      }
      _invalidateGalleriesCache();
    });
  }

  Future<void> updateGroupOrder(int beforeIndex, int afterIndex) async {
    if (afterIndex == allGroups.length - 1) {
      allGroups.add(allGroups.removeAt(beforeIndex));
    } else {
      allGroups.insert(afterIndex, allGroups.removeAt(beforeIndex));
    }

    log.info('Update group order: $allGroups');

    await appDb.transaction(() async {
      for (int i = 0; i < allGroups.length; i++) {
        await GalleryGroupDao.updateGalleryGroupOrder(allGroups[i], i);
      }
    });
  }

  bool isUpdatingDependent(int gid) {
    final GalleryDownloadInfo? gallery = _findGalleryByGid(gid);
    return gallery != null && hasUpdatingDependent([gallery]);
  }

  bool hasUpdatingDependent(Iterable<GalleryDownloadInfo> targets) {
    final urls = targets.map((gallery) => gallery.galleryUrl).toSet();
    // Check the first dependent in gallery order for each selected URL.
    for (final gallery in galleries) {
      if (urls.remove(gallery.oldVersionGalleryUrl) && gallery.downloadProgress.downloadStatus != DownloadStatus.downloaded) {
        return true;
      }
    }
    return false;
  }

  /// Use metadata in each gallery folder to restore download status, then sync to database.
  /// This is used after re-install app, or share download folder to another user.
  ///
  /// Concurrent calls are coalesced — if a restore is already in flight, the
  /// caller awaits the same future instead of starting a second pass (which
  /// would race on DB inserts and double-count galleries).
  Future<int>? _restoreTasksFuture;

  Future<int> restoreTasks() async {
    await completed;
    if (_downloadClosed) {
      return 0;
    }

    /// Coalesce concurrent triggers (e.g. user taps "restore" while the
    /// auto-restore on startup is still running). The second caller awaits
    /// the first's result.
    if (_restoreTasksFuture != null) {
      return _restoreTasksFuture!;
    }
    _restoreTasksFuture = _doRestoreTasks();
    try {
      return await _restoreTasksFuture!;
    } finally {
      _restoreTasksFuture = null;
    }
  }

  Future<int> _doRestoreTasks() async {
    final root = downloadSetting.downloadPath.value;
    final downloadDir = io.Directory(root);
    if (!downloadDir.existsSync()) {
      return 0;
    }

    final List<String> galleryDirPaths = downloadDir.listSync().whereType<io.Directory>().map((d) => d.path).toList();
    if (galleryDirPaths.isEmpty) {
      return 0;
    }

    ({GalleryDownloadedData gallery, List<GalleryImage?> images})? readMetadata(String directory) {
      try {
        return _GalleryMetadataStore.readForRestore(io.Directory(directory));
      } catch (e, st) {
        log.error('Read gallery metadata failed: $directory', e, st);
        return null;
      }
    }

    int restoredCount = 0;
    for (final directory in galleryDirPaths) {
      if (_downloadClosed) {
        break;
      }
      final restored = readMetadata(directory);
      if (restored == null) {
        continue;
      }

      final gid = restored.gallery.gid;
      final queued = _queueMutations.containsKey(gid);
      if (await _mutateQueue(gid, () async {
        if (_downloadClosed || downloadSetting.downloadPath.value != root) {
          return false;
        }
        // A queued repair and keep-files deletion may finish while restore waits.
        final current = queued ? readMetadata(directory) : restored;
        return current != null && current.gallery.gid == gid && await _restoreGalleryTask(current.gallery, current.images);
      })) {
        restoredCount++;
      }
    }

    return restoredCount;
  }

  Future<bool> _restoreGalleryTask(GalleryDownloadedData gallery, List<GalleryImage?> images) async {
    /// A gallery left in `downloading` state at shutdown cannot be safely
    /// resumed — its image tasks were killed mid-flight. Demote to `paused`
    /// so the user explicitly resumes, rather than silently re-launching
    /// downloads that may have half-written image files.
    if (gallery.downloadStatusIndex == DownloadStatus.downloading.index) {
      gallery = gallery.copyWith(downloadStatusIndex: DownloadStatus.paused.index);
    }

    /// Existing tasks are normally skipped. Versions affected by #823 may
    /// already have been restored with a sanitizedTitle that points to a
    /// directory which never existed. If disk metadata now resolves to a
    /// real directory instead, replace that stale record and restore it again.
    final GalleryDownloadInfo? existingGallery = galleryDownloadInfos[gallery.gid];
    if (existingGallery != null) {
      if (!_shouldRepairRestoredGalleryPath(existingGallery, gallery, images)) {
        return false;
      }

      log.info('Repair stale restored gallery path, gid: ${gallery.gid}');
      _repair.invalidate(existingGallery);

      /// Keep user-managed values that may have changed after the bad restore.
      /// Only the restored path-related data should be replaced by the disk snapshot.
      gallery = gallery.copyWith(
        insertTime: existingGallery.insertTime,
        priority: existingGallery.priority,
        sortOrder: existingGallery.sortOrder,
        groupName: existingGallery.group,
        tags: existingGallery.tags,
        tagRefreshTime: Value(existingGallery.tagRefreshTime),
      );

      final db = appDb;
      final batches = await db.transaction(() async {
        await _reserveGalleryQueueWriter(db);
        final entry = (await GalleryDao.selectQueueEntries(db, gids: [existingGallery.gid])).singleOrNull;
        if (entry == null || entry.taskId != existingGallery.taskId || entry.revision != existingGallery._databaseScopeRevision) {
          return null;
        }
        await GalleryImageDao.deleteImagesWithGid(existingGallery.gid);
        await GalleryDao.deleteGallery(existingGallery.gid);
        return _settleNotificationMembers([(taskId: entry.taskId, attempt: entry.attempt)], GalleryDownloadBatchOutcome.skipped);
      });
      if (batches == null) {
        return false;
      }
      _clearGalleryInfoInMemory(existingGallery);
      await _publishReadyNotificationBatches(batches.values.toSet());
    }

    final GalleryQueueEntry? restored;
    try {
      restored = await _restoreInfoInDatabase(gallery, images);
      if (restored == null) {
        return false;
      }
    } catch (e, stackTrace) {
      log.error('Restore download failed. Gallery: ${gallery.title}', e, stackTrace);
      return false;
    }

    /// Restore images directly into the in-memory [GalleryDownloadInfo.images]
    /// list. The restored list is sized to pageCount; missing slots stay null.
    List<GalleryImage?> restoredImages = List.generate(gallery.pageCount, (_) => null);
    for (int serialNo = 0; serialNo < images.length && serialNo < gallery.pageCount; serialNo++) {
      final GalleryImage? img = images[serialNo];
      if (img != null) {
        restoredImages[serialNo] = img;
      }
    }

    final restoredInfo = _createGalleryInfo(restored, images: restoredImages);
    for (final (serialNo, image) in restoredImages.indexed) {
      if (image != null && image.url.isEmpty && image.originalImageUrl == null) {
        restoredInfo._rememberInvalidatedPage(restoredInfo._rowForImage(serialNo, image));
      }
    }
    _registerGalleryInfo(restoredInfo);

    /// Persist the corrected restored snapshot back to disk only after the
    /// database restore has succeeded. This upgrades legacy metadata in-place
    /// with the resolved sanitizedTitle and recomputed image paths, so future
    /// reinstalls / device transfers no longer need to rediscover the old
    /// naming compatibility case. A metadata write failure is logged by the
    /// store and does not roll back an otherwise successful database restore.
    await _flushMetadataSave(restoredInfo);

    /// The metadata-restore path loads every gallery's full image list
    /// (to derive curCount/hasDownloaded and the metadata snapshot). No
    /// consumer retains at startup, so evict completed galleries' lists
    /// right away to match the DB path ([_instantiateFromDB] loads only
    /// coverImage). [GalleryDownloadInfo.evictImages] keeps coverImage
    /// (serialNo 0) resident for list/grid cover display; incomplete
    /// galleries keep their list for the download loop.
    if (gallery.downloadStatusIndex == DownloadStatus.downloaded.index) {
      restoredInfo.evictImages();
    }

    return true;
  }

  /// Return true only for the stale-path shape created by the old restore bug:
  /// an already-completed DB record points to a missing directory, while
  /// the metadata being scanned resolves to an existing directory that
  /// contains at least one of the restored image files.
  bool _shouldRepairRestoredGalleryPath(
    GalleryDownloadInfo existingGallery,
    GalleryDownloadedData restoredGallery,
    List<GalleryImage?> restoredImages,
  ) {
    if (existingGallery.downloadProgress.downloadStatus != DownloadStatus.downloaded) {
      return false;
    }

    final String existingPath = path.normalize(
      DownloadPathResolver.computeGalleryDownloadAbsolutePath(existingGallery.toGalleryDownloadedData()),
    );
    final String restoredPath = path.normalize(
      DownloadPathResolver.computeGalleryDownloadAbsolutePath(restoredGallery),
    );

    if (existingPath == restoredPath || !io.Directory(restoredPath).existsSync()) {
      return false;
    }

    /// A previous bad restore can later create the wrong directory just by
    /// writing metadata (for example after changing a group or priority).
    /// Directory existence alone therefore cannot prove the existing record is
    /// usable. If its cover image is actually readable, however, leave it alone.
    final String? existingCoverPath = existingGallery.coverImage?.path;
    if (existingCoverPath != null) {
      final io.File existingCover = io.File(
        DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(existingCoverPath),
      );
      if (existingCover.existsSync()) {
        return false;
      }
    }

    for (final GalleryImage? image in restoredImages) {
      final String? imagePath = image?.path;
      if (imagePath == null) {
        continue;
      }
      final io.File imageFile = io.File(
        DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(imagePath),
      );
      if (imageFile.existsSync()) {
        return true;
      }
    }
    return false;
  }

  /// Re-compute every image's on-disk path after the user changes the download
  /// root directory. Processes galleries in batches of [_pathUpdateBatchSize]
  /// inside separate transactions: each batch loads images into memory, updates
  /// DB rows + in-memory paths, then evicts completed galleries to bound peak
  /// memory. Avoids holding all galleries' images resident simultaneously.
  static const int _pathUpdateBatchSize = 200;

  Future<void> updateImagePathAfterDownloadPathChanged() async {
    final List<GalleryDownloadInfo> allGalleries = galleries.toList();

    for (int i = 0; i < allGalleries.length; i += _pathUpdateBatchSize) {
      final List<GalleryDownloadInfo> batch = allGalleries.skip(i).take(_pathUpdateBatchSize).toList();

      await _mutateQueues(batch.map((info) => info.gid).toList(), () async {
        final db = appDb;
        final moved = await db.transaction(() async {
          await _reserveGalleryQueueWriter(db);
          final entries = await _readBatchEntries(db, batch.map((info) => info.gid));
          final updated = <GalleryDownloadInfo, ({List<ImageData> rows, List<int> changed})>{};
          for (final info in batch) {
            final entry = entries[info.gid];
            if (entry == null || entry.taskId != info.taskId || _taskHasBeenRemoved(info)) {
              continue;
            }
            final rows = await GalleryImageDao.selectImagesByGalleryId(info.gid);
            final changed = <int>[];
            for (var i = 0; i < rows.length; i++) {
              final row = rows[i];
              final url = entry.gallery.downloadOriginalImage ? row.originalImageUrl ?? row.url : row.url;
              final relativePath = DownloadPathResolver.computeImageDownloadRelativePath(
                entry.gallery, url, row.serialNo, storedPath: row.path,
              );
              if (row.path != relativePath) {
                await GalleryImageDao.updateImage(ImageCompanion(gid: Value(row.gid), serialNo: Value(row.serialNo), path: Value(relativePath)));
                rows[i] = row.copyWith(path: relativePath);
                changed.add(row.serialNo);
              }
            }
            updated[info] = (rows: rows, changed: changed);
          }
          return updated;
        });
        for (final MapEntry(key: info, value: (rows: rows, changed: changed)) in moved.entries) {
          info._setImagesFromRows(rows, keepRuntimeFields: true);
          if (info.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
            info.evictImages();
          }
          for (final serialNo in changed) {
            update(['$downloadImageId::${info.gid}::$serialNo', '$downloadImageUrlId::${info.gid}::$serialNo']);
          }
        }
      });
    }
  }

  Future<void> _generateComicInfoInDisk(
    GalleryDownloadInfo gallery, {
    required GalleryDownloadRun run,
    GalleryDetail? detail,
    EHGalleryComicInfo? comicInfo,
    CancelToken? cancelToken,
  }) async {
    final root = downloadSetting.downloadPath.value;
    GalleryDetail? galleryDetail = detail;
    if (comicInfo == null && galleryDetail == null) {
      try {
        final page = await retry(
          () {
            if (cancelToken != null && (gallery._downloadWork?.draining ?? false)) {
              throw const _GalleryStageDeferred();
            }
            return ehRequest.requestDetailPage(
              galleryUrl: gallery.galleryUrl,
              cancelToken: cancelToken,
              parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
            );
          },
          retryIf: (e) => _GalleryDownloadTaskRunner._canRetryRequest(e) && !(cancelToken?.isCancelled ?? false),
          maxAttempts: _maxRetryTimes,
        );
        galleryDetail = page.galleryDetails;
      } on _GalleryStageDeferred {
        rethrow;
      } catch (e) {
        if (!(cancelToken?.isCancelled ?? false)) {
          log.error('Generate comic info failed due to network error, gallery: ${gallery.gid}', e);
        }
        return;
      }
    }

    bool isCurrent() =>
        !_downloadClosed &&
        !_taskHasBeenRemoved(gallery) &&
        gallery._downloadRun == run &&
        root == downloadSetting.downloadPath.value &&
        !(cancelToken?.isCancelled ?? false);
    if (!isCurrent()) {
      return;
    }

    final galleryComicInfo = comicInfo ?? EHGalleryComicInfo(
      rawTitle: galleryDetail!.rawTitle,
      japaneseTitle: galleryDetail.japaneseTitle,
      category: galleryDetail.category,
      pageCount: galleryDetail.pageCount,
      galleryUrl: galleryDetail.galleryUrl.url,
      uploader: galleryDetail.uploader,
      publishTime: galleryDetail.publishTime,
      languageAbbreviation: LocaleConsts.language2Abbreviation[galleryDetail.language]?.toLowerCase(),
      tagDatas: galleryDetail.tags.values.flattened.map((galleryTag) => galleryTag.tagData).toList(),
      rating: galleryDetail.realRating,
    );

    try {
      await _mutateQueue(gallery.gid, pageWrite: true, () {
        return appDb.transaction(() async {
          await _reserveGalleryQueueWriter(appDb);
          final row = await GalleryDao.selectGalleryForRun(gallery.gid, run);
          if (row == null || row.downloadStatusIndex == DownloadStatus.paused.index || !isCurrent()) {
            return;
          }
          if (io.Platform.isMacOS) {
            _requireMountedDownloadVolume(root);
          }
          final file = io.File(path.join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row), 'ComicInfo.xml'));
          if (!await file.exists()) {
            await file.create(recursive: true);
          }
          await file.writeAsString(galleryComicInfo.toXmlDocument().toXmlString(pretty: true));
        });
      });
    } catch (e) {
      log.error('Write comic info failed, gallery: ${gallery.gid}', e);
    }
  }

  void updateExecutor() {
    executor.concurrency = downloadSetting.downloadTaskConcurrency.value;
    executor.rate = Rate(downloadSetting.maximum.value, downloadSetting.period.value);
  }

  /// start executor
  void _startExecutor() {
    log.debug('start download executor');

    executor = _ownedExecutor = EHExecutor(
      concurrency: downloadSetting.downloadTaskConcurrency.value,
      rate: Rate(downloadSetting.maximum.value, downloadSetting.period.value),
    );

    final checkComicInfo = downloadSetting.activeGalleryLimit.value != null;
    for (final gallery in galleries) {
      final status = gallery.downloadProgress.downloadStatus;
      // A task queued before exit may have never looked up its ComicInfo.
      // Galleries with a cover row already entered their page pipeline.
      gallery._checkComicInfoOnStart =
          checkComicInfo && gallery.coverImage == null && (status == DownloadStatus.downloading || status == DownloadStatus.paused);
      if (status == DownloadStatus.downloading) {
        _submitGalleryDownloadTask(gallery, deferAdmission: true);
      }
    }
    _downloadQueue.fill();
  }

  /// Preserve the image executor's existing priorities within admitted work.
  /// Insertion time separates equal-priority galleries when the same-priority
  /// option is off. Each gallery has up to 2000 page offsets just beneath its base.
  int _computeGalleryTaskPriority(GalleryDownloadInfo gallery) {
    final groupPriority = gallery.priority * _priorityBase;
    if (downloadSetting.downloadAllGalleriesOfSamePriority.isTrue) {
      return groupPriority;
    }
    return groupPriority + gallery.insertTimePriority * 2000;
  }

  Future<void> _pauseOnSiteError({
    required GalleryDownloadInfo gallery,
    required GalleryDownloadRun run,
    required bool pauseAll,
    required String message,
    required bool Function() isCurrent,
    required Future<bool> Function() isPageCurrent,
  }) {
    final origin = (gallery: gallery, run: run, message: message, isCurrent: isCurrent, isPageCurrent: isPageCurrent);
    if (pauseAll) {
      return _mutateMatchingGalleries(
        GalleryBatchAction.pause.accepts,
        (downloading) => _pauseAllDownloadGallery(downloading, origin: origin),
      );
    }
    return _mutateQueue(gallery.gid, () async {
      if (isCurrent()) {
        await _pauseFailedDownload(origin);
      }
    });
  }

  void _publishGalleryFailure(GalleryDownloadInfo gallery, GalleryDownloadRun run, String message, String? batchId) {
    if (_downloadClosed) {
      return;
    }
    if (!gallery._everDownloaded) {
      _publishGalleryTerminal(gallery.gid, run, GalleryDownloadTerminalResult.failed, batchId);
    }
    if (Get.context != null) {
      snack('error'.tr, message, isShort: true);
    }
  }

  bool _taskHasBeenRemoved(GalleryDownloadInfo gallery) => !identical(_findGalleryByGid(gallery.gid), gallery);

  /// Called under the gallery's queue mutation after the file and row are ready.
  Future<void> _updateProgressAfterImageDownloaded(GalleryDownloadInfo gallery, int serialNo, GalleryDownloadRun run) async {
    final downloadProgress = gallery.downloadProgress;
    if (downloadProgress.hasDownloaded[serialNo]) {
      return;
    }

    downloadProgress.curCount++;
    downloadProgress.hasDownloaded[serialNo] = true;

    if (downloadProgress.curCount == downloadProgress.totalCount) {
      await _finishGalleryIfComplete(gallery, run);
    }
    update(['$galleryDownloadProgressId::${gallery.gid}']);
  }

  /// Also used when all the page rows survived a shutdown before the gallery's
  /// final status was saved.
  Future<void> _instantiateFromDB() async {
    /// Parallelize the three startup DB queries — they have no data dependency
    /// on each other. Sequential awaits added ~3 round-trips to cold start.
    final List<Object> results = await Future.wait([
      GalleryGroupDao.selectGalleryGroups(),
      GalleryDao.selectQueueEntries(appDb),
      GalleryImageDao.selectCoverImages(),
      GalleryImageDao.selectDownloadedCountsByGid(),
    ]);
    if (_downloadClosed) {
      return;
    }
    allGroups = (results[0] as List<GalleryGroupData>).map((e) => e.groupName).toList();
    log.debug('init Gallery groups: $allGroups');

    /// Get download info from database
    final dbGalleries = results[1] as List<GalleryQueueEntry>;

    /// Only load cover images (serialNo=0) at startup — full image lists
    /// lazy-load on first access to each gallery (detail/read/download).
    Map<int, GalleryImage> covers = results[2] as Map<int, GalleryImage>;
    Map<int, int> downloadedCounts = results[3] as Map<int, int>;

    for (final entry in dbGalleries) {
      final gallery = entry.gallery;
      final info = _createGalleryInfo(entry);
      _registerGalleryInfo(info);

      /// Populate cover image (slot 0) if a DB row exists.
      info.coverImage = covers[gallery.gid];

      /// Populate curCount: for fully-downloaded galleries, it equals pageCount;
      /// otherwise use the precise count from DB. hasDownloaded defers to the
      /// getter for completed galleries and syncs from [images] on first
      /// load for incomplete ones.
      int downloadedCount = downloadedCounts[gallery.gid] ?? 0;
      if (info.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
        info.downloadProgress.curCount = gallery.pageCount;
      } else {
        info.downloadProgress.curCount = downloadedCount;
      }
    }
  }

  Future<void> _finishGalleryIfComplete(GalleryDownloadInfo gallery, GalleryDownloadRun run, {bool reconcilePages = false}) async {
    if (_downloadClosed || _liveInfoOrSkip(gallery, DownloadStatus.downloading) == null || gallery._downloadRun != run) {
      return;
    }

    final firstCompletion = !gallery._everDownloaded;
    final (saved, batchId, rows) = await _retryGalleryQueueWrite(() => appDb.transaction(() async {
      final saved = await GalleryDao.updateStatusForTask(
            gallery.gid,
            run,
            DownloadStatus.downloading.index,
            DownloadStatus.downloaded.index,
            requireAllPages: true,
          ) !=
          0;
      if (!saved &&
          (!reconcilePages || await GalleryDao.selectGalleryForRun(gallery.gid, run, status: DownloadStatus.downloaded.index) == null)) {
        return (false, null, null);
      }
      final rows = reconcilePages ? await GalleryImageDao.selectImagesByGalleryId(gallery.gid) : null;
      if (saved && firstCompletion) {
        final batches = await _settleNotificationMembers([run], GalleryDownloadBatchOutcome.completed);
        return (true, batches[run], rows);
      }
      return (saved, null, rows);
    }));
    if (!saved && rows == null) {
      return;
    }

    final changedPages = [
      for (final row in rows ?? const <ImageData>[])
        if (row.serialNo >= 0 && row.serialNo < gallery.pageCount && gallery._pageRow(row.serialNo) != row) row.serialNo,
    ];
    if (rows != null) {
      gallery._setImagesFromRows(rows, keepRuntimeFields: true);
    }
    gallery._everDownloaded = true;
    gallery.downloadProgress.curCount = gallery.pageCount;
    gallery.downloadProgress.downloadStatus = DownloadStatus.downloaded;
    _notifyCompletedGalleryChanged(gallery.gid);
    _publishGalleryActivity(gallery);
    update([
      galleryQueueStatusChangedId,
      '$galleryDownloadSuccessId::${gallery.gid}',
      '$galleryDownloadProgressId::${gallery.gid}',
      for (final serialNo in changedPages) ...['$downloadImageId::${gallery.gid}::$serialNo', '$downloadImageUrlId::${gallery.gid}::$serialNo'],
    ]);
    if (saved) {
      _saveGalleryMetadataInDisk(gallery, run: run);
    }
    gallery._speedComputer?.dispose();
    gallery.evictImages();
    if (saved && firstCompletion) {
      _publishGalleryTerminal(gallery.gid, run, GalleryDownloadTerminalResult.completed, batchId);
      if (batchId case final id?) {
        await _publishReadyNotificationBatches({id});
      }
    }
  }

  Future<bool> _saveImageStatusForTask(ImageData page, GalleryDownloadRun run, DownloadStatus status) async =>
      await GalleryImageDao.updateImageStatusForTask(
        page, run, status.index,
        activeStatus: DownloadStatus.downloading.index, completedStatus: DownloadStatus.downloaded.index,
      ) > 0;

  Future<ImageData?> _invalidatePageSource(ImageData page, GalleryDownloadRun run) => GalleryImageDao.invalidateImageForTask(
        page,
        run,
        activeStatus: DownloadStatus.downloading.index,
        pageStatus: DownloadStatus.downloading.index,
      );

  void _publishImageChange(GalleryDownloadInfo gallery, int serialNo, GalleryDownloadRun run) {
    update(['$downloadImageId::${gallery.gid}::$serialNo', '$downloadImageUrlId::${gallery.gid}::$serialNo']);
    _saveGalleryMetadataInDisk(gallery, run: run);
  }

  Future<bool> _addGroup(String group) async {
    if (!allGroups.contains(group)) {
      allGroups.add(group);
    }

    return (await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: group, sortOrder: 0)) > 0);
  }

  Future<bool> _deleteGroup(String group) async {
    allGroups.remove(group);

    try {
      return (await GalleryGroupDao.deleteGalleryGroup(group) > 0);
    } on SqliteException catch (e) {
      log.info(e);
      return false;
    }
  }

  // MEMORY

  GalleryDownloadInfo _createGalleryInfo(GalleryQueueEntry entry, {List<GalleryImage?>? images}) {
    final gallery = entry.gallery;
    return GalleryDownloadInfo(
      gid: gallery.gid,
      token: gallery.token,
      galleryUrl: gallery.galleryUrl,
      title: gallery.title,
      category: gallery.category,
      pageCount: gallery.pageCount,
      uploader: gallery.uploader,
      publishTime: gallery.publishTime,
      insertTime: gallery.insertTime,
      oldVersionGalleryUrl: gallery.oldVersionGalleryUrl,
      sanitizedTitle: gallery.sanitizedTitle,
      priority: gallery.priority,
      sortOrder: gallery.sortOrder,
      group: gallery.groupName,
      downloadOriginalImage: gallery.downloadOriginalImage,
      tags: gallery.tags,
      tagRefreshTime: gallery.tagRefreshTime,
      thumbnailsCountPerPage: SiteSetting.thumbnailsCountPerPage.value,
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(
        curCount: images?.fold<int>(0, (total, img) => total + (img?.downloadStatus == DownloadStatus.downloaded ? 1 : 0)) ?? 0,
        totalCount: gallery.pageCount,
        downloadStatus: DownloadStatus.values[gallery.downloadStatusIndex],
        hasDownloaded: images?.map((img) => img?.downloadStatus == DownloadStatus.downloaded).toList(),
      ),
      imageHrefs: List.generate(gallery.pageCount, (_) => null),
      images: images,
      onSpeedUpdate: () => update(['$galleryDownloadSpeedComputerId::${gallery.gid}']),
    )
      .._owner = this
      .._databaseTaskId = entry.taskId
      .._downloadAttempt = entry.attempt
      .._everDownloaded = entry.everDownloaded
      .._databaseScopeBaseline = entry.revision;
  }

  void _registerGalleryInfo(GalleryDownloadInfo gallery) {
    if (!allGroups.contains(gallery.group)) {
      allGroups.add(gallery.group);
    }
    final replaced = galleryDownloadInfos[gallery.gid];
    galleryDownloadInfos[gallery.gid] = gallery;
    if (gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded ||
        replaced?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
      _notifyCompletedGalleryChanged(gallery.gid);
    }

    _invalidateGalleriesCache();
    update([galleryCountChangedId, galleryQueueChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
    if (gallery.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      _publishGalleryActivity(gallery);
    }
  }

  void _clearGalleryInfoInMemory(GalleryDownloadInfo gallery) {
    _metadataStore.cancel(gallery.gid);
    _cancelGalleryTasks(gallery);
    GalleryDownloadInfo? galleryDownloadInfo = galleryDownloadInfos.remove(gallery.gid);
    galleryDownloadInfo?._speedComputer?.dispose();
    if (galleryDownloadInfo?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
      _notifyCompletedGalleryChanged(gallery.gid);
    }

    _invalidateGalleriesCache();
    update([galleryCountChangedId, galleryQueueChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
    _publishGalleryActivity(gallery);
  }

  void _notifyCompletedGalleryChanged(int gid) {
    if (_completedGalleryChanges.hasListener && !_completedGalleryChanges.isClosed) {
      _completedGalleryChanges.add(gid);
    }
  }

  // DB

  /// Called inside the caller's transaction so a losing insert cannot leave a group.
  Future<bool> _insertGalleryAndGroup(GalleryDownloadedData gallery) async {
    if (!await GalleryDao.insertGalleryIfAbsent(gallery)) {
      return false;
    }
    await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: gallery.groupName, sortOrder: 0));
    return true;
  }

  Future<bool> _putImageInDatabase(ImageData page, ImageData? expected, GalleryDownloadRun run) async =>
      await GalleryImageDao.saveImageForTask(
        page, expected, run, activeStatus: DownloadStatus.downloading.index, completedStatus: DownloadStatus.downloaded.index,
      ) > 0;

  Future<bool> _updateGalleryInDatabase(GalleryDownloadedCompanion gallery) async {
    return await GalleryDao.updateGallery(gallery) > 0;
  }

  /// Persist a restored gallery + its images to DB. Caller ([restoreTasks])
  /// is responsible for status fix-ups (e.g. demoting `downloading` →
  /// `paused`); this method only does DB writes.
  Future<GalleryQueueEntry?> _restoreInfoInDatabase(GalleryDownloadedData gallery, List<GalleryImage?> images) async {
    return appDb.transaction(() async {
      if (!await _insertGalleryAndGroup(gallery)) {
        return null;
      }

      final List<ImageData> imageRows = <ImageData>[];
      for (int serialNo = 0; serialNo < images.length && serialNo < gallery.pageCount; serialNo++) {
        final GalleryImage? image = images[serialNo];
        if (image == null) {
          continue;
        }
        imageRows.add(ImageData(
          gid: gallery.gid,
          serialNo: serialNo,
          url: image.url,
          originalImageUrl: image.originalImageUrl,
          path: image.path!,
          imageHash: image.imageHash ?? '',
          downloadStatusIndex: image.downloadStatus.index,
          sourceRevision: image.downloadSourceRevision,
        ));
      }
      await GalleryImageDao.batchInsertImages(imageRows);
      return (await GalleryDao.selectQueueEntries(appDb, gids: [gallery.gid])).single;
    });
  }

  // Disk

  /// Per-gallery metadata JSON persistence (debounced writes + disk reads for restore).
  late final _GalleryMetadataStore _metadataStore = _GalleryMetadataStore(this);

  /// Gallery upgrade migration: copy image bytes + metadata from an old gallery
  /// version to a new one by matching imageHash.
  late final _GalleryUpgradeMigrator _upgradeMigrator = _GalleryUpgradeMigrator(this);

  void _saveGalleryMetadataInDisk(GalleryDownloadInfo gallery, {GalleryDownloadRun? run}) => _metadataStore.save(gallery, run ?? gallery._downloadRun);

  Future<void> _flushMetadataSave(GalleryDownloadInfo gallery, {GalleryDownloadRun? run}) => _metadataStore.flush(gallery, run ?? gallery._downloadRun);

}

enum GalleryEnqueueResult {
  queued,
  alreadyExists,
  failed,

  /// The pending action stopped before creating a task.
  cancelled,
}

typedef GalleryDownloadTaskIdentity = ({int gid, String taskId});

class GalleryDownloadSubmission {
  final GalleryEnqueueResult status;
  final GalleryDownloadTaskIdentity? task;
  final String? _group;

  const GalleryDownloadSubmission._(this.status, {this.task, String? group}) : _group = group;
}

class _GalleryEnqueueCancelled implements Exception {
  const _GalleryEnqueueCancelled();
}

enum DownloadPageRetryResult { queued, alreadyQueued, paused, unavailable, completed }

enum GalleryDownloadActivity {
  /// Eligible work waiting for a gallery slot.
  waiting,

  /// Admitted work that can use the image executor or is draining after a limit change.
  active,

  /// The download is incomplete and has no automatic page work pending.
  idle,
  paused,
  completed,
}

enum GalleryDownloadTerminalResult { completed, failed }

typedef GalleryDownloadTerminalEvent = ({int gid, String taskId, int attempt, GalleryDownloadTerminalResult result});

typedef GalleryDownloadNotificationSummary = ({String id, int completed, int failed});

typedef _GalleryStopOrigin = ({
  GalleryDownloadInfo gallery,
  GalleryDownloadRun run,
  String message,
  bool Function() isCurrent,
  Future<bool> Function() isPageCurrent,
});

enum DownloadStatus {
  none,
  switching,
  paused,
  downloading,
  downloaded,
  downloadFailed,
}

enum GalleryBatchAction {
  pause,
  resume,
  reDownload,
  changeGroup,
  delete;

  bool get removesFiles => this == delete || this == reDownload;

  bool accepts(GalleryDownloadInfo gallery) => switch (this) {
        pause => gallery.downloadProgress.downloadStatus == DownloadStatus.downloading,
        resume => gallery.downloadProgress.downloadStatus == DownloadStatus.paused,
        reDownload || changeGroup || delete => true,
      };
}

/// Business Object for initiating a gallery download or import. Carries only
/// the input fields a caller has at request time — runtime state (tasks,
/// cancelToken, downloadProgress) and DB-derived fields (sanitizedTitle,
/// sortOrder, insertTime, priority) are populated by the service.
///
/// This is the only shape external callers should use to start a download or
/// import; [GalleryDownloadedData] is an internal DB-layer detail.
class GalleryDownloadRequest {
  final int gid;
  final String token;
  final String title;
  final String category;
  final int pageCount;
  final String galleryUrl;
  final String? uploader;
  final String publishTime;
  final bool downloadOriginalImage;
  final String group;
  final String tags;
  final String? tagRefreshTime;

  /// Set when this request is a gallery update from an older version.
  final String? oldVersionGalleryUrl;

  /// Optional overrides for service-owned fields. Null = service picks defaults
  /// (sortOrder=0, priority=[defaultDownloadGalleryPriority]). Used by
  /// [reDownloadGallery] to preserve user-assigned sort/priority across
  /// re-downloads.
  final int? sortOrder;
  final int? priority;

  const GalleryDownloadRequest({
    required this.gid,
    required this.token,
    required this.title,
    required this.category,
    required this.pageCount,
    required this.galleryUrl,
    required this.publishTime,
    required this.downloadOriginalImage,
    required this.group,
    required this.tags,
    this.uploader,
    this.tagRefreshTime,
    this.oldVersionGalleryUrl,
    this.sortOrder,
    this.priority,
  });
}

/// Pick the URL to actually download from, given the gallery's
/// `downloadOriginalImage` flag. Used by the download pipeline (parse url,
/// download bytes, upgrade migration, path recompute) and by metadata restore.
///
/// For download-original galleries, prefer [GalleryImage.originalImageUrl] and
/// fall back to [GalleryImage.url] if the original URL is missing (legacy rows
/// written before the `originalImageUrl` column existed, where `url` itself
/// stores the original URL). For regular galleries, always use `url`.
///
/// Free function (not a method on [GalleryImage]) so it can be called from
/// any context — only has a [GalleryDownloadedData] (parsed from JSON) and no access
/// to the [GalleryDownloadInfo] singleton.
String _downloadUrlFor(GalleryDownloadedData gallery, GalleryImage image) {
  return gallery.downloadOriginalImage ? (image.originalImageUrl ?? image.url) : image.url;
}

class GalleryDownloadInfo implements Comparable<GalleryDownloadInfo> {
  /// Invalidates repair confirmations when the gallery or its files change.
  int _repairRevision = 0;

  GalleryDownloadService? _owner;
  late final String _databaseTaskId;
  String get taskId => _databaseTaskId;
  int _databaseScopeBaseline = 0;
  int _downloadAttempt = 0;
  bool _everDownloaded = false;

  GalleryDownloadRun get _downloadRun => (taskId: taskId, attempt: _downloadAttempt);
  GalleryDownloadRun get _nextDownloadRun => (taskId: taskId, attempt: _downloadAttempt + 1);

  // SQLite counts the same group and status transitions as queueRevision.
  int get _databaseScopeRevision => _databaseScopeBaseline + queueRevision;

  // === Identity (immutable after creation) ===
  final int gid;
  final String token;
  final String galleryUrl;
  final String title;
  final String category;
  final int pageCount;
  final String? uploader;
  final String publishTime;
  final String insertTime;
  final String? oldVersionGalleryUrl;
  final String? sanitizedTitle;

  /// Insert-time as epoch seconds, cached at construction so
  /// [_computeGalleryTaskPriority] avoids `DateFormat.parse` on every image
  /// task submit. Epoch-based (unlike wall-clock `MMddHHmmss`) so the
  /// within-priority insert-time order stays monotonic across year boundaries.
  late final int _insertTimePriority = _parseInsertTimePriority();

  int get insertTimePriority => _insertTimePriority;

  // === Mutable config (user-changeable) ===
  int priority;
  int sortOrder;
  String _group;
  int _groupRevision = 0;

  String get group => _group;

  set group(String value) {
    if (value != _group) {
      _group = value;
      _groupRevision++;
    }
  }

  /// Counts group and status transitions so an old confirmation stays stale
  /// even if a gallery returns to its previous group or status.
  int get queueRevision => _groupRevision + downloadProgress._statusRevision;

  bool downloadOriginalImage;
  String tags;
  String? tagRefreshTime;

  // === Download runtime state ===
  final GalleryDownloadProgress downloadProgress;

  /// 20, 40 and so on
  int thumbnailsCountPerPage;
  _GalleryWork? _downloadWork;
  bool _checkComicInfoOnStart = false;
  CancelToken cancelToken;
  List<GalleryThumbnail?> imageHrefs;
  Map<int, _GalleryPageAttempt>? _pageAttempts;
  bool _checkCompletionAfterPageRace = false;

  GalleryThumbnail? _thumbnailAt(int serialNo) {
    final thumbnail = imageHrefs[serialNo];
    return thumbnail != null && ThumbnailGroup.sourcePage(thumbnail.href) == (gid: gid, index: serialNo) ? thumbnail : null;
  }

  /// Cover image (serialNo == 0), always resident. Loaded at startup from
  /// DB; used by list/grid/search pages. Other serialNos go through
  /// [ensureImagesLoaded] / [imageAtSync].
  GalleryImage? coverImage;

  /// Full image list, `null` when not resident in memory.
  /// - Startup: `null` (only [coverImage] loaded)
  /// - Download start: [ensureImagesLoaded] pulls from DB (or new empty list)
  /// - Download complete: [evictImages] → `null`
  /// - Read page open: [ensureImagesLoaded] pulls from DB
  /// - Read page close: if gallery is downloaded → [evictImages] → `null`
  List<GalleryImage?>? images;

  Future<void>? _imagesLoadingFuture;

  /// Lazily allocated so completed/restored galleries don't pay the cost of
  /// per-image byte-tracking lists until a download actually (re)starts.
  GalleryDownloadSpeedComputer? _speedComputer;
  final VoidCallback _onSpeedUpdate;

  GalleryDownloadSpeedComputer get speedComputer => _speedComputer ??= GalleryDownloadSpeedComputer(pageCount, _onSpeedUpdate);

  GalleryDownloadInfo({
    required this.gid,
    required this.token,
    required this.galleryUrl,
    required this.title,
    required this.category,
    required this.pageCount,
    required this.thumbnailsCountPerPage,
    required this.cancelToken,
    required this.downloadProgress,
    required this.imageHrefs,
    List<GalleryImage?>? images,
    GalleryImage? coverImage,
    required this.priority,
    required this.sortOrder,
    required String group,
    required this.downloadOriginalImage,
    required this.tags,
    required this.tagRefreshTime,
    this.uploader,
    required this.publishTime,
    required this.insertTime,
    this.oldVersionGalleryUrl,
    this.sanitizedTitle,
    required VoidCallback onSpeedUpdate,
  })  : _group = group,
        _onSpeedUpdate = onSpeedUpdate,
        images = images,
        coverImage = coverImage ?? (images == null || images.isEmpty ? null : images[0]);

  /// Refresh once on entry, including if the image list is already resident.
  Future<void> prepareForReader() async {
    final owner = _owner;
    if (owner == null) {
      await ensureImagesLoaded();
    } else {
      await owner._mutateQueue(gid, pageWrite: true, () => owner._refreshDownloadFromDatabase(this));
    }
  }

  /// Lazy-load the full [images] list from DB. Idempotent + concurrent-safe:
  /// concurrent callers share the same [_imagesLoadingFuture]. After evict
  /// ([images] == null), re-calling reloads from DB.
  Future<void> ensureImagesLoaded() async {
    if (images != null) {
      return;
    }
    if (_imagesLoadingFuture != null) {
      return _imagesLoadingFuture!;
    }
    _imagesLoadingFuture = _loadImages().whenComplete(() => _imagesLoadingFuture = null);
    return _imagesLoadingFuture!;
  }

  Future<void> _loadImages() async {
    final List<ImageData> rows = await GalleryImageDao.selectImagesByGalleryId(gid, taskId: _owner == null ? null : taskId);
    if (images == null) {
      _setImagesFromRows(rows);
    }
  }

  GalleryImage? _imageMatchingRow(ImageData row) {
    final image = images?[row.serialNo];
    if (image != null &&
        image.url == row.url &&
        image.originalImageUrl == row.originalImageUrl &&
        image.path == row.path &&
        (image.imageHash ?? '') == row.imageHash &&
        image.downloadSourceRevision == row.sourceRevision) {
      return image;
    }
    return null;
  }

  ImageData? _pageRow(int serialNo) {
    final image = imageAtSync(serialNo);
    if (image?.path == null) {
      return _invalidatedPages?[serialNo];
    }
    return _rowForImage(serialNo, image!);
  }

  ImageData _rowForImage(int serialNo, GalleryImage image) => ImageData(
        gid: gid,
        serialNo: serialNo,
        url: image.url,
        originalImageUrl: image.originalImageUrl,
        path: image.path!,
        imageHash: image.imageHash ?? '',
        downloadStatusIndex: image.downloadStatus.index,
        sourceRevision: image.downloadSourceRevision,
      );

  void _setPageFromRow(int serialNo, ImageData? row) {
    if (row == null) {
      clearImage(serialNo);
    } else if (row.url.isEmpty && row.originalImageUrl == null) {
      _rememberInvalidatedPage(row);
    } else {
      final image = _imageMatchingRow(row) ?? GalleryImage.fromImageData(row);
      upsertImage(serialNo, image..downloadStatus = DownloadStatus.values[row.downloadStatusIndex]);
    }
    if (downloadProgress.downloadStatus != DownloadStatus.downloaded) {
      final downloaded = row?.downloadStatusIndex == DownloadStatus.downloaded.index;
      final flags = downloadProgress.hasDownloaded;
      if (flags[serialNo] != downloaded) {
        flags[serialNo] = downloaded;
        downloadProgress.curCount += downloaded ? 1 : -1;
      }
    }
  }

  void _setImagesFromRows(List<ImageData> rows, {bool keepRuntimeFields = false}) {
    final List<GalleryImage?> loaded = List.generate(pageCount, (_) => null);
    _invalidatedPages = null;
    for (final d in rows) {
      if (d.serialNo >= 0 && d.serialNo < pageCount) {
        if (d.url.isEmpty && d.originalImageUrl == null) {
          (_invalidatedPages ??= {})[d.serialNo] = d;
          continue;
        }
        final cached = keepRuntimeFields ? _imageMatchingRow(d) : null;
        loaded[d.serialNo] = cached == null
            ? GalleryImage.fromImageData(d)
            : (cached..downloadStatus = DownloadStatus.values[d.downloadStatusIndex]);
      }
    }
    images = loaded;
    coverImage = loaded.firstOrNull;

    /// Sync [GalleryDownloadProgress.hasDownloaded] for incomplete galleries.
    /// Completed galleries derive hasDownloaded on demand (see getter).
    if (downloadProgress.downloadStatus != DownloadStatus.downloaded) {
      downloadProgress._hasDownloaded ??= List.filled(pageCount, false);
      final List<bool> has = downloadProgress._hasDownloaded!;
      var count = 0;
      for (int i = 0; i < pageCount; i++) {
        has[i] = loaded[i]?.downloadStatus == DownloadStatus.downloaded;
        if (has[i]) {
          count++;
        }
      }
      downloadProgress.curCount = count;
    } else {
      downloadProgress.curCount = pageCount;
    }
  }

  /// Refcount of active consumers that need the full [images] list resident
  /// for synchronous access (read page, details page, thumbnails page,
  /// super-resolution, etc.). While non-empty, [evictImages] is a no-op —
  /// the list stays resident until the last consumer calls [releaseImages].
  ///
  /// Keyed by an owner label (caller-supplied, e.g. 'ReadPageLogic',
  /// 'SuperResolutionService') so that a blocked evict can log exactly which
  /// consumers are still holding a retain. A single owner may retain multiple
  /// times — its count is the map value.
  ///
  /// The download loop itself does NOT retain — eviction is gated by
  /// `downloadStatus == downloaded` separately, so an incomplete gallery
  /// never evicts regardless of refcount.
  final Map<String, int> _imageResidents = <String, int>{};

  /// Mark that a consumer (read page, detail page, etc.) needs the full
  /// [images] list to stay resident. Pairs with [releaseImages]. Safe to
  /// call multiple times — each call increments the owner's count, each
  /// release decrements. If [images] is currently evicted, triggers a lazy
  /// reload so the consumer can read synchronously after the returned future
  /// completes (or use [ensureImagesLoaded] explicitly for the async wait).
  ///
  /// [owner] should be a stable identifier for debugging — typically the
  /// consumer's runtimeType or a short literal. Identical owner strings
  /// aggregate into a single map entry.
  void retainImages({required String owner}) {
    _imageResidents[owner] = (_imageResidents[owner] ?? 0) + 1;
    if (images == null) {
      ensureImagesLoaded();
    }
  }

  /// Release a retain. When the count drops to 0 AND the gallery is fully
  /// downloaded, evicts the list to bound memory. Incomplete galleries
  /// keep the list — the download loop is still using it.
  ///
  /// [owner] must match the [retainImages] call. Pass `evictIfComplete: false`
  /// for consumers that close while another is expected to take over
  /// imminently (rare).
  void releaseImages({required String owner, bool evictIfComplete = true}) {
    final int? count = _imageResidents[owner];
    if (count == null || count == 0) {
      log.warning('releaseImages called with owner "$owner" but no matching retain on gallery $gid; current owners: ${_ownersSnapshot()}');
      return;
    }
    if (count == 1) {
      _imageResidents.remove(owner);
    } else {
      _imageResidents[owner] = count - 1;
    }
    if (_imageResidents.isEmpty && evictIfComplete && downloadProgress.downloadStatus == DownloadStatus.downloaded) {
      evictImages();
    }
  }

  /// Whether any consumer is currently retaining the [images] list.
  bool get imagesRetained => _imageResidents.isNotEmpty;

  /// Snapshot of current owners + their retain counts, formatted for logs.
  /// E.g. `ReadPageLogic(1), SuperResolutionService(2)`.
  String _ownersSnapshot() {
    return _imageResidents.entries.map((e) => '${e.key}(${e.value})').join(', ');
  }

  /// Release [images] from memory. [coverImage] is retained for list/grid
  /// cover display. No-op while [imagesRetained] is true — eviction is
  /// deferred to the last consumer's [releaseImages] call, and the blocking
  /// owners are logged for debugging.
  ///
  /// Called directly by the download-completion path and by [releaseImages]
  /// when the refcount drains to 0 on a completed gallery.
  void evictImages() {
    if (_imageResidents.isNotEmpty) {
      log.debug('evictImages skipped on gallery $gid: ${_imageResidents.length} owner(s) still retaining: ${_ownersSnapshot()}');
      return;
    }
    log.debug('evictImages on gallery $gid');
    images = null;
  }

  /// Synchronous read — returns null if [images] is not currently resident.
  GalleryImage? imageAtSync(int serialNo) => images?[serialNo];

  /// Async read — triggers [ensureImagesLoaded] if needed.
  Future<GalleryImage?> imageAt(int serialNo) async {
    await ensureImagesLoaded();
    return images?[serialNo];
  }

  Map<int, ImageData>? _invalidatedPages;

  void _rememberInvalidatedPage(ImageData page) {
    clearImage(page.serialNo);
    (_invalidatedPages ??= {})[page.serialNo] = page;
  }

  /// Write a freshly parsed/created [GalleryImage] at [serialNo]: updates
  /// [images] (if resident) and [coverImage] (if serialNo == 0).
  void upsertImage(int serialNo, GalleryImage image) {
    _invalidatedPages?.remove(serialNo);
    images ??= List.generate(pageCount, (_) => null);
    images![serialNo] = image;
    if (serialNo == 0) coverImage = image;
  }

  void updateImageStatus(int serialNo, DownloadStatus status) {
    images?[serialNo]?.downloadStatus = status;
    if (serialNo == 0) coverImage?.downloadStatus = status;
  }

  void clearImage(int serialNo) {
    _invalidatedPages?.remove(serialNo);
    images?[serialNo] = null;
    if (serialNo == 0) coverImage = null;
  }

  /// Synthesize a [GalleryDownloadedData] view from the absorbed fields.
  /// Used where external code / DB layer still expects the DataClass shape.
  GalleryDownloadedData toGalleryDownloadedData() => GalleryDownloadedData(
        gid: gid,
        token: token,
        title: title,
        category: category,
        pageCount: pageCount,
        galleryUrl: galleryUrl,
        oldVersionGalleryUrl: oldVersionGalleryUrl,
        uploader: uploader,
        publishTime: publishTime,
        downloadStatusIndex: downloadProgress.downloadStatus.index,
        insertTime: insertTime,
        downloadOriginalImage: downloadOriginalImage,
        priority: priority,
        sortOrder: sortOrder,
        groupName: group,
        tags: tags,
        tagRefreshTime: tagRefreshTime,
        sanitizedTitle: sanitizedTitle,
      );

  /// Build a [GalleryDownloadRequest] from this info's fields. Used when
  /// re-downloading or updating — the request is a pure-data snapshot that
  /// [downloadGallery] can consume to construct a fresh task.
  GalleryDownloadRequest toGalleryDownloadRequest() => GalleryDownloadRequest(
        gid: gid,
        token: token,
        title: title,
        category: category,
        pageCount: pageCount,
        galleryUrl: galleryUrl,
        uploader: uploader,
        publishTime: publishTime,
        downloadOriginalImage: downloadOriginalImage,
        group: group,
        tags: tags,
        tagRefreshTime: tagRefreshTime,
        oldVersionGalleryUrl: oldVersionGalleryUrl,
        sortOrder: sortOrder,
        priority: priority,
      );

  /// 'default' group always sorts last regardless of locale.
  static int groupSortRank(String group) => group == 'default'.tr ? 1 : 0;

  /// Canonical order: group rank → group name → sortOrder → insertTime desc.
  @override
  int compareTo(GalleryDownloadInfo other) => _compareQueueOrder(
        (group, sortOrder, insertTime),
        (other.group, other.sortOrder, other.insertTime),
      );

  static int _compareQueueOrder((String, int, String) a, (String, int, String) b) {
    final int rankCmp = groupSortRank(a.$1) - groupSortRank(b.$1);
    if (rankCmp != 0) {
      return rankCmp;
    }

    final int groupCmp = a.$1.compareTo(b.$1);
    if (groupCmp != 0) {
      return groupCmp;
    }

    final int orderCmp = a.$2 - b.$2;
    if (orderCmp != 0) {
      return orderCmp;
    }

    return b.$3.compareTo(a.$3);
  }

  int _parseInsertTimePriority() {
    try {
      final DateTime dt = DateFormat('yyyy-MM-dd HH:mm:ss').parse(insertTime);
      return dt.millisecondsSinceEpoch ~/ 1000;
    } catch (_) {
      return 0;
    }
  }
}

class GalleryDownloadProgress {
  /// downloaded images count
  int curCount;

  /// total images count
  int totalCount;

  DownloadStatus _downloadStatus;
  int _statusRevision = 0;

  DownloadStatus get downloadStatus => _downloadStatus;

  set downloadStatus(DownloadStatus value) {
    if (value != _downloadStatus) {
      _downloadStatus = value;
      _statusRevision++;
    }
  }

  /// Per-image downloaded flags. Only populated for incomplete galleries
  /// (downloadStatus != downloaded). For completed galleries, the getter
  /// returns a synthesized all-true list on demand — avoids holding a
  /// pageCount-sized List<bool> for every finished gallery in the library.
  List<bool>? _hasDownloaded;

  GalleryDownloadProgress({
    required this.curCount,
    required this.totalCount,
    required DownloadStatus downloadStatus,
    List<bool>? hasDownloaded,
  })  : _downloadStatus = downloadStatus,
        _hasDownloaded = hasDownloaded;

  List<bool> get hasDownloaded {
    if (downloadStatus == DownloadStatus.downloaded) {
      return List.filled(totalCount, true);
    }
    return _hasDownloaded ??= List.filled(totalCount, false);
  }

  set hasDownloaded(List<bool> value) => _hasDownloaded = value;

  Map<String, dynamic> toJson() {
    return {
      "curCount": curCount,
      "totalCount": totalCount,
      "downloadStatus": downloadStatus.index,
      "hasDownloaded": jsonEncode(hasDownloaded),
    };
  }

  factory GalleryDownloadProgress.fromJson(Map<String, dynamic> json) {
    return GalleryDownloadProgress(
      curCount: json["curCount"],
      totalCount: json["totalCount"],
      downloadStatus: DownloadStatus.values[json["downloadStatus"]],
      hasDownloaded: (jsonDecode(json["hasDownloaded"]) as List).cast<bool>(),
    );
  }
}

/// Compute gallery download speed during last period every second
class GalleryDownloadSpeedComputer extends SpeedComputer {
  List<int> imageDownloadedBytes;
  List<int> imageTotalBytes;

  GalleryDownloadSpeedComputer(int pageCount, VoidCallback updateCallback)
      : imageDownloadedBytes = List.generate(pageCount, (_) => 0),
        imageTotalBytes = List.generate(pageCount, (_) => 1),
        super(updateCallback: updateCallback);

  void updateProgress(int current, int total, int serialNo) {
    imageTotalBytes[serialNo] = total;

    downloadedBytes -= imageDownloadedBytes[serialNo];
    imageDownloadedBytes[serialNo] = current;
    downloadedBytes += imageDownloadedBytes[serialNo];
  }

  /// one image download failed
  void resetProgress(int serialNo) {
    downloadedBytes -= imageDownloadedBytes[serialNo];
    imageDownloadedBytes[serialNo] = 0;
  }

  int getImageDownloadedBytes(int serialNo) {
    return imageDownloadedBytes[serialNo];
  }
}
