import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/utils/darwin_file.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart';

import '../enum/loading_state.dart';
import '../model/gallery_image.dart';
import '../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import '../setting/download_setting.dart';
import 'jh_service.dart';
import 'path_service.dart';
import 'log.dart';
import 'archive_download_service.dart';

part 'local_gallery_files.dart';

/// Load galleries in download directory but is not downloaded by JHenTai
LocalGalleryService localGalleryService = LocalGalleryService();

class LocalGalleryService extends GetxController with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String rootPath = '';

  LoadingState loadingState = LoadingState.idle;
  Future<void>? _refreshInProgress;
  Future<void>? _deletion;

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
    final deletion = _deletion;
    if (deletion != null) {
      return deletion.then((_) => refreshLocalGalleries());
    }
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

  bool canReadGallery(LocalGallery gallery) {
    try {
      final source = gallery._directory;
      if (source != null) {
        return source.isCurrent();
      }
      // Standalone reader entries have no scan identity and can never authorize deletion.
      final path = normalize(gallery.path);
      return _validRoot(gallery.path) &&
          dirname(path) != path &&
          !FileUtil.hasLinkedParent(path) &&
          _isLocalDirectory(path) &&
          !_isDownloadStaging(path);
    } on FileSystemException {
      return false;
    }
  }

  List<GalleryImage> getGalleryImages(LocalGallery gallery) {
    if (!canReadGallery(gallery)) {
      return [];
    }
    try {
      final compare = FileUtil.cachedNaturalComparator(basenameWithoutExtension);
      final files = Directory(gallery.path).listSync(followLinks: false).whereType<File>().where((file) => FileUtil.isImageExtension(file.path)).toList()
        ..sort((a, b) => compare(a.path, b.path));
      return files.map(_image).toList();
    } on FileSystemException catch (error, stack) {
      log.error('Failed to read local gallery', error, stack);
      return [];
    }
  }

  Future<bool> deleteGallery(LocalGallery gallery, String parentPath) async {
    final directory = gallery._directory;
    final siblings = path2GalleryDir[parentPath];
    if (loadingState != LoadingState.success || _deletion != null || directory == null || directory.parentPath != parentPath ||
        siblings == null || !siblings.contains(gallery)) {
      return false;
    }

    final done = Completer<void>();
    _deletion = done.future;
    try {
      await directory.deleteImages();
      allGalleries.remove(gallery);
      siblings.remove(gallery);
      if (siblings.isEmpty) {
        path2GalleryDir.remove(parentPath);
      }
      // Prune only the now-empty navigation groups. Never remove a directory from disk.
      var group = parentPath;
      while (group != rootPath && !path2GalleryDir.containsKey(group) && !path2SubDir.containsKey(group)) {
        final parent = group == directory.root.path ? rootPath : dirname(group);
        final groups = path2SubDir[parent];
        if (groups == null || !groups.remove(group) || groups.isNotEmpty) {
          break;
        }
        path2SubDir.remove(parent);
        group = parent;
      }
      update([galleryCountChangedId]);
      return true;
    } catch (error, stack) {
      log.error('Failed to delete local gallery images', error, stack);
    } finally {
      _deletion = null;
      done.complete();
    }

    // A failure may have occurred after removing the cover or some pages.
    await refreshLocalGalleries();
    return false;
  }

  Future<void> _loadGalleriesFromDisk() async {
    try {
      final compareDirectoryPaths = FileUtil.cachedNaturalComparator(basenameWithoutExtension);
      final pending = await _scanRoots();
      // Prefer the parent hierarchy. A child explicitly granted access can
      // still be scanned on its own if its parent could not be enumerated.
      while (pending.isNotEmpty) {
        final roots = pending.values.where((root) => !pending.keys.any((other) => isWithin(other, root.resolved))).toList();
        for (final root in roots) {
          pending.remove(root.resolved);
        }
        await Future.wait(roots.map((root) => _parseDirectory(Directory(root.path), root, compareDirectoryPaths, pending)));
      }
    } finally {
      final compareTitles = FileUtil.cachedNaturalComparator();
      int compareGalleries(LocalGallery a, LocalGallery b) => compareTitles(a.title, b.title);

      allGalleries.sort(compareGalleries);
      for (List<LocalGallery> dirs in path2GalleryDir.values) {
        dirs.sort(compareGalleries);
      }
    }
  }

  Future<LocalGalleryParseResult> _parseDirectory(
    Directory directory,
    _ScanRoot root,
    Comparator<String> compareDirectoryPaths,
    Map<String, _ScanRoot> pending,
  ) async {
    final result = LocalGalleryParseResult();
    final children = <Future<void>>[];
    AsyncError? childFailure;
    File? cover;
    _LocalDirectory? scanned;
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
        final parsed = await _parseDirectory(child, root, compareDirectoryPaths, pending);
        if (parsed.isLegalGalleryDir || parsed.isLegalNestedGalleryDir) {
          result.isLegalNestedGalleryDir = true;
        }
      } catch (error, stackTrace) {
        // Observe failures while the parent stream can still be producing entries.
        childFailure ??= AsyncError(error, stackTrace);
      }
    }

    try {
      if (_isDownloadStaging(directory.path)) {
        return result;
      }
      // This snapshot also checks the directory type without following a link.
      scanned = _LocalDirectory(root, directory.path);
      for (final marker in _downloadMarkers) {
        if (await FileSystemEntity.type(join(directory.path, marker), followLinks: false) != FileSystemEntityType.notFound) {
          if (pending.isNotEmpty) {
            final managed = _resolvedPath(root, directory.path);
            pending.removeWhere((path, _) => path == managed || isWithin(managed, path));
          }
          return result;
        }
      }
      if (pending.isNotEmpty) {
        pending.remove(scanned.resolved);
      }
      final entries = directory.list(followLinks: false).handleError(reportIoError, test: (error) => error is FileSystemException);
      await for (final entity in entries) {
        if (entity is Directory && dirname(entity.path) == directory.path) {
          children.add(scanChild(entity));
        } else if (cover == null && entity is File && FileUtil.isImageExtension(entity.path) && dirname(entity.path) == directory.path) {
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

    if (scanned == null || _isDownloadStaging(directory.path)) {
      return result;
    }
    final parentPath = scanned.parentPath;
    if (cover != null) {
      result.isLegalGalleryDir = true;
      final gallery = LocalGallery._scanned(scanned, _image(cover));
      allGalleries.add(gallery);
      (path2GalleryDir[parentPath] ??= []).add(gallery);
    }
    if (result.isLegalNestedGalleryDir) {
      final subDirectories = path2SubDir[parentPath] ??= [];
      subDirectories.addIfNotExists(directory.path);
      // Keep the incremental order when sibling paths have equal keys.
      subDirectories.sort(compareDirectoryPaths);
    }
    return result;
  }

  GalleryImage _image(File file) => GalleryImage(
        url: '',
        path: relative(file.path, from: pathService.getVisibleDir().path),
        downloadStatus: DownloadStatus.downloaded,
      );
}

class LocalGallery {
  final String title;
  final String path;
  final GalleryImage cover;

  final _LocalDirectory? _directory;

  LocalGallery({required this.title, required this.path, required this.cover}) : _directory = null;

  LocalGallery._scanned(_LocalDirectory directory, this.cover)
      : title = basename(directory.path),
        path = directory.path,
        _directory = directory;
}

class LocalGalleryParseResult {
  /// has images
  bool isLegalGalleryDir = false;

  /// has subDirectory that has images
  bool isLegalNestedGalleryDir = false;
}
