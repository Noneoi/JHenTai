import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart';

import '../model/gallery_image.dart';
import '../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import '../setting/download_setting.dart';
import 'jh_service.dart';
import 'path_service.dart';
import 'log.dart';
import '../widget/loading_state_indicator.dart';
import 'archive_download_service.dart';

/// Load galleries in download directory but is not downloaded by JHenTai
LocalGalleryService localGalleryService = LocalGalleryService();

class LocalGalleryService extends GetxController with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String rootPath = '';

  LoadingState loadingState = LoadingState.idle;
  Future<void>? _refreshInProgress;

  List<LocalGallery> allGalleries = [];
  Map<String, List<LocalGallery>> path2GalleryDir = {};
  Map<String, List<String>> path2SubDir = {};

  Map<int, LocalGallery> gid2EHViewerGallery = {};

  List<String> get rootDirectories => path2SubDir[rootPath] ?? [];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);

    await refreshLocalGalleries();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> refreshLocalGalleries() {
    final pending = _refreshInProgress;
    if (pending != null) {
      return pending;
    }
    loadingState = LoadingState.loading;

    final preCount = allGalleries.length;
    allGalleries.clear();
    path2GalleryDir.clear();
    path2SubDir.clear();

    final start = DateTime.now();
    // Publish the in-flight future before notifying listeners that can call refresh again.
    return _refreshInProgress = Future<void>.microtask(() async {
      try {
        update([galleryCountChangedId]);
        await _loadGalleriesFromDisk();
        loadingState = LoadingState.success;
      } catch (_) {
        loadingState = LoadingState.error;
        rethrow;
      } finally {
        _refreshInProgress = null;
        log.info(
          'Refresh local galleries, preCount:$preCount, newCount: ${allGalleries.length}, timeCost: ${DateTime.now().difference(start).inMilliseconds}ms',
        );
        update([galleryCountChangedId]);
      }
    });
  }

  List<GalleryImage> getGalleryImages(LocalGallery gallery) {
    List<File> imageFiles = Directory(gallery.path).listSync().whereType<File>().where((image) => FileUtil.isImageExtension(image.path)).toList()
      ..sort(FileUtil.naturalCompareFile);

    return imageFiles
        .map(
          (file) => GalleryImage(
            url: '',
            path: relative(file.path, from: pathService.getVisibleDir().path),
            downloadStatus: DownloadStatus.downloaded,
          ),
        )
        .toList();
  }

  void deleteGallery(LocalGallery gallery, String parentPath) {
    log.info('Delete local gallery: ${gallery.title}');

    Directory dir = Directory(gallery.path);

    List<File> allFiles = dir.listSync().whereType<File>().toList();
    List<File> imageFiles = dir.listSync().whereType<File>().where((image) => FileUtil.isImageExtension(image.path)).toList();
    if (allFiles.length == imageFiles.length) {
      dir.delete(recursive: true).catchError((e) {
        log.error('Delete local gallery error!', e);
        log.uploadError(e);
      });
    } else {
      for (File file in imageFiles) {
        file.delete().catchError((e) {
          log.error('Delete local gallery error!', e);
          log.uploadError(e);
        });
      }
    }

    allGalleries.removeWhere((g) => g.title == gallery.title);
    path2GalleryDir[parentPath]?.removeWhere((g) => g.title == gallery.title);

    update([galleryCountChangedId]);
  }

  Future<void> _loadGalleriesFromDisk() async {
    try {
      final compareDirectoryPaths = FileUtil.cachedNaturalComparator(basenameWithoutExtension);
      await Future.wait(downloadSetting.extraGalleryScanPath.map((path) => _parseDirectory(Directory(path), true, compareDirectoryPaths)));
    } finally {
      final compareTitles = FileUtil.cachedNaturalComparator();
      int compareGalleries(LocalGallery a, LocalGallery b) => compareTitles(a.title, b.title);

      allGalleries.sort(compareGalleries);
      for (List<LocalGallery> dirs in path2GalleryDir.values) {
        dirs.sort(compareGalleries);
      }
    }
  }

  Future<LocalGalleryParseResult> _parseDirectory(Directory directory, bool isRootDir, Comparator<String> compareDirectoryPaths) async {
    final result = LocalGalleryParseResult();
    final children = <Future<void>>[];
    AsyncError? childFailure;
    File? cover;
    bool reportedIoError = false;

    void reportIoError(Object error, StackTrace stackTrace) {
      if (reportedIoError) {
        return;
      }
      reportedIoError = true;
      log.error('Failed to scan local gallery directory ${directory.path}', error, stackTrace);
    }

    Future<void> scanChild(Directory child) async {
      try {
        final parsed = await _parseDirectory(child, false, compareDirectoryPaths);
        if (parsed.isLegalGalleryDir || parsed.isLegalNestedGalleryDir) {
          result.isLegalNestedGalleryDir = true;
        }
      } catch (error, stackTrace) {
        // Observe failures while the parent stream can still be producing entries.
        childFailure ??= AsyncError(error, stackTrace);
      }
    }

    try {
      if (!await directory.exists() ||
          await File(join(directory.path, GalleryDownloadService.metadataFileName)).exists() ||
          await File(join(directory.path, ArchiveDownloadService.metadataFileName)).exists()) {
        return result;
      }

      final entries = directory.list().handleError(reportIoError, test: (error) => error is FileSystemException);
      await for (final entity in entries) {
        if (entity is Directory) {
          children.add(scanChild(entity));
        } else if (cover == null && entity is File && FileUtil.isImageExtension(entity.path)) {
          cover = entity;
        }
      }
    } on FileSystemException catch (error, stackTrace) {
      reportIoError(error, stackTrace);
    } finally {
      await Future.wait(children);
    }

    final failure = childFailure;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }

    final parentPath = isRootDir ? rootPath : directory.parent.path;
    if (cover != null) {
      result.isLegalGalleryDir = true;
      _initGalleryInfoInMemory(directory, cover, parentPath);
    }
    if (result.isLegalNestedGalleryDir) {
      final subDirectories = path2SubDir[parentPath] ??= [];
      subDirectories.addIfNotExists(directory.path);
      // Keep the incremental order when sibling paths have equal keys.
      subDirectories.sort(compareDirectoryPaths);
    }
    return result;
  }

  void _initGalleryInfoInMemory(Directory galleryDir, File coverImage, String parentPath) {
    LocalGallery gallery = LocalGallery(
      title: basename(galleryDir.path),
      path: galleryDir.path,
      cover: GalleryImage(
        url: '',
        path: relative(coverImage.path, from: pathService.getVisibleDir().path),
        downloadStatus: DownloadStatus.downloaded,
      ),
    );

    allGalleries.add(gallery);
    (path2GalleryDir[parentPath] ??= []).add(gallery);
  }
}

class LocalGallery {
  String title;
  String path;
  GalleryImage cover;

  LocalGallery({required this.title, required this.path, required this.cover});
}

class LocalGalleryParseResult {
  /// has images
  bool isLegalGalleryDir = false;

  /// has subDirectory that has images
  bool isLegalNestedGalleryDir = false;
}
