import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/get_instance.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:path/path.dart';
import 'package:retry/retry.dart';

import '../database/dao/super_resolution_info_dao.dart';
import '../enum/loading_state.dart';
import '../model/gallery_image.dart';
import '../utils/file_util.dart';
import 'jh_service.dart';
import 'path_service.dart';
import '../utils/archive_util.dart';
import '../utils/eh_executor.dart';
import 'log.dart';
import '../utils/toast_util.dart';
import '../utils/table.dart' as util;
import 'archive_download_service.dart';
import 'gallery_download/gallery_download_service.dart';
import 'gallery_download/gallery_images_retainer.dart';

SuperResolutionService superResolutionService = SuperResolutionService();

class SuperResolutionService extends GetxController with JHLifeCircleBeanErrorCatch, GalleryImagesRetainer implements JHLifeCircleBean {
  static const String downloadId = 'downloadId';
  static const String superResolutionId = 'superResolutionId';
  static const String superResolutionImageId = 'superResolutionImageId';

  LoadingState downloadState = LoadingState.idle;
  String downloadProgress = '0%';

  final _busy = ValueNotifier(false);
  ValueListenable<bool> get busy => _busy;
  late final EHExecutor executor = EHExecutor(onBusyChanged: (busy) => _busy.value = busy);

  util.Table<int, SuperResolutionType, SuperResolutionInfo> superResolutionInfoTable = util.Table();

  static const String imageDirName = 'super_resolution';

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies
    ..add(galleryDownloadService)
    ..add(archiveDownloadService);

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);

    if (!await galleryDownloadService.completed) {
      return;
    }
    if (!await archiveDownloadService.completed) {
      return;
    }

    final types = SuperResolutionType.values.asMap();
    final statuses = SuperResolutionStatus.values.asMap();
    for (final data in await SuperResolutionInfoDao.selectAllSuperResolutionInfo()) {
      final type = types[data.type];
      final status = statuses[data.status];
      if (type == null || status == null) {
        log.warning('Invalid super-resolution row for ${data.gid}: ${data.type}/${data.status}');
        continue;
      }
      // A path repair may already have handed off a newer row while loading.
      if (get(data.gid, type)?._stored != null) {
        continue;
      }
      final source = _source(data.gid, type);
      if (source == null) {
        try {
          await SuperResolutionInfoDao.deleteOrphan(data, archive: type == SuperResolutionType.archive);
        } catch (error, stack) {
          log.error('Could not remove orphaned super-resolution row for ${data.gid}', error, stack);
        }
        continue;
      }
      final info = SuperResolutionInfo(type, status, [
        if (data.imageStatuses.isNotEmpty)
          for (final value in data.imageStatuses.split(',')) statuses[int.tryParse(value)] ?? SuperResolutionStatus.paused,
      ])
        .._stored = data;
      if (status == SuperResolutionStatus.success && (info.imageStatuses.isEmpty || info.imageStatuses.any((page) => page != SuperResolutionStatus.success))) {
        info.status = SuperResolutionStatus.paused;
      }
      superResolutionInfoTable.put(data.gid, type, info);
      if (info.status == SuperResolutionStatus.running) {
        _schedule(data.gid, info, source, _files(data.gid, type));
      }
    }
    super.onInit();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @override
  void onClose() {
    for (final entry in superResolutionInfoTable.entries()) {
      entry.value._stopProcess();
    }
    super.onClose();
  }

  SuperResolutionInfo? get(int gid, SuperResolutionType type) => superResolutionInfoTable.get(gid, type);

  Object? _source(int gid, SuperResolutionType type) =>
      type == SuperResolutionType.gallery ? galleryDownloadService.galleryDownloadInfos[gid] : archiveDownloadService.archiveDownloadInfos[gid];

  SuperResolutionFiles _files(int gid, SuperResolutionType type) => SuperResolutionFiles(
        gid,
        type == SuperResolutionType.gallery ? galleryDownloadService.galleryDownloadInfos[gid] : null,
        type == SuperResolutionType.archive ? archiveDownloadService.archives.firstWhereOrNull((row) => row.gid == gid) : null,
      );

  Future<void> downloadModelFile(ModelType model) async {
    String downloadUrl;

    if (GetPlatform.isWindows) {
      downloadUrl = model.windowsDownloadUrl;
    } else if (GetPlatform.isMacOS) {
      downloadUrl = model.macDownloadUrl;
    } else if (GetPlatform.isLinux) {
      downloadUrl = model.linuxDownloadUrl;
    } else {
      toast('error'.tr);
      return;
    }

    downloadProgress = '0%';
    downloadState = LoadingState.loading;
    updateSafely([downloadId]);

    final String modelDownloadPath = join(pathService.getVisibleDir().path, '${model.type}.zip');
    final String extractPath = join(pathService.getVisibleDir().path, model.type);

    try {
      await retry(
        () => ehRequest.download(
          url: downloadUrl,
          path: modelDownloadPath,
          receiveTimeout: 10 * 60 * 1000,
          onReceiveProgress: (count, total) {
            downloadProgress = (count / total * 100).toStringAsFixed(2) + '%';
            updateSafely([downloadId]);
          },
        ),
        maxAttempts: 5,
        onRetry: (error) => log.warning('Download super-resolution model failed, retry.'),
      );
    } on DioException catch (e) {
      log.error('Download super-resolution model failed after 5 times', e.errorMsg);
      downloadState = LoadingState.error;
      updateSafely([downloadId]);
      return;
    }

    log.info('Super-resolution model downloaded, model: ${model.subType}');

    bool success = await extractZipArchive(modelDownloadPath, extractPath, updateModel: true);

    if (!success) {
      log.error('Unpacking Super-resolution model error!');
      log.uploadError(Exception('Unpacking Super-resolution model error!'));
      toast('internalError'.tr);
      downloadState = LoadingState.error;
      updateSafely([downloadId]);
      return;
    }

    File(modelDownloadPath).delete();

    String dirPath;
    if (GetPlatform.isWindows) {
      dirPath = join(extractPath, model.windowsModelExtractPath);
    } else if (GetPlatform.isMacOS) {
      dirPath = join(extractPath, model.macOSModelExtractPath);
    } else if (GetPlatform.isLinux) {
      dirPath = join(extractPath, model.linuxModelExtractPath);
    } else {
      toast('error'.tr);
      return;
    }

    superResolutionSetting.saveModelDirectoryPath(dirPath);

    downloadState = LoadingState.success;
    updateSafely([downloadId]);
  }

  Future<bool> superResolve(int gid, SuperResolutionType type) async {
    final source = _source(gid, type);
    final ready = switch (source) {
      GalleryDownloadInfo gallery => gallery.downloadProgress.downloadStatus == DownloadStatus.downloaded,
      ArchiveDownloadInfo archive => archive.archiveStatus == ArchiveStatus.completed && !archiveDownloadService.isDeletingArchive(gid),
      _ => false,
    };
    if (isClosed || source == null || !ready) {
      toast('requireDownloadComplete'.tr);
      return false;
    }

    var info = get(gid, type);
    if (info != null && (info._deleting || info.status != SuperResolutionStatus.paused)) {
      return !info._deleting;
    }
    final files = _files(gid, type);
    if (info == null) {
      GalleryDownloadInfo? gallery;
      var queued = false;
      try {
        if (type == SuperResolutionType.gallery) {
          gallery = await retainGalleryImages(gid);
        }
        final images = type == SuperResolutionType.gallery ? gallery?.images : await archiveDownloadService.getUnpackedImages(gid);
        if (isClosed ||
            !identical(source, _source(gid, type)) ||
            images == null ||
            images.firstOrNull?.path == null ||
            gallery != null && gallery.downloadProgress.downloadStatus != DownloadStatus.downloaded ||
            type == SuperResolutionType.archive && archiveDownloadService.isDeletingArchive(gid)) {
          return false;
        }
        if (get(gid, type) != null) {
          return true;
        }
        info = SuperResolutionInfo(type, SuperResolutionStatus.running, List.filled(images.length, SuperResolutionStatus.running)).._files = files;
        if (!await _insert(gid, info) || info._generation != 0 || !identical(source, _source(gid, type))) {
          return false;
        }
        queued = true;
      } catch (error, stack) {
        log.error('Could not start super-resolution for $gid', error, stack);
        toast('operationFailed'.tr);
        return false;
      } finally {
        if (gallery != null) {
          // Hand off a successful load without holding a retain in the queue.
          releaseGalleryImages(gallery, evictIfComplete: !queued || executor.scheduledCount != 0);
        }
      }
    }

    toast('${'startProcess'.tr}: $gid');
    _schedule(gid, info, source, files);
    updateSafely(['$superResolutionId::$gid']);
    return true;
  }

  void _schedule(int gid, SuperResolutionInfo info, Object source, SuperResolutionFiles files) {
    info._stored ??= info._data(gid);
    info._files = files;
    info.status = SuperResolutionStatus.running;
    final generation = ++info._generation;
    bool current() => !isClosed && identical(get(gid, info.type), info) && info._generation == generation;
    bool canRun() =>
        current() &&
        identical(_source(gid, info.type), source) &&
        files.current &&
        (info.type != SuperResolutionType.archive || !archiveDownloadService.isDeletingArchive(gid));
    executor.scheduleTask(0, () async {
      if (!current()) {
        return;
      }
      try {
        await _doSuperResolve(gid, info, files, canRun);
      } catch (error, stack) {
        log.error('Super-resolution failed for $gid', error, stack);
      } finally {
        // Empty input, unavailable model, IO failures and incomplete writes
        // must all leave a retryable job. A newer run owns its own state.
        if (current() && info.status == SuperResolutionStatus.running) {
          if (identical(_source(gid, info.type), source)) {
            await pauseSuperResolve(gid, info.type);
          } else {
            // Restore can replace a download without deleting its progress row.
            // Leave a manual retry, without writing to the new owner's row.
            info.status = SuperResolutionStatus.paused;
            info.imageStatuses.fillRange(0, info.imageStatuses.length, SuperResolutionStatus.paused);
            updateSafely(['$superResolutionId::$gid']);
          }
        }
      }
    });
  }

  Future<bool> pauseSuperResolve(int gid, SuperResolutionType type) async {
    final info = get(gid, type);
    if (info == null || info._deleting || info.status != SuperResolutionStatus.running) {
      return false;
    }

    info._stored ??= info._data(gid);
    info._generation++;
    info.status = SuperResolutionStatus.paused;
    for (var i = 0; i < info.imageStatuses.length; i++) {
      if (info.imageStatuses[i] == SuperResolutionStatus.running) {
        info.imageStatuses[i] = SuperResolutionStatus.paused;
      }
    }
    final stopped = info._stopProcess();
    final saved = await _save(gid, info);
    updateSafely(['$superResolutionId::$gid']);
    return stopped && saved && identical(get(gid, type), info) && info.status == SuperResolutionStatus.paused;
  }

  Future<bool> deleteSuperResolve(int gid, SuperResolutionType type) async {
    final info = get(gid, type);
    final source = _source(gid, type);
    if (isClosed ||
        info == null ||
        source == null ||
        info._deleting ||
        info._pending != null ||
        info._writers > 0 ||
        info.status == SuperResolutionStatus.running) {
      return false;
    }
    final files = _files(gid, type);
    bool current() =>
        !isClosed &&
        identical(get(gid, type), info) &&
        identical(source, _source(gid, type)) &&
        (type == SuperResolutionType.gallery || !archiveDownloadService.isDeletingArchive(gid));

    info._deleting = true;
    try {
      await files.delete(
        info._stored ?? info._data(gid),
        current: current,
        committed: () {
          if (identical(get(gid, type), info)) {
            forgetDeletedGallery(gid, type: type);
          }
        },
      );
      return true;
    } catch (error, stack) {
      log.error('Could not delete super-resolution result for $gid', error, stack);
      return false;
    } finally {
      info._deleting = false;
    }
  }

  /// The download transaction already removed the row and staged the files.
  void forgetDeletedGallery(int gid, {SuperResolutionType type = SuperResolutionType.gallery}) {
    final info = superResolutionInfoTable.remove(gid, type);
    if (info != null) {
      info._stopProcess();
      updateSafely(['$superResolutionId::$gid']);
    }
  }

  /// Update progress in the path repair transaction. Only a successful
  /// commit may replace the live worker or cancel its process.
  Future<VoidCallback?> prepareRestoredGallery(AppDb db, GalleryDownloadInfo gallery) async {
    const type = SuperResolutionType.gallery;
    final gid = gallery.gid;
    final saved = await SuperResolutionInfoDao.result(db, gid, type.index);
    if (saved == null || !SuperResolutionStatus.values.asMap().containsKey(saved.status)) {
      return null;
    }
    final previous = saved.imageStatuses.split(',');
    final pages = List.filled(gallery.pageCount, SuperResolutionStatus.paused);
    for (var i = 0; i < pages.length && i < previous.length; i++) {
      final image = gallery.images?.elementAtOrNull(i);
      final raw = image?.path;
      if (raw == null || image?.downloadStatus != DownloadStatus.downloaded || int.tryParse(previous[i]) != SuperResolutionStatus.success.index) {
        continue;
      }
      final output = computeImageOutputAbsolutePath(raw);
      if (!FileUtil.hasLinkedParent(output) &&
          FileSystemEntity.typeSync(join(pathService.getVisibleDir().path, raw), followLinks: false) == FileSystemEntityType.file &&
          FileSystemEntity.typeSync(output, followLinks: false) == FileSystemEntityType.file &&
          File(output).statSync().size > 0) {
        pages[i] = SuperResolutionStatus.success;
      }
    }
    final complete = pages.isNotEmpty && pages.every((page) => page == SuperResolutionStatus.success);
    final next = SuperResolutionInfo(type, complete ? SuperResolutionStatus.success : SuperResolutionStatus.paused, pages);
    final row = next._stored = next._data(gid);
    if (row != saved && !await SuperResolutionInfoDao.updateResult(db, saved, row)) {
      throw StateError('Could not transfer super-resolution progress for $gid');
    }
    return () {
      if (!isClosed && identical(_source(gid, type), gallery)) {
        final old = superResolutionInfoTable.put(gid, type, next);
        old?._stopProcess();
        updateSafely(['$superResolutionId::$gid']);
      }
    };
  }

  Future<void> _doSuperResolve(int gid, SuperResolutionInfo info, SuperResolutionFiles files, bool Function() current) async {
    if (!current()) {
      return;
    }
    GalleryDownloadInfo? gallery;
    try {
      if (info.type == SuperResolutionType.gallery) {
        gallery = await retainGalleryImages(gid);
      }
      final images = info.type == SuperResolutionType.gallery ? gallery?.images : await archiveDownloadService.getUnpackedImages(gid);
      if (!current() || images == null || images.isEmpty) {
        return;
      }

      // A missing page must not shift every subsequent success to another image.
      info._resize(images.length);
      if (images.any((image) => image?.path == null)) {
        return;
      }
      for (var i = 0; i < images.length; i++) {
        if (info.imageStatuses[i] == SuperResolutionStatus.success) {
          continue;
        }
        if (!current() || superResolutionSetting.modelDirectoryPath.value == null) {
          return;
        }

        final image = images[i]!;
        final page = SuperResolutionPage(files, i, image);
        info.imageStatuses[i] = SuperResolutionStatus.running;
        if (!await _save(gid, info) || !current()) {
          return;
        }
        updateSafely(['$superResolutionId::$gid']);
        info._writers++;
        try {
          final prepared = await page.prepare(current,
              generate: extension(page.input) == '.gif' ? null : (output) => _handleImage(image.copyWith(path: page.input), output, info, current));
          if (!prepared || !current() || !await _save(gid, info, page: page) || !current()) {
            return;
          }
        } finally {
          info._writers--;
          page.discard();
        }
        updateSafely(['$superResolutionId::$gid', '$superResolutionImageId::$gid::$i']);
      }

      if (current() && await _save(gid, info, success: true) && current()) {
        info.status = SuperResolutionStatus.success;
        updateSafely(['$superResolutionId::$gid']);
        log.info('super resolve success, gid:$gid');
      }
    } finally {
      if (gallery != null) {
        releaseGalleryImages(gallery);
      }
    }
  }

  Future<bool> _handleImage(GalleryImage rawImage, String temporaryOutput, SuperResolutionInfo info, bool Function() current) async {
    final Process process;
    try {
      process = await startProcess(rawImage, temporaryOutput);
    } catch (error, stack) {
      if (current()) {
        toast('internalError'.tr + error.toString(), isShort: false);
        log.error('Could not start super-resolution process', error, stack);
        log.uploadError(error, extraInfos: {'rawImage': rawImage});
      }
      return false;
    }

    final output = process.stdout.drain<void>();
    process.stderr.listen((event) => log.trace(String.fromCharCodes(event).trim()));
    if (current()) {
      info.currentProcess = process;
    } else {
      // Pause may arrive before Process.start returns its handle.
      process.kill();
    }
    final int exitCode;
    try {
      exitCode = await process.exitCode;
      await output;
    } finally {
      info.currentProcess = null;
    }
    if (!current() || exitCode == -1 || exitCode == -15 || exitCode == 15) {
      return false;
    }
    if (exitCode != 0) {
      toast('${'internalError'.tr} exitCode:$exitCode', isShort: false);
      log.error('${'internalError'.tr} exitCode:$exitCode');
      log.uploadError(Exception('Process Error'), extraInfos: {'rawImage': rawImage, 'exitCode': exitCode});
      return false;
    }
    return true;
  }

  @protected
  Future<Process> startProcess(GalleryImage rawImage, String temporaryOutput) {
    log.download('start to super resolve image ${rawImage.path}');

    final model = superResolutionSetting.model.value;
    final directory = superResolutionSetting.modelDirectoryPath.value!;
    final executable = join(
      directory,
      GetPlatform.isWindows
          ? model.windowsExecutableName
          : GetPlatform.isMacOS
              ? model.macOSExecutableName
              : model.linuxExecutableName,
    );
    final args = [
      '-i',
      rawImage.path!,
      '-o',
      temporaryOutput,
      '-n',
      model.subType,
      '-f',
      'png',
      '-s',
      '4',
      '-g',
      superResolutionSetting.gpuId.value.toString(),
      '-m',
      join(directory, model.modelRelativePath),
    ];
    log.trace('Run: $executable ${args.join(' ')}');
    return Process.start(executable, args, workingDirectory: pathService.getVisibleDir().path);
  }

  Future<bool> _insert(int gid, SuperResolutionInfo info) async {
    superResolutionInfoTable.put(gid, info.type, info);
    if (!await _save(gid, info, insert: true) && identical(get(gid, info.type), info)) {
      superResolutionInfoTable.remove(gid, info.type);
      toast('operationFailed'.tr);
    }
    return !isClosed && identical(get(gid, info.type), info);
  }

  // A pause must be the last write of the old run, even if its insert or a
  // page update has not yet reached SQLite.
  Future<bool> _save(int gid, SuperResolutionInfo info, {bool insert = false, bool success = false, SuperResolutionPage? page}) {
    final previous = info._pending;
    final generation = info._generation;
    final source = _source(gid, info.type);
    final files = info._files ??= _files(gid, info.type);
    bool current() =>
        !isClosed &&
        !info._deleting &&
        identical(get(gid, info.type), info) &&
        (page == null || identical(page.files, files)) &&
        source != null &&
        identical(_source(gid, info.type), source) &&
        (insert || info._generation == generation) &&
        (page == null || info.type != SuperResolutionType.archive || !archiveDownloadService.isDeletingArchive(gid));
    Future<bool> write() async {
      try {
        if (previous != null) {
          await previous;
        }
        if (!current() || !files.current) {
          return false;
        }
        final row = info._data(gid, success: success, completed: page?.index);
        await files.save(insert ? null : info._stored!, row, current, page: page);
        info._stored = row;
        if (page != null && current()) {
          info.imageStatuses[page.index] = SuperResolutionStatus.success;
        }
        return true;
      } catch (error, stack) {
        log.error('Could not save super-resolution progress for $gid', error, stack);
        return false;
      }
    }

    final pending = info._pending = write();
    return pending.whenComplete(() {
      if (identical(info._pending, pending)) {
        info._pending = null;
      }
    });
  }

  /// Carry over the matching page when upgrading a gallery.
  Future<void> copyImageInfo(GalleryDownloadedData oldGallery, GalleryDownloadedData newGallery, int oldImageSerialNo, int newImageSerialNo) async {
    const type = SuperResolutionType.gallery;
    final old = get(oldGallery.gid, type);
    if (old == null ||
        old._deleting ||
        oldImageSerialNo < 0 ||
        oldImageSerialNo >= old.imageStatuses.length ||
        old.imageStatuses[oldImageSerialNo] != SuperResolutionStatus.success) {
      return;
    }

    final gid = newGallery.gid;
    final source = galleryDownloadService.galleryDownloadInfos[oldGallery.gid];
    final target = galleryDownloadService.galleryDownloadInfos[gid];
    if (source == null || target == null || newImageSerialNo < 0 || newImageSerialNo >= target.pageCount) {
      return;
    }
    final oldPath = source.images?.elementAtOrNull(oldImageSerialNo)?.path;
    final newImage = target.images?.elementAtOrNull(newImageSerialNo);
    if (oldPath == null || newImage == null || newImage.path == null) {
      return;
    }

    var info = get(gid, type);
    try {
      if (info == null) {
        info = SuperResolutionInfo(type, SuperResolutionStatus.paused, List.filled(target.pageCount, SuperResolutionStatus.paused));
        if (!await _insert(gid, info)) {
          return;
        }
      }
      if (info._deleting ||
          info._pending != null ||
          old._deleting ||
          !identical(get(oldGallery.gid, type), old) ||
          !identical(_source(oldGallery.gid, type), source) ||
          !identical(_source(gid, type), target)) {
        return;
      }
      final files = info._files ??= _files(gid, type);
      final page = SuperResolutionPage(files, newImageSerialNo, newImage);
      info._stored ??= info._data(gid);
      bool current() =>
          !isClosed &&
          identical(get(gid, type), info) &&
          identical(_source(gid, type), target) &&
          identical(_source(oldGallery.gid, type), source) &&
          identical(get(oldGallery.gid, type), old) &&
          !old._deleting;
      info._writers++;
      try {
        if (!await page.prepare(current, copyFrom: computeImageOutputAbsolutePath(oldPath)) || !current()) {
          return;
        }
        info._resize(target.pageCount);
        if (await _save(gid, info, page: page)) {
          updateSafely(['$superResolutionId::$gid', '$superResolutionImageId::$gid::$newImageSerialNo']);
        }
      } finally {
        info._writers--;
        page.discard();
      }
    } catch (error, stack) {
      log.error('Could not copy super-resolution image', error, stack);
    }
  }

  String computeImageOutputAbsolutePath(String rawImagePath) {
    return join(pathService.getVisibleDir().path, computeImageOutputRelativePath(rawImagePath));
  }

  String computeImageOutputRelativePath(String rawImagePath) {
    return join(computeImageOutputDirPath(rawImagePath), imageOutputName(rawImagePath));
  }

  static String imageOutputName(String source) => basenameWithoutExtension(source) + (extension(source) == '.gif' ? '.gif' : '.png');

  String computeImageOutputDirPath(String rawImagePath) {
    return join(dirname(rawImagePath), imageDirName);
  }
}

class SuperResolutionInfo {
  Process? currentProcess;
  // The exact last persisted row can differ from the repaired display state.
  SuperResolutionInfoData? _stored;
  SuperResolutionFiles? _files;
  int _generation = 0;
  int _writers = 0;
  Future<bool>? _pending;
  bool _deleting = false;

  final SuperResolutionType type;
  SuperResolutionStatus status;
  List<SuperResolutionStatus> imageStatuses;

  SuperResolutionInfo(this.type, this.status, this.imageStatuses);

  bool _stopProcess() {
    try {
      return currentProcess?.kill() ?? true;
    } catch (error, stack) {
      log.error('Could not signal super-resolution process', error, stack);
      return false;
    }
  }

  void _resize(int count) {
    if (imageStatuses.length != count) {
      imageStatuses = List.generate(count, (i) => i < imageStatuses.length ? imageStatuses[i] : SuperResolutionStatus.paused);
    }
  }

  SuperResolutionInfoData _data(int gid, {bool success = false, int? completed}) => SuperResolutionInfoData(
        gid: gid,
        type: type.index,
        status: (success ? SuperResolutionStatus.success : status).index,
        imageStatuses: Iterable<int>.generate(imageStatuses.length, (i) => (i == completed ? SuperResolutionStatus.success : imageStatuses[i]).index).join(','),
      );
}

enum SuperResolutionType { gallery, archive }

enum SuperResolutionStatus { paused, running, success }
