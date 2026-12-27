import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/get_instance.dart';
import 'package:get/get_rx/get_rx.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:intl/intl.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/database/dao/archive_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/network/archive_bot_request.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart';
import 'package:retry/retry.dart';

import '../database/dao/archive_dao.dart';
import '../exception/cancel_exception.dart';
import '../model/comic_info.dart';
import '../model/gallery_detail.dart';
import '../model/gallery_image.dart';
import '../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import '../utils/archive_util.dart';
import '../utils/file_util.dart';
import '../utils/snack_util.dart';
import '../utils/toast_util.dart';
import 'gallery_download/download_path_resolver.dart';
import 'gallery_download/gallery_download_service.dart';
import 'jh_service.dart';
import 'log.dart';

part 'archive_cover_resolver.dart';

ArchiveDownloadService archiveDownloadService = ArchiveDownloadService();

class ArchiveDownloadService extends GetxController with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String archiveStatusId = 'archiveStatusId';
  static const String archiveSpeedComputerId = 'archiveSpeedComputerId';

  static const int _maxRetryTimes = 3;
  static const int _maxPreparationRequests = 120;
  static const String metadataFileName = ArchiveDownloadFiles.metadataName;
  static const int _maxIsolateCountsTotal = 10;

  final Future<bool> Function(String, String) extractArchive;

  ArchiveDownloadService({this.extractArchive = extractZipArchive});

  final Completer<bool> _completer = Completer();

  Future<bool> get completed => _completer.future;

  List<String> allGroups = [];
  List<ArchiveDownloadedData> archives = <ArchiveDownloadedData>[];
  Map<int, ArchiveDownloadInfo> archiveDownloadInfos = {};

  final _ArchiveCoverResolver _coverResolver = _ArchiveCoverResolver();
  final Set<int> _deletingArchiveGids = {};
  final _editingTransfers = <int>{};
  Worker? _downloadPathListener;
  int _pathEpoch = 0;
  final _refreshedRows = Expando<ArchiveDownloadInfo>();

  // Archive rows retain their original names. Only live tasks track moves.
  Map<String, List<ArchiveDownloadedData>> groupArchives() {
    final groups = {for (final name in allGroups) name: <ArchiveDownloadedData>[]};
    for (final archive in archives) {
      groups[archiveDownloadInfos[archive.gid]?.group]?.add(archive);
    }
    return groups;
  }

  Worker? isolateCountListener;
  Worker? proxyConfigListener;
  Worker? timeoutListener;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([downloadSetting, networkSetting]);

  @override
  Future<void> doInitBean() async {
    try {
      Get.put(this, permanent: true);
      await _instantiateFromDB();
      log.debug('Archive download tasks count: ${archives.length}');

      for (final archive in archives) {
        final status = archiveDownloadInfos[archive.gid]!.archiveStatus;
        if (status.code >= ArchiveStatus.unlocking.code && status.code <= ArchiveStatus.unpacking.code) {
          if (_needsOfficialUnlock(archive)) {
            // The previous process may have exited while another account
            // was being saved. Missing legacy receipts require confirmation.
            final account = ehRequest.archiveAccount;
            try {
              if (!await ArchiveDao.ownsUnlock(appDb, archive, account) || account != ehRequest.archiveAccount) {
                archiveDownloadInfos[archive.gid]!.archiveStatus = ArchiveStatus.needReUnlock;
                final change = ArchiveDownloadedCompanion(archiveStatusCode: Value(ArchiveStatus.needReUnlock.code));
                await ArchiveDao.updateTransferIfCurrent(appDb, archive, change);
                continue;
              }
            } catch (error) {
              archiveDownloadInfos[archive.gid]!.archiveStatus = ArchiveStatus.needReUnlock;
              log.warning('Could not restore archive approval ${archive.gid} (${error.runtimeType})');
              continue;
            }
          }
          unawaited(downloadArchive(archive, resume: true));
        }
      }

      isolateCountListener = ever(downloadSetting.archiveDownloadIsolateCount, (_) => _onIsolateCountChange());
      proxyConfigListener = everAll([networkSetting.proxyAddress, networkSetting.proxyUsername, networkSetting.proxyPassword], (_) => _onProxyConfigChange());
      timeoutListener = everAll([networkSetting.connectTimeout, networkSetting.receiveTimeout], (_) => _onTimeoutChange());
      _downloadPathListener = ever(downloadSetting.downloadPath, (root) {
        _pathEpoch++;
        _coverResolver.updateDownloadRoot(root);
        for (final info in archiveDownloadInfos.values) {
          _detachMovedWorker(info);
        }
      });
    } catch (_) {
      _completer.complete(false);
      rethrow;
    }

    // Automatic restore also waits for this signal.
    _completer.complete(true);

    if (downloadSetting.restoreTasksAutomatically.isTrue) {
      await restoreTasks();
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @override
  void onClose() {
    super.dispose();

    isolateCountListener?.dispose();
    proxyConfigListener?.dispose();
    timeoutListener?.dispose();
    _downloadPathListener?.dispose();
    _coverResolver.clear();
  }

  bool containArchive(int gid) {
    return archiveDownloadInfos.containsKey(gid);
  }

  void applyRefreshedTags(int index, String tags, String refreshedAt) {
    _replaceArchiveRow(index, archives[index].copyWith(tags: tags, tagRefreshTime: Value(refreshedAt)));
  }

  void _replaceArchiveRow(int index, ArchiveDownloadedData updated) {
    final previous = archives[index];
    _refreshedRows[previous] = archiveDownloadInfos[previous.gid];
    archives[index] = updated;
    archiveDownloadInfos[updated.gid]?._archivePathData = updated;
  }

  bool isDeletingArchive(int gid) => _deletingArchiveGids.contains(gid);

  // Refreshing tags may replace the row while keeping the same live task.
  // Match the same stable fields as ArchiveDao.matchesTask, never a gid alone.
  bool _sameArchive(ArchiveDownloadedData? row, ArchiveDownloadedData expected) =>
      identical(row, expected) ||
      (row != null &&
          row.gid == expected.gid &&
          row.token == expected.token &&
          row.title == expected.title &&
          row.galleryUrl == expected.galleryUrl &&
          row.insertTime == expected.insertTime &&
          row.isOriginal == expected.isOriginal &&
          row.pageCount == expected.pageCount &&
          row.sanitizedTitle == expected.sanitizedTitle);

  bool _currentTask(ArchiveDownloadedData archive, ArchiveDownloadInfo info) =>
      !isClosed && identical(archiveDownloadInfos[archive.gid], info) && _sameArchive(info._archivePathData, archive);

  Object get actionScope => (this, appDb, galleryDownloadService.downloadPathRevision, _pathEpoch);

  /// A tag refresh or source change can update a displayed row in place.
  /// Re-adding even the same book creates a distinct task.
  ArchiveDownloadedData? currentArchive(ArchiveDownloadedData displayed, ArchiveDownloadInfo? task) {
    if (isClosed || task == null || isDeletingArchive(displayed.gid) || !identical(task, archiveDownloadInfos[displayed.gid])) {
      return null;
    }
    final current = task._archivePathData;
    if (current == null) {
      return archives.firstWhereOrNull((row) => identical(row, displayed));
    }
    return identical(current, displayed) || (identical(_refreshedRows[displayed], task) && _sameArchive(current, displayed)) ? current : null;
  }

  Future<void> downloadArchive(ArchiveDownloadedData archive, {bool resume = false, bool reParse = false}) async {
    final gid = archive.gid;
    final previous = archiveDownloadInfos[gid];
    final owner = _lookupOwner(previous?.parseSource ?? archive.parseSource);
    final root = downloadSetting.downloadPath.value;
    if (ArchiveDownloadFiles.changingRoot || isDeletingArchive(gid) || (resume ? !_sameArchive(previous?._archivePathData, archive) : previous != null)) {
      return;
    }
    await previous?._running;
    await _ensureDownloadDirExists();
    if (isClosed || ArchiveDownloadFiles.changingRoot || isDeletingArchive(gid) || root != downloadSetting.downloadPath.value ||
        !identical(previous, archiveDownloadInfos[gid]) || previous?._running != null) {
      return;
    }
    if (!resume) {
      if (!owner()) {
        return;
      }
      final saved = await _initArchiveInfo(archive);
      if (saved == null) {
        return;
      }
      archive = saved;
    }

    final info = archiveDownloadInfos[gid]!;
    final task = info._archivePathData!;
    if (!_sameArchive(task, archive) || ArchiveDownloadFiles.changingRoot || isDeletingArchive(gid) || root != downloadSetting.downloadPath.value) {
      return;
    }
    if (info.archiveStatus.code < ArchiveStatus.downloaded.code && !owner()) {
      return pauseDownloadArchive(gid, needReUnlock: info.parseSource == ArchiveParseSource.official.code);
    }
    info._running = _runArchive(task, info, reParse, fresh: !resume);
    try {
      await info._running;
    } finally {
      info._running = null;
    }
  }

  Future<void> _runArchive(ArchiveDownloadedData archive, ArchiveDownloadInfo info, bool reParse, {required bool fresh}) async {
    final gid = archive.gid;
    final token = info.cancelToken;
    final root = downloadSetting.downloadPath.value;
    bool current() => !token.isCancelled && root == downloadSetting.downloadPath.value && !isDeletingArchive(gid) && _currentTask(archive, info);

    log.info('Begin to handle archive: ${archive.title}, original: ${archive.isOriginal}, parseSource: ${archive.parseSource}');
    if (info._pendingUnpack != null || info.archiveStatus.code >= ArchiveStatus.downloaded.code) {
      return _unpackingArchive(archive, info);
    }
    try {
      if (info.downloadTask?.status != TaskStatus.completed) {
        final files = ArchiveDownloadFiles(archive);
        if (!files.canTransfer || (fresh && files.hasPartial) || (info.downloadTask == null && !files.validProgress) || !info._matchesPartial(files)) {
          throw StateError('Archive transfer output is occupied');
        }
      }
    } catch (error) {
      return _pauseInvalidTransfer(archive, info, error);
    }
    if (fresh) {
      unawaited(_generateComicInfoInDisk(archive));
    }
    await _resolveArchiveUrl(archive, info, current, reParse);
    if (current()) {
      await _doDownloadArchiveViaMultiIsolate(archive);
    }
    if (current()) {
      await _unpackingArchive(archive, info);
    }
  }

  Future<void> deleteArchive(int gid) => prepareArchiveDeletion(gid)();

  /// Bind the confirmation and any list animation to the displayed task.
  Future<void> Function() prepareArchiveDeletion(int gid, {ArchiveDownloadedData? displayed}) {
    final info = archiveDownloadInfos[gid];
    final archive = info?._archivePathData;
    if (info == null || archive == null || (displayed != null && currentArchive(displayed, info) == null)) {
      return () async {};
    }
    try {
      final files = ArchiveDownloadFiles(archive, interrupted: info._pendingUnpack);
      if (!info._matchesPartial(files) || (files.hasZip && info._pendingUnpack == null && info.archiveStatus != ArchiveStatus.completed)) {
        // A pre-existing ZIP without a completion record is not ours to remove.
        return () async => toast('operationFailed'.tr);
      }
      return () => _deleteArchive(info, files);
    } catch (error, stack) {
      log.error('Invalid archive deletion target $gid', error, stack);
      return () async => toast('operationFailed'.tr);
    }
  }

  Future<void> _deleteArchive(ArchiveDownloadInfo info, ArchiveDownloadFiles files) async {
    final archive = files.archive;
    final gid = archive.gid;
    final task = info.downloadTask;
    var index = archives.indexWhere((a) => a.gid == gid);
    bool current() {
      if (!_currentTask(archive, info) || !identical(info.downloadTask, task)) {
        return false;
      }
      if (index >= archives.length || (index >= 0 && archives[index].gid != gid)) {
        index = archives.indexWhere((a) => a.gid == gid);
      }
      return index >= 0 && _sameArchive(archives[index], archive);
    }

    if (!current() || !files.isCurrent || !_deletingArchiveGids.add(gid)) {
      return;
    }

    final interrupted = info._running != null;
    _coverResolver.invalidate(gid);
    update(['$archiveStatusId::$gid']);
    try {
      await pauseDownloadArchive(gid);
      await info._running;
      if (!current() || !files.isCurrent) {
        return;
      }
      if (task != null && (!equals(task.savePath, files.zip) || !equals(task.downloadPath, files.partial))) {
        throw StateError('Archive worker path changed');
      }

      await files.delete(
        current,
        () async => await task?.dispose(),
        () {
          if (current()) {
            info.cancelToken.cancel();
            info.speedComputer.dispose();
            archives.removeAt(index);
            archiveDownloadInfos.remove(gid);
            superResolutionService.forgetDeletedGallery(gid, type: SuperResolutionType.archive);
          }
        },
      );
    } catch (error, stack) {
      log.error('Could not delete archive $gid', error, stack);
      toast('operationFailed'.tr);
    } finally {
      _deletingArchiveGids.remove(gid);
      if (interrupted && current() && info.archiveStatus.code >= ArchiveStatus.downloading.code && info.archiveStatus != ArchiveStatus.completed) {
        // A cancelled publication still has its ZIP. Do not strand the
        // surviving task in "unpacking" if the deletion was rolled back.
        info.speedComputer.pause();
        await _pauseAfterUnpackFailure(gid);
      }
      if (identical(info.downloadTask, task) && task?.status == TaskStatus.disposed) {
        info.downloadTask = null;
      }
      update([galleryCountChangedId, '$archiveStatusId::$gid']);
    }
  }

  Future<void> pauseAllDownloadArchive() async {
    await _pauseAll();
    if (ArchiveDownloadFiles.changingRoot) {
      await Future.wait(archiveDownloadInfos.values.map((info) => info._running).nonNulls);
    }
  }

  Future<void> _pauseAll() async {
    await Future.wait(archiveDownloadInfos.keys.map(pauseDownloadArchive).toList());
  }

  /// Called inside runWithGalleryDownloadPathChange after pausing and
  /// before the settings page starts copying the old root.
  Future<ArchivePathChange> prepareArchivePathChange(String newRoot) async {
    final tasks = <ArchiveDownloadFiles, bool Function()>{};
    for (final info in archiveDownloadInfos.values) {
      final pending = info._pendingUnpack;
      final worker = info.downloadTask;
      if (pending == null && ((worker == null && info.downloadUrl == null) || info.archiveStatus == ArchiveStatus.completed)) {
        continue;
      }
      final row = info._archivePathData!;
      final files = ArchiveDownloadFiles(row, interrupted: pending);
      tasks[files] = () => _currentTask(row, info) &&
          !isDeletingArchive(row.gid) &&
          info._running == null &&
          info.archiveStatus.code <= ArchiveStatus.paused.code &&
          identical(info._pendingUnpack, pending) &&
          identical(info.downloadTask, worker) &&
          (worker == null || (equals(worker.savePath, files.zip) && equals(worker.downloadPath, files.partial)));
    }
    return ArchivePathChange.prepare(newRoot, tasks);
  }

  Future<void> pauseDownloadArchive(int gid, {bool needReUnlock = false}) async {
    final archive = archiveDownloadInfos[gid]?._archivePathData ?? archives.firstWhereOrNull((archive) => archive.gid == gid);
    if (archive != null) {
      ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadInfos[gid]!;
      if (archiveDownloadInfo.archiveStatus.code >= ArchiveStatus.downloaded.code || archiveDownloadInfo._finishingCopy) {
        // JDownloader's final ZIP copy and the extraction isolate cannot be
        // paused. Wait until neither can write into a replacement task.
        await archiveDownloadInfo._running;
        return;
      }
      if (archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.paused.code) {
        return;
      }

      log.info('Pause archive: ${archive.title}, original: ${archive.isOriginal}');

      archiveDownloadInfo.cancelToken.cancel();
      archiveDownloadInfo.cancelToken = CancelToken();
      final worker = archiveDownloadInfo.downloadTask;
      if (archiveDownloadInfo._changingThreads case final change?) {
        await change;
      }
      await worker?.pause();
      if (worker != null && archiveDownloadInfo._idlePartial == null && identical(worker, archiveDownloadInfo.downloadTask)) {
        try {
          archiveDownloadInfo._idlePartial = ArchiveDownloadFiles(archive).partialStamp;
        } catch (_) {
          // An inaccessible root must not prevent pausing the queue.
        }
      }
      if (archiveDownloadInfo.downloadCompleter?.isCompleted == false) {
        archiveDownloadInfo.downloadCompleter!.completeError(CancelException());
      }
      if (!identical(archiveDownloadInfos[gid], archiveDownloadInfo)) {
        return;
      }
      archiveDownloadInfo.speedComputer.pause();

      await _updateArchiveStatus(gid, needReUnlock ? ArchiveStatus.needReUnlock : ArchiveStatus.paused);

      _tryWakeWaitingTasks();
    }
  }

  Future<void> resumeAllDownloadArchive() async {
    await Future.wait(archives.map((a) => a.gid).map(resumeDownloadArchive).toList());
  }

  Future<void> resumeDownloadArchive(int gid) async {
    final archive = archiveDownloadInfos[gid]?._archivePathData ?? archives.firstWhereOrNull((archive) => archive.gid == gid);
    if (archive != null) {
      ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadInfos[archive.gid]!;
      if (_editingTransfers.contains(gid) || ArchiveDownloadFiles.changingRoot || isDeletingArchive(gid) ||
          archiveDownloadInfo.archiveStatus != ArchiveStatus.paused) {
        return;
      }

      log.info('Resume archive: ${archive.title}, original: ${archive.isOriginal}');

      // Retrying publication of a finished ZIP must not request another
      // (possibly paid) unlock. Reuse only the original checked paths.
      final pending = archiveDownloadInfo._pendingUnpack;
      if (pending != null) {
        try {
          if (!pending.recorded || !ArchiveDownloadFiles(archive, interrupted: pending).canUnpack) {
            toast('unpackingArchiveError'.tr);
            return;
          }
        } catch (error, stack) {
          log.error('Cannot identify interrupted archive $gid', error, stack);
          toast('unpackingArchiveError'.tr);
          return;
        }
      }
      if (pending == null) {
        final next = archiveDownloadInfo.downloadUrl == null ? ArchiveStatus.unlocking : ArchiveStatus.parsedDownloadUrl;
        final change = ArchiveDownloadedCompanion(archiveStatusCode: Value(next.code));
        if (!await _editTransfer(archive, archiveDownloadInfo, change)) {
          toast('operationFailed'.tr);
          return;
        }
      } else {
        // The persisted retry remains paused until its own publication commits.
        archiveDownloadInfo.archiveStatus = ArchiveStatus.downloaded;
        update(['$archiveStatusId::$gid']);
      }
      if (_currentTask(archive, archiveDownloadInfo)) {
        unawaited(downloadArchive(archive, resume: true));
      }
    }
  }

  /// Bind confirmation to the displayed task and source, including the
  /// temporary addresses. A later tag refresh may still replace the row.
  Future<void> Function() prepareArchiveReUnlock(ArchiveDownloadedData displayed) {
    final gid = displayed.gid;
    final info = archiveDownloadInfos[gid];
    if (info == null || info.archiveStatus != ArchiveStatus.needReUnlock) {
      return () async {};
    }
    final scope = actionScope;
    final source = info.parseSource;
    final owner = _lookupOwner(source);
    final page = info.downloadPageUrl;
    final url = info.downloadUrl;
    return () async {
      final row = currentArchive(displayed, info);
      if (!owner() || scope != actionScope || row == null || info.parseSource != source ||
          info.downloadPageUrl != page || info.downloadUrl != url || !await cancelArchive(gid)) {
        toast('operationFailed'.tr);
        return;
      }
      if (owner() && scope == actionScope && _currentTask(row, info) && info.archiveStatus == ArchiveStatus.unlocking) {
        await downloadArchive(info._archivePathData!, resume: true, reParse: true);
      }
    };
  }

  Future<bool> cancelArchive(int gid) async {
    final info = archiveDownloadInfos[gid];
    final row = info?._archivePathData;
    if (info == null || row == null || info.archiveStatus != ArchiveStatus.needReUnlock) {
      return false;
    }
    const retire = ArchiveDownloadedCompanion(downloadPageUrl: Value(null), downloadUrl: Value(null));
    if (info.parseSource == ArchiveParseSource.official.code) {
      // A restart while the cancellation is outstanding must still require
      // confirmation. Retire the URLs now, but only enable unlocking after
      // the reply, with another conditional write and no network under lock.
      final scope = actionScope;
      final token = info.cancelToken;
      final owner = _lookupOwner(info.parseSource);
      bool current() => owner() && scope == actionScope && _currentTask(row, info) && !isDeletingArchive(gid) &&
          !token.isCancelled && info.archiveStatus == ArchiveStatus.needReUnlock && info.parseSource == ArchiveParseSource.official.code;
      if (!await _editTransfer(row, info, retire) || !current() || !_editingTransfers.add(gid)) {
        return false;
      }
      try {
        await retry(
          () {
            if (!current()) {
              throw CancelException();
            }
            return ehRequest.requestCancelArchive(url: row.archivePageUrl.replaceFirst('--', '-'), cancelToken: token);
          },
          retryIf: (e) => current() && e is DioException && e.type != DioExceptionType.cancel,
          maxAttempts: _maxRetryTimes,
        );
      } catch (error, stack) {
        log.error('Could not cancel archive $gid', error.runtimeType, stack);
        return false;
      } finally {
        _editingTransfers.remove(gid);
      }
      if (!current()) {
        return false;
      }
    }
    return _editTransfer(row, info, retire.copyWith(archiveStatusCode: Value(ArchiveStatus.unlocking.code)));
  }

  Future<bool> updateArchiveGroup(int gid, String group) => updateArchiveGroups([gid], group);

  Future<bool> updateArchiveGroups(Iterable<int> gids, String group) {
    final moved = gids.where((gid) => archiveDownloadInfos[gid]?.group != group).toSet();
    return moved.isEmpty ? Future.value(true) : _moveArchives(moved, group);
  }

  Future<bool> renameGroup(String oldGroup, String newGroup) async {
    if (!allGroups.contains(oldGroup)) {
      return false;
    }
    if (oldGroup == newGroup) {
      return true;
    }
    final members = {for (final task in archiveDownloadInfos.entries) if (task.value.group == oldGroup) task.key};
    return _moveArchives(members, newGroup, from: oldGroup);
  }

  Future<bool> _moveArchives(Set<int> gids, String group, {String? from}) {
    final exists = allGroups.contains(group);
    final index = from == null ? allGroups.length : allGroups.indexOf(from);
    return _saveGroupEdit(
      write: () async {
        await ArchiveDao.moveArchives(gids, group, from: from);
        await ArchiveGroupDao.changeGroup(from, group, destinationExists: exists);
      },
      publish: () {
        if (from != null) {
          allGroups.removeAt(index);
        }
        if (!exists) {
          allGroups.insert(index, group);
        }
      },
      gids: gids,
      expected: (row) => row.groupName == group,
    );
  }

  Future<bool> deleteGroup(String group) async {
    if (!allGroups.contains(group) || archiveDownloadInfos.values.any((info) => info.group == group)) {
      return false;
    }
    return _saveGroupEdit(
      write: () => ArchiveGroupDao.changeGroup(group, null, destinationExists: false),
      publish: () => allGroups.remove(group),
    );
  }

  Future<bool> updateGroupOrder(int beforeIndex, int afterIndex) async {
    final order = allGroups.toList();
    if (!_moveItem(order, beforeIndex, afterIndex)) {
      return false;
    }
    return _saveGroupEdit(
      write: () => ArchiveGroupDao.updateArchiveGroupOrder(order),
      publish: () => allGroups.setAll(0, order),
    );
  }

  Future<bool> updateArchiveOrder(List<ArchiveDownloadedData> members, int beforeIndex, int afterIndex) async {
    final gids = members.map((row) => row.gid).toList();
    if (!_moveItem(gids, beforeIndex, afterIndex)) {
      return false;
    }
    final group = archiveDownloadInfos[gids.first]?.group;
    final order = {for (final (index, gid) in gids.indexed) gid: index};
    return _saveGroupEdit(
      write: () => ArchiveDao.updateArchiveOrder(order),
      gids: gids,
      expected: (row) => row.sortOrder == order[row.gid] && row.groupName == group,
    );
  }

  bool _moveItem<T>(List<T> items, int before, int after) {
    if (before < 0 || before >= items.length || after < 0 || after >= items.length) {
      return false;
    }
    items.insert(after, items.removeAt(before));
    return true;
  }

  Future<void>? _groupEdit;

  Future<bool> _saveGroupEdit({
    required Future<void> Function() write,
    void Function()? publish,
    Iterable<int> gids = const [],
    bool Function(ArchiveDownloadedData)? expected,
  }) async {
    final groups = allGroups.toList();
    final root = gids.isEmpty ? null : downloadSetting.downloadPath.value;
    final db = appDb;
    final revision = galleryDownloadService.downloadPathRevision;
    final tasks = <int, ({ArchiveDownloadInfo info, ArchiveDownloadedData original})>{};
    for (final gid in gids) {
      final info = archiveDownloadInfos[gid];
      final original = info?._archivePathData;
      if (info == null || original == null || _deletingArchiveGids.contains(gid)) {
        return false;
      }
      tasks[gid] = (info: info, original: original);
    }
    final previous = _groupEdit;
    final done = Completer<void>();
    _groupEdit = done.future;
    try {
      if (previous != null) {
        await previous;
      }

      if (!identical(db, appDb)) {
        return false;
      }
      final Map<int, ArchiveDownloadedData> saved;
      try {
        saved = await db.transaction(() async {
          await write();
          // A Drift batch has no per-row result. Read back before commit
          // so a skipped write or a replaced task rolls back the whole edit.
          final rows = await ArchiveDao.selectArchivesByGid(tasks.keys, database: db);
          if (!identical(db, appDb) || !const ListEquality<String>().equals(groups, allGroups)) {
            throw StateError('Archive groups changed during edit');
          }
          for (final entry in tasks.entries) {
            final gid = entry.key;
            final row = rows[gid];
            if (row == null ||
                !_currentTask(entry.value.original, entry.value.info) ||
                _deletingArchiveGids.contains(gid) ||
                !_sameArchive(row, entry.value.original) ||
                expected?.call(row) != true) {
              throw StateError('Archive changed during group edit: $gid');
            }
          }
          return rows;
        });
      } catch (error, stack) {
        log.error('Could not save archive groups', error, stack);
        return false;
      }

      publish?.call();
      for (final row in saved.values) {
        tasks[row.gid]!.info
          ..group = row.groupName
          ..sortOrder = row.sortOrder;
      }
      if (saved.isNotEmpty) {
        _sortArchives();
      }
      update([galleryCountChangedId], !isClosed);

      // Publish the UI first. Only completed tasks can stage their metadata
      // together. Never wait for an extractor while holding SQLite's writer.
      bool current(ArchiveDownloadedData row) =>
          identical(db, appDb) &&
          root == downloadSetting.downloadPath.value &&
          revision == galleryDownloadService.downloadPathRevision &&
          !isDeletingArchive(row.gid) &&
          _currentTask(row, tasks[row.gid]!.info);
      bool ready(ArchiveDownloadedData row) =>
          current(row) && row.archiveStatusCode == ArchiveStatus.completed.code && tasks[row.gid]!.info.archiveStatus == ArchiveStatus.completed;
      await ArchiveDownloadFiles.writeGroupMetadata(saved.values, ready, (row) async {
        if (current(row)) {
          await _writeArchiveMetadata(row);
        }
      });
      return true;
    } finally {
      done.complete();
      if (identical(_groupEdit, done.future)) {
        _groupEdit = null;
      }
    }
  }

  ArchiveDownloadedData _transferSnapshot(ArchiveDownloadedData row, ArchiveDownloadInfo info) => row.copyWith(
        archiveStatusCode: info.archiveStatus.code,
        parseSource: info.parseSource,
        downloadPageUrl: Value(info.downloadPageUrl),
        downloadUrl: Value(info.downloadUrl),
      );

  Future<bool> changeParseSource(int gid, ArchiveParseSource source) async {
    final info = archiveDownloadInfos[gid];
    final row = info?._archivePathData;
    if (info == null || row == null || info.archiveStatus.code > ArchiveStatus.paused.code || info.parseSource == source.code) {
      return false;
    }
    final change = ArchiveDownloadedCompanion(parseSource: Value(source.code), downloadPageUrl: const Value(null), downloadUrl: const Value(null));
    return _editTransfer(row, info, change);
  }

  Future<bool> _editTransfer(ArchiveDownloadedData row, ArchiveDownloadInfo info, ArchiveDownloadedCompanion change, {JDownloadTask? failedWorker}) async {
    final gid = row.gid;
    if (info._pendingUnpack != null || !_editingTransfers.add(gid)) {
      return false;
    }
    try {
      final scope = actionScope;
      final worker = info.downloadTask;
      final token = info.cancelToken;
      final owner = _lookupOwner(info.parseSource);
      final before = _transferSnapshot(row, info);
      final files = ArchiveDownloadFiles(before);
      bool current() {
        // A failed HEAD throws before JDownloader updates its task status.
        // Only the initiating worker can refresh in flight, and it must be idle.
        final busy = failedWorker == null ? info._running != null : token.isCancelled || !identical(failedWorker, worker);
        if (busy || !owner() || !_currentTask(row, info) || isDeletingArchive(gid) || scope != actionScope ||
            info._pendingUnpack != null || info.downloadCompleter != null ||
            info.archiveStatus.code != before.archiveStatusCode || info.parseSource != before.parseSource ||
            info.downloadPageUrl != before.downloadPageUrl || info.downloadUrl != before.downloadUrl ||
            !identical(info.downloadTask, worker)) {
          return false;
        }
        const idle = {TaskStatus.none, TaskStatus.paused, TaskStatus.failed};
        if (worker != null && (!idle.contains(worker.status) || !equals(worker.savePath, files.zip))) {
          return false;
        }
        return !change.parseSource.present || (!files.hasPartial && info.speedComputer.downloadedBytes == 0 && (worker == null || worker.currentBytes == 0));
      }

      if (!current() || !files.canTransfer || !info._matchesPartial(files) || !files.validProgress) {
        return false;
      }
      final needsAccount = change.archiveStatusCode.present && _needsOfficialUnlock(before.copyWithCompanion(change));
      final account = needsAccount ? ehRequest.archiveAccount : null;
      // Resume-all cannot grant another account permission to buy a ZIP.
      final confirm = needsAccount && info.archiveStatus == ArchiveStatus.paused && !await ArchiveDao.ownsUnlock(appDb, before, account);
      if (confirm) {
        change = ArchiveDownloadedCompanion(archiveStatusCode: Value(ArchiveStatus.needReUnlock.code));
      }
      await files.updateTransfer(change, current, unlockAccount: confirm ? null : account);
      if (!_currentTask(row, info) || scope != actionScope) {
        return false;
      }
      if (change.downloadUrl.present) {
        final index = archives.indexWhere((a) => identical(a, info._archivePathData));
        if (index < 0) {
          return false;
        }
        // dispose() unlinks .jdtemp by name. Keep the original partial.
        info
          ..downloadTask = null
          ..downloadUrl = null
          ..downloadPageUrl = change.downloadPageUrl.present ? change.downloadPageUrl.value : info.downloadPageUrl
          ..parseSource = change.parseSource.present ? change.parseSource.value : info.parseSource;
        _replaceArchiveRow(index, archives[index].copyWithCompanion(change));
      }
      if (change.archiveStatusCode.present) {
        info.archiveStatus = ArchiveStatus.fromCode(change.archiveStatusCode.value);
        if (!owner()) {
          await pauseDownloadArchive(gid, needReUnlock: info.parseSource == ArchiveParseSource.official.code);
          return false;
        }
      }
      update(['$archiveStatusId::$gid']);
      return !confirm;
    } catch (error, stack) {
      log.error('Could not update archive transfer $gid', error.runtimeType, stack);
      return false;
    } finally {
      _editingTransfers.remove(gid);
    }
  }

  Future<int>? _restoreTasksFuture;

  Future<int> restoreTasks() async {
    await completed;
    return _restoreTasksFuture ??= _doRestoreTasks().whenComplete(() {
      _restoreTasksFuture = null;
    });
  }

  Future<int> _doRestoreTasks() async {
    final count = await DownloadRestoreFile.scan(
      metadataName: metadataFileName,
      prefix: 'Archive - ',
      canContinue: () => !isClosed,
      restore: _restoreArchive,
    );
    if (count > 0) {
      _sortArchives();
    }
    return count;
  }

  Future<bool> _restoreArchive(DownloadRestoreFile source) async {
    final gid = source.gid;
    final info = archiveDownloadInfos[gid];
    final existing = info?._archivePathData;
    if (_deletingArchiveGids.contains(gid) ||
        (info != null &&
            (info.archiveStatus != ArchiveStatus.completed ||
                existing == null ||
                equals(computeArchiveUnpackingPath(existing), source.directory)))) {
      return false;
    }
    final metadata = source.read();
    if (metadata == null) {
      return false;
    }

    metadata['sortOrder'] ??= 0;
    metadata['groupName'] ??= 'default'.tr;
    metadata['tags'] ??= '';
    metadata.putIfAbsent('tagRefreshTime', () => DateTime.now().toString());
    metadata['parseSource'] ??= ArchiveParseSource.official.code;
    // A restored archive is already unpacked. Do not recreate a download
    // task from an expired URL that may still be present in an old snapshot.
    metadata['archiveStatusCode'] = ArchiveStatus.completed.code;
    metadata['downloadPageUrl'] = null;
    metadata['downloadUrl'] = null;
    final archive = ArchiveDownloadedData.fromJson(metadata);
    if (archive.gid != gid || archive.pageCount <= 0 || !ArchiveParseSource.values.any((value) => value.code == archive.parseSource)) {
      return false;
    }
    // Validate the sort key before it can break the final sort for all books.
    DateFormat('yyyy-MM-dd HH:mm:ss').parse(archive.insertTime);
    final title = DownloadPathResolver.resolveArchiveSanitizedTitleForRestore(
      gid: gid,
      rawTitle: archive.title,
      persistedSanitizedTitle: archive.sanitizedTitle,
      archiveDirectoryPath: source.directory,
    );

    final saved = await source.transaction<ArchiveDownloadedData>((db) async {
      if (_deletingArchiveGids.contains(gid) || !identical(info, archiveDownloadInfos[gid])) {
        return null;
      }
      if (existing == null) {
        final restored = archive.copyWith(sanitizedTitle: Value(title));
        // A losing insert must never delete files or another window's task.
        if (!await ArchiveDao.insertArchiveIfAbsent(restored)) {
          return null;
        }
        await ArchiveGroupDao.insertArchiveGroup(ArchiveGroupData(groupName: restored.groupName, sortOrder: 0));
        final group = db.select(db.archiveGroup)..where((row) => row.groupName.equals(restored.groupName));
        if (await group.getSingleOrNull() == null) {
          throw StateError('Missing group for restored archive $gid');
        }
        return restored;
      }

      // Archive tasks have no queue ID. Check the same completed record
      // under the writer lock and change only its directory suffix.
      final current = (await ArchiveDao.selectArchivesByGid([gid]))[gid];
      if (current == null ||
          current.archiveStatusCode != ArchiveStatus.completed.code ||
          current.token != existing.token ||
          current.insertTime != existing.insertTime ||
          current.sanitizedTitle != existing.sanitizedTitle ||
          current.isOriginal != existing.isOriginal ||
          current.pageCount != existing.pageCount ||
          current.token != archive.token ||
          current.isOriginal != archive.isOriginal ||
          current.pageCount != archive.pageCount ||
          !_shouldRepairRestoredArchivePath(current, source.directory)) {
        return null;
      }
      final changed = await ArchiveDao.updateArchive(ArchiveDownloadedCompanion(gid: Value(gid), sanitizedTitle: Value(title)));
      return changed == 1 ? current.copyWith(sanitizedTitle: Value(title)) : null;
    });
    if (saved == null) {
      return false;
    }

    if (info == null) {
      _initArchiveInMemory(saved, sort: false);
    } else {
      final index = archives.indexWhere((a) => a.gid == gid);
      if (index < 0 || !identical(info, archiveDownloadInfos[gid])) {
        return false;
      }
      archives[index] = saved;
      info._archivePathData = saved;
      _detachMovedWorker(info);
      info.group = saved.groupName;
      info.sortOrder = saved.sortOrder;
      if (!allGroups.contains(saved.groupName)) {
        allGroups.add(saved.groupName);
      }
      _coverResolver.invalidate(gid);
      update(['$archiveStatusId::$gid']);
    }
    await source.writeBack(
      ArchiveDownloadFiles.metadata(saved),
      () async => !_deletingArchiveGids.contains(gid) && (await ArchiveDao.selectArchivesByGid([gid]))[gid] == saved,
    );
    return true;
  }

  bool _shouldRepairRestoredArchivePath(ArchiveDownloadedData existing, String restoredPath) {
    final name = _archiveUnpackingDirectoryName(existing);
    if (name != basename(name)) {
      return false;
    }
    final oldPath = computeArchiveUnpackingPath(existing);
    final type = FileSystemEntity.typeSync(oldPath, followLinks: false);
    return (type == FileSystemEntityType.notFound || (type == FileSystemEntityType.directory && !_unpackingDirectoryHasImage(oldPath))) &&
        _unpackingDirectoryHasImage(restoredPath);
  }

  bool _unpackingDirectoryHasImage(String directory) =>
      Directory(directory).listSync(followLinks: false).whereType<File>().any((file) => FileUtil.isImageExtension(file.path));

  /// The first page of a completed archive, using the reader's file order.
  /// A null future means the task cannot be opened. A null result means the
  /// original cover should be used. Requests for the same task share a future.
  Future<File?>? getLocalArchiveCover(int gid) {
    final String downloadRoot = downloadSetting.downloadPath.value;
    _coverResolver.updateDownloadRoot(downloadRoot);

    final ArchiveDownloadInfo? info = archiveDownloadInfos[gid];
    if (info == null || info.archiveStatus != ArchiveStatus.completed || _deletingArchiveGids.contains(gid)) {
      return null;
    }

    final ArchiveDownloadedData? archive = info._archivePathData ??= archives.firstWhereOrNull((a) => a.gid == gid);
    if (archive == null) {
      return null;
    }
    final String directoryName = _archiveUnpackingDirectoryName(archive);
    if (basename(directoryName) != directoryName) {
      return null;
    }
    return _coverResolver.lookup(gid, join(downloadRoot, directoryName));
  }

  /// Remember a file read or decode failure for the lookup that yielded it.
  /// A late callback from an older lookup cannot invalidate a new result.
  void reportLocalArchiveCoverFailure(int gid, Future<File?> lookup) {
    _coverResolver.reportReadFailure(gid, lookup);
  }

  Future<List<GalleryImage>> getUnpackedImages(int gid, {bool computeHash = false}) async {
    ArchiveDownloadedData archive = archives.firstWhere((a) => a.gid == gid);
    return _listSortedUnpackedImageFiles(Directory(computeArchiveUnpackingPath(archive))).then((imageFiles) {
      return imageFiles
          .map(
            (file) => GalleryImage(
              url: '',
              path: relative(file.path, from: pathService.getVisibleDir().path),
              downloadStatus: DownloadStatus.downloaded,
            ),
          )
          .toList();
    }).then((images) {
      if (!computeHash) {
        return images;
      }

      List<Future> futures = [];
      for (GalleryImage image in images) {
        futures.add(FileUtil.computeSha1Hash(File(join(pathService.getVisibleDir().path, image.path))).then((value) => image.imageHash = value));
      }
      return Future.wait(futures).then((_) => images);
    });
  }

  Future<void> _generateComicInfoInDisk(ArchiveDownloadedData archive) async {
    final info = archiveDownloadInfos[archive.gid];
    final root = downloadSetting.downloadPath.value;
    GalleryDetail galleryDetail;
    try {
      ({GalleryDetail galleryDetails, String apikey}) detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(galleryUrl: archive.galleryUrl, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: _maxRetryTimes,
      );
      galleryDetail = detailPageInfo.galleryDetails;
    } catch (e) {
      log.error('Get gallery detail failed, gallery: ${archive.gid}', e);
      return;
    }

    if (!identical(archiveDownloadInfos[archive.gid], info) || downloadSetting.downloadPath.value != root || isDeletingArchive(archive.gid)) {
      return;
    }

    final galleryComicInfo = EHGalleryComicInfo.fromDetail(galleryDetail);

    try {
      await _writeArchiveMetadata(archive, comicInfo: galleryComicInfo.toXmlDocument().toXmlString(pretty: true));
    } catch (e) {
      log.error('Write comic info failed, gallery: ${archive.gid}', e);
    }
  }

  static const int _maxFileNameBytes = 200;

  /// Compute the sanitized title for the first time. Strips illegal file-name
  /// characters then truncates to fit within [_maxFileNameBytes] bytes minus
  /// [reservedBytes] (the byte length of the surrounding prefix / suffix).
  String _computeSanitizedArchiveTitle(String rawTitle, int reservedBytes) {
    String title = rawTitle.replaceAll(RegExp(r'[/|?,:*"<>\\.]'), ' ').trim();
    return FileUtil.truncateTitleToBytes(title, _maxFileNameBytes - reservedBytes);
  }

  String computePackingFileDownloadPath(ArchiveDownloadedData archive) {
    /// File name format: 'ArchiveV2 - {gid} - {title}.zip'
    return join(downloadSetting.downloadPath.value, ArchiveDownloadFiles.zipName(archive));
  }

  String computeArchiveUnpackingPath(ArchiveDownloadedData archive) {
    return join(downloadSetting.downloadPath.value, _archiveUnpackingDirectoryName(archive));
  }

  String _archiveUnpackingDirectoryName(ArchiveDownloadedData archive) => ArchiveDownloadFiles.directoryName(archive);

  void _sortArchives() {
    if (archives.length < 2) {
      return;
    }
    final defaultGroup = 'default'.tr;
    late final times = <int, num>{};
    late final fixedSeconds = RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?!\d)');
    late final legacy = DateFormat('yyyy-MM-dd HH:mm:ss');

    DateTime? parseTime(String value) {
      // The original local-time parser ignores fractions and trailing zones.
      if (fixedSeconds.hasMatch(value)) {
        return DateTime.parse(value.substring(0, 19));
      }
      try {
        return legacy.tryParse(value);
      } on ArgumentError {
        // A numeric year can exceed DateTime's range.
        return null;
      }
    }

    // Only tied ranks need a time. Unreadable dates follow all valid dates.
    num timeKey(ArchiveDownloadedData row) => times[row.gid] ??= parseTime(row.insertTime)?.millisecondsSinceEpoch ?? double.negativeInfinity;

    archives.sort((a, b) {
      final left = archiveDownloadInfos[a.gid]!;
      final right = archiveDownloadInfos[b.gid]!;
      if (left.group != right.group) {
        if (left.group == defaultGroup) {
          return 1;
        }
        if (right.group == defaultGroup) {
          return -1;
        }
        return left.group.compareTo(right.group);
      }

      final order = left.sortOrder.compareTo(right.sortOrder);
      return order != 0 ? order : timeKey(b).compareTo(timeKey(a));
    });
  }

  // The settings page has paused the queue before switching roots. A path
  // repair only touches completed tasks. dispose() would unlink the old
  // .jdtemp by name, so retire the worker and its callbacks without disposal.
  void _detachMovedWorker(ArchiveDownloadInfo info) {
    final worker = info.downloadTask;
    final row = info._archivePathData;
    if (worker != null && row != null && !equals(worker.savePath, computePackingFileDownloadPath(row))) {
      info.downloadTask = null;
    }
  }

  JDownloadTask _generateDownloadTask(String url, ArchiveDownloadedData archive, ArchiveDownloadFiles files) {
    if (!files.canTransfer || !files.validProgress) {
      throw StateError('Archive transfer output is occupied or invalid');
    }
    final info = archiveDownloadInfos[archive.gid]!;
    info._idlePartial = files.partialStamp;
    JDownloadTask? task;
    final root = downloadSetting.downloadPath.value;
    bool current() => task != null && root == downloadSetting.downloadPath.value && identical(info.downloadTask, task) && _currentTask(archive, info);
    var closingParts = false;
    Future<void> finishParts(JDownloadTask worker, Completer done, int total) async {
      // JDownloader reports each completed write before closing that range.
      // Drain the range listeners first. Re-entering with all chunks written
      // then schedules just the final copy, with no further HTTP requests.
      closingParts = true;
      try {
        await worker.pause();
        if (done.isCompleted) {
          return;
        }
        if (worker.currentBytes != total || !await files.completeParts(total)) {
          throw const FileSystemException('Incomplete or replaced archive parts');
        }
        if (!current() || !identical(done, info.downloadCompleter) || done.isCompleted) {
          throw CancelException();
        }
        await worker.start();
      } catch (error, stack) {
        if (!done.isCompleted) {
          done.completeError(error, stack);
        }
      } finally {
        closingParts = false;
      }
    }

    task = JDownloadTask.newTask(
      url: url,
      savePath: files.zip,
      isolateCount: downloadSetting.archiveDownloadIsolateCount.value,
      deleteWhenUrlMismatch: false,
      proxyConfig: ehRequest.currentProxyConfig(),
      headConnectionTimeout: Duration(milliseconds: networkSetting.connectTimeout.value),
      headReceiveTimeout: Duration(milliseconds: networkSetting.receiveTimeout.value),
      onLog: (OutputEvent event) {},
      onProgress: (bytes, total) {
        if (!current() || isDeletingArchive(archive.gid) || _editingTransfers.contains(archive.gid)) {
          return;
        }
        info.speedComputer.downloadedBytes = bytes;
        if (total != info.size) {
          info.size = total;
          _updateArchiveInDatabase(archive.gid);
        }
        final done = info.downloadCompleter;
        if (bytes == total && total > 0 && !closingParts && done != null && !done.isCompleted &&
            (task!.activeIsolateCount > 1 || !files.canFinishTransfer)) {
          unawaited(finishParts(task, done, total));
        }
      },
      onDone: () {
        if (current() && info.downloadCompleter?.isCompleted == false) {
          info.downloadCompleter!.complete();
        }
      },
      onError: (JDownloadException e) {
        if (current() && info.downloadCompleter?.isCompleted == false) {
          info.downloadCompleter!.completeError(e);
        }
      },
    );
    if (task.status == TaskStatus.completed || !files.canTransfer || !info._matchesPartial(files)) {
      throw StateError('Archive transfer changed during worker creation');
    }
    return task;
  }

  Future<void> _check410Or404Reason(ArchiveDownloadedData archive, ArchiveDownloadInfo info, JDownloadTask task, bool mayRefresh, bool Function() owner) async {
    final gid = archive.gid;
    final token = info.cancelToken;
    final scope = actionScope;
    bool active() => !token.isCancelled && scope == actionScope && !isDeletingArchive(gid) && _currentTask(archive, info);
    bool current() => active() && owner();
    try {
      if (!current()) {
        return;
      }
      await ehRequest.get(url: info.downloadUrl!, cancelToken: token, options: ehRequest.archiveOptions());
    } on DioException catch (e) {
      if (!current()) {
        return;
      }
      if (e.response?.statusCode != 410 && e.response?.statusCode != 404) {
        return pauseDownloadArchive(gid);
      }

      final data = e.response?.data;
      if (data is String) {
        const locations = 'This archive session has been used from too many different locations';
        const quota = 'IP quota exhausted';
        const expired = 'Expired or invalid session';
        if (data.contains('You have clocked too many downloaded bytes on this gallery')) {
          snack('archiveError'.tr, '${'410Hints'.tr} : ${archive.title}');
          return pauseDownloadArchive(gid, needReUnlock: true);
        }
        if (data.contains(locations) || data.contains(quota)) {
          snack('archiveError'.tr, data.contains(locations) ? '$locations.' : '$quota!');
          return pauseDownloadArchive(gid, needReUnlock: true);
        }
        if (data.contains(expired)) {
          snack('archiveError'.tr, '$expired!');
          return pauseDownloadArchive(gid);
        }
      }

      // Refresh only an existing page. A failed link must never initiate a
      // second purchase, restart its retired worker or discard a partial.
      if (!mayRefresh || (info.parseSource == ArchiveParseSource.official.code && info.downloadPageUrl == null)) {
        return pauseDownloadArchive(gid);
      }
      final change = ArchiveDownloadedCompanion(
        archiveStatusCode: Value(ArchiveStatus.parsedDownloadPageUrl.code),
        downloadUrl: const Value(null),
      );
      if (!await _editTransfer(archive, info, change, failedWorker: task)) {
        if (current()) {
          await pauseDownloadArchive(gid);
        }
        return;
      }
      info.speedComputer.pause();
      await _resolveArchiveUrl(archive, info, current, true);
    } catch (error) {
      if (current()) {
        log.warning('Cannot check archive $gid (${error.runtimeType})');
        await pauseDownloadArchive(gid);
      }
      return;
    } finally {
      if (active() && !owner()) {
        await pauseDownloadArchive(gid, needReUnlock: info.parseSource == ArchiveParseSource.official.code);
      }
    }

    if (current()) {
      if (!mayRefresh) {
        return pauseDownloadArchive(gid);
      }
      return _doDownloadArchiveViaMultiIsolate(archive, mayRefresh: false);
    }
  }

  int _freeDownloadSlots({int? except}) => _maxIsolateCountsTotal - archiveDownloadInfos.entries
      .where((e) => e.key != except && e.value.archiveStatus == ArchiveStatus.downloading)
      .fold<int>(0, (count, entry) => count + entry.value._occupiedSlots);

  Future<void> _tryWakeWaitingTasks() async {
    if (ArchiveDownloadFiles.changingRoot) {
      return;
    }
    final free = _freeDownloadSlots();
    if (free <= 0) {
      return;
    }

    ArchiveDownloadedData? next;
    for (final info in archiveDownloadInfos.values) {
      final row = info._archivePathData;
      final task = info.downloadTask;
      if (info.archiveStatus == ArchiveStatus.waitingIsolate &&
          row != null &&
          !isDeletingArchive(row.gid) &&
          task != null &&
          downloadSetting.archiveDownloadIsolateCount.value <= free &&
          (next == null || row.insertTime.compareTo(next.insertTime) < 0)) {
        next = row;
      }
    }
    if (next == null) {
      return;
    }
    final info = archiveDownloadInfos[next.gid]!;
    await _updateArchiveStatus(next.gid, ArchiveStatus.downloading);
    if (_currentTask(next, info)) {
      unawaited(downloadArchive(next, resume: true));
    }
  }

  Future<void> _onIsolateCountChange() async {
    final changes = <Future<void>>[];
    for (final info in archiveDownloadInfos.values) {
      final task = info.downloadTask;
      // JDownloader can write a new chunk table even while paused. Leave
      // idle files untouched until the user's next verified resume.
      if (task != null && task.status == TaskStatus.downloading && info.downloadCompleter?.isCompleted == false &&
          !info._finishingCopy && task.activeIsolateCount > 0) {
        changes.add(_applyThreadCount(info, task));
      }
    }
    await Future.wait(changes);
    if (!isClosed) {
      await _tryWakeWaitingTasks();
    }
  }

  Future<void> _applyThreadCount(ArchiveDownloadInfo info, JDownloadTask task) {
    final token = info.cancelToken;
    Future<void> apply() async {
      try {
        while (!token.isCancelled && identical(info.downloadTask, task) && task.status != TaskStatus.completed && !info._finishingCopy &&
            task.isolateCount != downloadSetting.archiveDownloadIsolateCount.value) {
          final requested = downloadSetting.archiveDownloadIsolateCount.value;
          if (downloadSetting.manageArchiveDownloadConcurrency.isTrue && requested > info._occupiedSlots &&
              requested > _freeDownloadSlots(except: info._archivePathData?.gid)) {
            return;
          }
          // Reserve capacity before yielding to any other transfer.
          info._resizingTo = requested;
          try {
            await task.changeIsolateCount(requested);
          } finally {
            info._resizingTo = 0;
          }
          if (task.isolateCount != requested) {
            return;
          }
        }
      } catch (error) {
        log.warning('Could not update archive concurrency (${error.runtimeType})');
      }
    }
    return info._changingThreads ??= apply().whenComplete(() => info._changingThreads = null);
  }

  void _onProxyConfigChange() {
    for (ArchiveDownloadInfo archiveDownloadInfo in archiveDownloadInfos.values) {
      if (archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.downloading.code && archiveDownloadInfo.downloadTask != null) {
        archiveDownloadInfo.downloadTask!.setProxy(ehRequest.currentProxyConfig());
      }
    }
  }

  void _onTimeoutChange() {
    for (ArchiveDownloadInfo archiveDownloadInfo in archiveDownloadInfos.values) {
      if (archiveDownloadInfo.archiveStatus.code <= ArchiveStatus.unpacking.code && archiveDownloadInfo.downloadTask != null) {
        archiveDownloadInfo.downloadTask!.changeConnectionTimeout(Duration(milliseconds: networkSetting.connectTimeout.value));
        archiveDownloadInfo.downloadTask!.changeReceiveTimeout(Duration(milliseconds: networkSetting.receiveTimeout.value));
      }
    }
  }

  bool _isTaskInStatus(int gid, List<ArchiveStatus> statuses) {
    return !isDeletingArchive(gid) && statuses.contains(archiveDownloadInfos[gid]?.archiveStatus);
  }

  Future<void> _updateArchiveStatus(int gid, ArchiveStatus archiveStatus) async {
    final archiveDownloadInfo = archiveDownloadInfos[gid];
    if (archiveDownloadInfo == null || (isDeletingArchive(gid) && archiveStatus != ArchiveStatus.paused)) {
      return;
    }

    if (archiveDownloadInfo.archiveStatus != archiveStatus) {
      if (archiveDownloadInfo.archiveStatus == ArchiveStatus.completed || archiveStatus == ArchiveStatus.completed) {
        _coverResolver.invalidate(gid);
      }
      archiveDownloadInfo.archiveStatus = archiveStatus;
      await _updateArchiveInDatabase(gid);
      update(['$archiveStatusId::$gid']);
    }
  }

  // TASKS

  bool _needsOfficialUnlock(ArchiveDownloadedData row) =>
      row.archiveStatusCode >= ArchiveStatus.unlocking.code && row.archiveStatusCode <= ArchiveStatus.parsingDownloadUrl.code &&
      row.parseSource == ArchiveParseSource.official.code && row.downloadPageUrl == null && row.downloadUrl == null;

  bool Function() _lookupOwner(int source) {
    final session = ehRequest.archiveSession;
    if (source == ArchiveParseSource.official.code) {
      return () => session == ehRequest.archiveSession;
    }
    final settings = archiveBotSetting;
    final type = settings.botType.value;
    final address = settings.apiAddress.value;
    final key = settings.apiKey.value;
    return () => session == ehRequest.archiveSession && identical(settings, archiveBotSetting) &&
        type == settings.botType.value && address == settings.apiAddress.value && key == settings.apiKey.value;
  }

  Future<void> _resolveArchiveUrl(ArchiveDownloadedData archive, ArchiveDownloadInfo info, bool Function() active, bool reParse) async {
    final gid = archive.gid;
    final owner = _lookupOwner(info.parseSource);
    bool current() => active() && owner();
    final state = info.archiveStatus;
    if (state.code < ArchiveStatus.unlocking.code || state.code > ArchiveStatus.parsingDownloadUrl.code || !current()) {
      return;
    }
    if (info.downloadUrl != null) {
      info.archiveStatus = ArchiveStatus.parsedDownloadUrl;
      return;
    }

    // Pause replaces info.cancelToken. A retry or a late response still
    // belongs to the original attempt, never to the replacement token.
    final token = info.cancelToken;
    Future<T> request<T>(Future<T> Function() send) => retry(
          () {
            if (!current()) {
              throw CancelException();
            }
            return send();
          },
          retryIf: (e) => current() && e is DioException && e.type != DioExceptionType.cancel,
          maxAttempts: _maxRetryTimes,
        );

    final official = info.parseSource == ArchiveParseSource.official.code;
    try {
      if (official && info.downloadPageUrl == null) {
        // Both a pending ZIP and an unexpected server page can lack a
        // link. Space out consecutive responses and leave a manual retry.
        var first = state == ArchiveStatus.unlocking;
        for (var attempt = 0; current() && info.downloadPageUrl == null; attempt++) {
          if (attempt >= _maxPreparationRequests) {
            snack('archiveError'.tr, 'downloadTimeout'.tr);
            return pauseDownloadArchive(gid);
          }
          if (attempt > 0) {
            await Future<void>.delayed(Duration(seconds: attempt.clamp(1, 5)));
            if (!current()) {
              return;
            }
          }
          if (!first) {
            await _updateArchiveStatus(gid, ArchiveStatus.parsingDownloadPageUrl);
          }
          final result = await request(() => ehRequest.requestUnlockArchive(
                url: archive.archivePageUrl.replaceFirst('--', '-'),
                isOriginal: archive.isOriginal,
                cancelToken: token,
                parser: EHSpiderParser.unlockArchivePage2DownloadArchivePageUrl,
              ));
          if (!current()) {
            return;
          }
          if (!result.success) {
            snack('archiveError'.tr, result.msg);
            return pauseDownloadArchive(gid);
          }
          info.downloadPageUrl = result.url;
          if (first) {
            await _updateArchiveStatus(gid, ArchiveStatus.unlocked);
            first = false;
          } else if (result.url != null) {
            await _updateArchiveStatus(gid, ArchiveStatus.parsedDownloadPageUrl);
          }
        }
      }
      if (!current()) {
        return;
      }
      await _updateArchiveStatus(gid, ArchiveStatus.parsingDownloadUrl);
      if (!current()) {
        return;
      }
      final String downloadPath;
      if (official) {
        downloadPath = await request(() => ehRequest.get(
              url: info.downloadPageUrl!,
              cancelToken: token,
              options: ehRequest.archiveOptions(),
              parser: EHSpiderParser.downloadArchivePage2DownloadUrl,
            ));
      } else {
        if (!archiveBotSetting.isReady) {
          snack('archiveError'.tr, 'pauseDownloadByInvalidArchiveBotKey'.tr);
          return pauseDownloadArchive(gid);
        }
        final type = archiveBotSetting.botType.value;
        final address = archiveBotSetting.apiAddress.value!;
        final key = archiveBotSetting.apiKey.value!;
        final response = await request(() => archiveBotRequest.requestResolve(
              botType: type,
              apiAddress: address,
              apiKey: key,
              gid: gid,
              token: archive.token,
              reParse: reParse,
              cancelToken: token,
            ));
        if (!current()) {
          return;
        }
        if (!response.isSuccess) {
          snack('archiveError'.tr, response.errorMessage);
          return pauseDownloadArchive(gid);
        }
        downloadPath = type.parseResolve(response.data).url;
      }
      if (!current()) {
        return;
      }
      final uri = Uri.parse(downloadPath);
      final parameters = Map.of(uri.queryParameters)
        ..remove('autostart')
        ..putIfAbsent('start', () => '1');
      var target = uri.replace(queryParameters: parameters);
      // The bot returns the original URL. The resampled copy ends in /3.
      if (!official && !archive.isOriginal) {
        final segments = target.pathSegments;
        if (segments.isNotEmpty && segments.last == '2') {
          target = target.replace(pathSegments: [...segments.take(segments.length - 1), '3']);
        } else {
          log.warning('Archive provider returned an unexpected URL format');
        }
      }
      info.downloadUrl = official ? 'https://${Uri.parse(info.downloadPageUrl!).host}$target' : target.toString();
      return _updateArchiveStatus(gid, ArchiveStatus.parsedDownloadUrl);
    } on CancelException {
      return;
    } catch (error) {
      if (!current()) {
        return;
      }
      log.download('Archive $gid lookup failed: ${error.runtimeType}');
      if (error is EHSiteException) {
        snack('archiveError'.tr, error.message);
        if (error.shouldPauseAllDownloadTasks) {
          return _pauseAll();
        }
      } else if (error is! DioException) {
        snack('archiveError'.tr, error.toString());
      }
      // Each failed request has used its own retry budget.
      return pauseDownloadArchive(gid);
    } finally {
      if (active() && !owner()) {
        await pauseDownloadArchive(gid, needReUnlock: official);
      }
    }
  }

  Future<void> _pauseInvalidTransfer(ArchiveDownloadedData archive, ArchiveDownloadInfo info, Object error) async {
    if (_currentTask(archive, info) && !isDeletingArchive(archive.gid)) {
      log.warning('Could not open archive transfer ${archive.gid} (${error.runtimeType})');
      toast('operationFailed'.tr);
      await pauseDownloadArchive(archive.gid);
    }
  }

  Future<void> _doDownloadArchiveViaMultiIsolate(ArchiveDownloadedData archive, {bool mayRefresh = true}) async {
    ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadInfos[archive.gid]!;
    if (!_isTaskInStatus(archive.gid, [ArchiveStatus.parsedDownloadUrl, ArchiveStatus.waitingIsolate, ArchiveStatus.downloading])) {
      return;
    }

    log.download('Begin to download archive: ${archive.title}, original: ${archive.isOriginal}');

    final token = archiveDownloadInfo.cancelToken;
    final owner = _lookupOwner(archiveDownloadInfo.parseSource);
    final root = downloadSetting.downloadPath.value;
    _detachMovedWorker(archiveDownloadInfo);
    final ArchiveDownloadFiles files;
    final JDownloadTask task;
    try {
      files = ArchiveDownloadFiles(archive);
      task = archiveDownloadInfo.downloadTask ??= _generateDownloadTask(archiveDownloadInfo.downloadUrl!, archive, files);
    } catch (error) {
      return _pauseInvalidTransfer(archive, archiveDownloadInfo, error);
    }
    await _updateArchiveStatus(archive.gid, ArchiveStatus.downloading);
    if (token.isCancelled || root != downloadSetting.downloadPath.value || isDeletingArchive(archive.gid) || !_currentTask(archive, archiveDownloadInfo)) {
      return;
    }

    if (!identical(task, archiveDownloadInfo.downloadTask) || !files.isCurrent ||
        (task.status != TaskStatus.completed && (!files.canTransfer || !archiveDownloadInfo._matchesPartial(files)))) {
      return pauseDownloadArchive(archive.gid);
    }
    if (task.status != TaskStatus.completed) {
      if (downloadSetting.manageArchiveDownloadConcurrency.isTrue && downloadSetting.archiveDownloadIsolateCount.value > _freeDownloadSlots(except: archive.gid)) {
        log.download('Archive ${archive.title} is waiting isolates...');
        archiveDownloadInfo.speedComputer.pause();
        return _updateArchiveStatus(archive.gid, ArchiveStatus.waitingIsolate);
      }

      archiveDownloadInfo.speedComputer
        ..resetDownloadedBytes(task.currentBytes)
        ..start();
      try {
        archiveDownloadInfo._idlePartial = null;
        if (task.isolateCount != downloadSetting.archiveDownloadIsolateCount.value) {
          await _applyThreadCount(archiveDownloadInfo, task);
          if (token.isCancelled || !_currentTask(archive, archiveDownloadInfo) || !identical(task, archiveDownloadInfo.downloadTask)) {
            return;
          }
          if (!files.canTransfer || task.isolateCount != downloadSetting.archiveDownloadIsolateCount.value) {
            return pauseDownloadArchive(archive.gid);
          }
        }
        final done = archiveDownloadInfo.downloadCompleter = Completer<void>();
        await Future.wait<void>([done.future, task.start()], eagerError: true);
      } on CancelException catch (_) {
        archiveDownloadInfo.downloadCompleter = null;
        return;
      } on JDownloadException catch (e) {
        archiveDownloadInfo.downloadCompleter = null;

        if (e.type == JDownloadExceptionType.fetchContentLengthFailed || e.type == JDownloadExceptionType.downloadFailed) {
          DioException dioException = e.error;
          Response? response = dioException.response;

          /// download too many bytes will cause 410/404
          if (response?.statusCode == 410 || response?.statusCode == 404) {
            if (!token.isCancelled && _currentTask(archive, archiveDownloadInfo)) {
              await _check410Or404Reason(archive, archiveDownloadInfo, task, mayRefresh, owner);
            }
            return;
          }

          /// too many download thread will cause 410
          else if (response?.statusCode == 429) {
            log.download('${'429Hints'.tr} Archive: ${archive.title}');
            snack('archiveError'.tr, '429Hints'.tr, isShort: true);
            return await pauseDownloadArchive(archive.gid);
          } else {
            log.download('Download archive failed: ${archive.title}, original: ${archive.isOriginal}, reason: ${e.runtimeType}');
            snack('archiveError'.tr, e.error?.toString() ?? e.type.desc, isShort: true);
            return pauseDownloadArchive(archive.gid);
          }
        } else {
          log.download('Download archive failed: ${archive.title}, original: ${archive.isOriginal}, reason: ${e.runtimeType}');
          snack('archiveError'.tr, e.error?.toString() ?? e.type.desc, isShort: true);
          return pauseDownloadArchive(archive.gid);
        }
      } on Exception catch (e) {
        log.download('Failed to download archive ${archive.title}, reason: ${e.runtimeType}');
        snack('archiveError'.tr, e.toString(), isShort: true);
        archiveDownloadInfo.downloadCompleter = null;
        return pauseDownloadArchive(archive.gid);
      }
    }

    bool finishedHere() => !token.isCancelled && identical(archiveDownloadInfo.downloadTask, task) && _currentTask(archive, archiveDownloadInfo);
    try {
      if (!finishedHere()) {
        return;
      }
      archiveDownloadInfo.speedComputer.dispose();
      final transfer = _transferSnapshot(archive, archiveDownloadInfo);
      archiveDownloadInfo._pendingUnpack = await files.finishCopy(transfer, finishedHere, ArchiveStatus.downloaded.code);
      archiveDownloadInfo.archiveStatus = ArchiveStatus.downloaded;
      update(['$archiveStatusId::${archive.gid}']);
    } catch (error, stack) {
      if (finishedHere()) {
        log.error('Could not record archive ZIP ${archive.gid}', error.runtimeType, stack);
        toast('unpackingArchiveError'.tr);
        await _pauseAfterUnpackFailure(archive.gid);
      }
    } finally {
      // Keep pauseAll waiting until the final ZIP has a durable owner.
      archiveDownloadInfo.downloadCompleter = null;
    }
  }

  Future<void> _unpackingArchive(ArchiveDownloadedData archive, ArchiveDownloadInfo info) async {
    final gid = archive.gid;
    bool current() => !isDeletingArchive(gid) && _currentTask(archive, info);
    if (!current() || !_isTaskInStatus(gid, [ArchiveStatus.downloaded, ArchiveStatus.unpacking])) {
      return;
    }

    // Extraction owns no downloader slots and may take minutes.
    unawaited(_tryWakeWaitingTasks());
    try {
      final files = ArchiveDownloadFiles(archive, interrupted: info._pendingUnpack ??= ArchiveUnpackState());
      final worker = info.downloadTask;
      if (worker != null && !equals(worker.savePath, files.zip)) {
        throw StateError('Archive worker path changed');
      }
      await files.unpack(extractArchive, current, ArchiveStatus.completed.code);
      if (!_currentTask(archive, info)) {
        return;
      }
      info._pendingUnpack = null;
      _coverResolver.invalidate(gid);
      info.archiveStatus = ArchiveStatus.completed;
      update(['$archiveStatusId::$gid']);
    } catch (error, stack) {
      if (current()) {
        log.error('Could not unpack archive $gid', error, stack);
        toast('unpackingArchiveError'.tr);
        await _pauseAfterUnpackFailure(gid);
      }
    }
  }

  Future<void> _pauseAfterUnpackFailure(int gid) async {
    final info = archiveDownloadInfos[gid];
    final pending = info?._pendingUnpack;
    try {
      if (pending == null || info == null) {
        await _updateArchiveStatus(gid, ArchiveStatus.paused);
      } else {
        info.archiveStatus = ArchiveStatus.paused;
        await pending.pause(info._archivePathData!, ArchiveStatus.paused.code);
      }
    } catch (error, stack) {
      log.error('Could not persist interrupted archive $gid', error, stack);
    } finally {
      if (pending != null && identical(info, archiveDownloadInfos[gid])) {
        update(['$archiveStatusId::$gid']);
      }
    }
  }

  // ALL

  Future<void> _instantiateFromDB() async {
    allGroups = (await ArchiveGroupDao.selectArchiveGroups()).map((e) => e.groupName).toList();
    log.debug('init Archive groups: $allGroups');

    List<ArchiveDownloadedData> archives = await ArchiveDao.selectArchives();
    final pending = await ArchiveUnpackState.load();
    for (ArchiveDownloadedData archive in archives) {
      final retry = pending[archive.gid.toString()];
      final status = archive.archiveStatusCode;
      if (retry == null && status != ArchiveStatus.downloaded.code && status != ArchiveStatus.unpacking.code) {
        _initArchiveInMemory(archive, sort: false);
      } else {
        // JDownloader would accept any existing ZIP as a completed download.
        // Keep its URL in SQLite but do not construct a worker on this path.
        if (status == ArchiveStatus.downloaded.code || status == ArchiveStatus.unpacking.code) {
          retry?.deferPause(archive, ArchiveStatus.paused.code);
        }
        final paused = archive.copyWith(archiveStatusCode: ArchiveStatus.paused.code, downloadUrl: const Value(null));
        _initArchiveInMemory(paused, sort: false);
        archiveDownloadInfos[archive.gid]!
          ..downloadUrl = archive.downloadUrl
          .._pendingUnpack = retry ?? ArchiveUnpackState();
      }
    }
    _sortArchives();
  }

  Future<ArchiveDownloadedData?> _initArchiveInfo(ArchiveDownloadedData archive) async {
    /// Compute and attach the sanitized title before the first DB write so the
    /// path is frozen for the lifetime of this download task.
    final int reservedBytes = utf8.encode('Archive - ${archive.gid} - ').length;
    archive = archive.copyWith(sanitizedTitle: Value(_computeSanitizedArchiveTitle(archive.title, reservedBytes)));

    try {
      if (!await _saveArchiveAndGroupInDatabase(archive)) {
        return null;
      }
    } catch (error) {
      log.warning('Cannot register archive ${archive.gid} (${error.runtimeType})');
      toast('operationFailed'.tr);
      return null;
    }

    _initArchiveInMemory(archive);
    return archive;
  }

  // DB

  Future<bool> _saveArchiveAndGroupInDatabase(ArchiveDownloadedData archive) async {
    final account = _needsOfficialUnlock(archive) ? ehRequest.archiveAccount : null;
    return appDb.transaction(() async {
      await ArchiveGroupDao.insertArchiveGroup(ArchiveGroupData(groupName: archive.groupName, sortOrder: 0));

      if (archive.archiveStatusCode == ArchiveStatus.unlocking.code && !await ArchiveDownloadFiles(archive).canRegister()) {
        throw StateError('Archive destination already occupied or moved');
      }
      await ArchiveDao.bindUnlock(appDb, archive, account);
      return await ArchiveDao.insertArchive(
            ArchiveDownloadedCompanion.insert(
              gid: Value(archive.gid),
              token: archive.token,
              title: archive.title,
              category: archive.category,
              pageCount: archive.pageCount,
              galleryUrl: archive.galleryUrl,
              coverUrl: archive.coverUrl,
              uploader: Value(archive.uploader),
              size: archive.size,
              publishTime: archive.publishTime,
              archiveStatusCode: archive.archiveStatusCode,
              archivePageUrl: archive.archivePageUrl,
              downloadPageUrl: const Value(null),
              downloadUrl: const Value(null),
              sortOrder: Value(archive.sortOrder),
              groupName: archive.groupName,
              isOriginal: archive.isOriginal,
              insertTime: archive.insertTime,
              tags: Value(archive.tags),
              tagRefreshTime: Value(archive.tagRefreshTime),
              parseSource: Value(archive.parseSource),
              sanitizedTitle: Value(archive.sanitizedTitle),
            ),
          ) >
          0;
    });
  }

  Future<bool> _updateArchiveInDatabase(int gid) async {
    ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadInfos[gid]!;

    return await ArchiveDao.updateArchive(
          ArchiveDownloadedCompanion(
            gid: Value(gid),
            archiveStatusCode: Value(archiveDownloadInfo.archiveStatus.code),
            downloadPageUrl: archiveDownloadInfo.downloadPageUrl == null ? const Value.absent() : Value(archiveDownloadInfo.downloadPageUrl),
            downloadUrl: archiveDownloadInfo.downloadUrl == null ? const Value.absent() : Value(archiveDownloadInfo.downloadUrl),
            size: Value(archiveDownloadInfo.size),
          ),
          task: archiveDownloadInfo._archivePathData,
        ) >
        0;
  }

  // MEMORY

  void _initArchiveInMemory(ArchiveDownloadedData archive, {bool sort = true}) {
    if (!allGroups.contains(archive.groupName)) {
      allGroups.add(archive.groupName);
    }
    archives.add(archive);

    archiveDownloadInfos[archive.gid] = ArchiveDownloadInfo(
      size: archive.size,
      parseSource: archive.parseSource,
      downloadPageUrl: archive.downloadPageUrl,
      downloadUrl: archive.downloadUrl,
      archiveStatus: ArchiveStatus.fromCode(archive.archiveStatusCode),
      cancelToken: CancelToken(),
      speedComputer: SpeedComputer(
        updateCallback: () => update(['$archiveSpeedComputerId::${archive.gid}::${archive.isOriginal}']),
      ),
      sortOrder: archive.sortOrder,
      group: archive.groupName,
    ).._archivePathData = archive;

    if (archive.downloadUrl != null) {
      _restoreArchiveTransfer(archive);
    }

    if (sort) {
      _sortArchives();
    }
    update([galleryCountChangedId, '$archiveStatusId::${archive.gid}']);
  }

  void _restoreArchiveTransfer(ArchiveDownloadedData archive) {
    final info = archiveDownloadInfos[archive.gid]!;
    try {
      final task = _generateDownloadTask(archive.downloadUrl!, archive, ArchiveDownloadFiles(archive));
      info.speedComputer.resetDownloadedBytes(task.currentBytes);
      info.downloadTask = task;
    } catch (error) {
      // JDownloader decodes .jdtemp synchronously. Leave an unreadable
      // transfer in place for explicit deletion, without starting an unlock.
      if (info.archiveStatus != ArchiveStatus.completed && info.archiveStatus != ArchiveStatus.needReUnlock) {
        info.archiveStatus = ArchiveStatus.paused;
      }
      log.warning('Could not restore archive transfer ${archive.gid} (${error.runtimeType})');
    }
  }

  // DISK

  Future<void> _writeArchiveMetadata(ArchiveDownloadedData archive, {String? comicInfo}) async {
    final info = archiveDownloadInfos[archive.gid];
    bool current() => info != null && !isDeletingArchive(archive.gid) && _currentTask(archive, info);
    if (!current()) {
      return;
    }
    try {
      final root = downloadSetting.downloadPath.value;
      if (info?.archiveStatus == ArchiveStatus.downloaded || info?.archiveStatus == ArchiveStatus.unpacking) {
        await info?._running;
      }
      if (current() && root == downloadSetting.downloadPath.value) {
        final files = ArchiveDownloadFiles(archive, interrupted: info?._pendingUnpack);
        await files.writeMetadata(current, comicInfo: comicInfo);
      }
    } catch (error, stack) {
      if (current()) {
        log.error('Could not update archive metadata ${archive.gid}', error, stack);
      }
    }
  }

  Future<void> _ensureDownloadDirExists() async {
    try {
      await Directory(downloadSetting.downloadPath.value).create(recursive: true);
    } on Exception catch (e) {
      log.error('Create download directory failed', e);
    }
  }
}

class ArchiveDownloadInfo {
  /// The current directory name is frozen in the download task or repaired
  /// on restore. Keep its record here for lookup by gid without a list scan.
  ArchiveDownloadedData? _archivePathData;

  /// Archive true size is different from which displayed in detail page
  int size;

  int parseSource;

  String? downloadPageUrl;

  String? downloadUrl;

  ArchiveStatus archiveStatus;

  CancelToken cancelToken;

  Future<void>? _running;
  Future<void>? _changingThreads;
  int _resizingTo = 0;

  // JDownloader stays in "downloading" until the final file has been
  // renamed. Reconfiguring its workers here would start another copy.
  bool get _finishingCopy => downloadCompleter != null && size > 0 && speedComputer.downloadedBytes >= size;

  int get _occupiedSlots {
    final worker = downloadTask;
    if (worker == null) {
      return 0;
    }
    final active = worker.activeIsolateCount;
    // Ready callbacks arrive separately during startup. Reserve the full
    // allocation until the worker has finished starting all its isolates.
    final used = active > 0 && worker.status == TaskStatus.downloading ? active : worker.isolateCount;
    return _resizingTo > used ? _resizingTo : used;
  }

  ArchiveUnpackState? _pendingUnpack;
  ({String path, String? version})? _idlePartial;

  bool _matchesPartial(ArchiveDownloadFiles files) {
    final before = _idlePartial;
    return before == null || before.path != files.partial || before == files.partialStamp;
  }

  JDownloadTask? downloadTask;

  Completer? downloadCompleter;

  SpeedComputer speedComputer;

  int sortOrder;

  String group;

  ArchiveDownloadInfo({
    required this.size,
    required this.parseSource,
    this.downloadPageUrl,
    this.downloadUrl,
    required this.archiveStatus,
    required this.cancelToken,
    this.downloadTask,
    this.downloadCompleter,
    required this.speedComputer,
    required this.sortOrder,
    required this.group,
  });

  @override
  String toString() {
    return 'ArchiveDownloadInfo{size: $size, parseSource: $parseSource, archiveStatus: $archiveStatus, sortOrder: $sortOrder}';
  }
}

enum ArchiveStatus {
  needReUnlock(10),
  paused(20),
  unlocking(30),
  unlocked(35),
  parsingDownloadPageUrl(40),
  parsedDownloadPageUrl(45),
  parsingDownloadUrl(50),
  parsedDownloadUrl(55),
  waitingIsolate(58),
  downloading(60),
  downloaded(70),
  unpacking(80),
  completed(90),
  ;

  final int code;

  const ArchiveStatus(this.code);

  factory ArchiveStatus.fromCode(int code) {
    return ArchiveStatus.values.firstWhere((s) => s.code == code);
  }
}

enum OldArchiveStatus {
  none,
  needReUnlock,
  paused,
  unlocking,
  parsingDownloadPageUrl,
  parsingDownloadUrl,
  downloading,
  downloaded,
  unpacking,
  completed,
}

enum ArchiveParseSource {
  official(0),
  bot(1),
  ;

  final int code;

  const ArchiveParseSource(this.code);

  factory ArchiveParseSource.fromCode(int code) {
    return ArchiveParseSource.values.firstWhere((s) => s.code == code);
  }
}
