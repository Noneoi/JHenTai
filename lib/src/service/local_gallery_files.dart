part of 'local_gallery_service.dart';

const _downloadMarkers = [GalleryDownloadService.metadataFileName, ArchiveDownloadService.metadataFileName];
typedef _ScanRoot = ({String path, String resolved, String downloadPath, int downloadRevision});
typedef _Stamp = ({Object id, Object revision});

bool _validRoot(String path) => isAbsolute(path) && !split(path).contains('..') && !path.contains('\x00');

// Extraction and rollback directories can contain pages before any metadata
// exists. A scan may start below the staging directory, even via another path.
final _stagingPath = RegExp(r'(?:^|[/\\])\.jhentai-(?:unpack|delete|repair|download)-', caseSensitive: false);

String _downloadRoot() {
  final downloads = Directory(downloadSetting.downloadPath.value);
  return downloads.existsSync() ? downloads.resolveSymbolicLinksSync() : normalize(downloads.path);
}

bool _isDownloadStaging(String path) {
  if (!_stagingPath.hasMatch(path)) {
    return false;
  }
  try {
    final base = _downloadRoot();
    final folder = Directory(path).resolveSymbolicLinksSync();
    return isWithin(base, folder) && _stagingPath.hasMatch(relative(folder, from: base));
  } on FileSystemException {
    // A possible staging directory disappeared or changed during the scan.
    return true;
  }
}

bool _isLocalDirectory(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.directory &&
    _downloadMarkers.every((name) => FileSystemEntity.typeSync(join(path, name), followLinks: false) == FileSystemEntityType.notFound);

String _resolvedPath(_ScanRoot root, String path) => normalize(join(root.resolved, relative(path, from: root.path)));

Future<Map<String, _ScanRoot>> _scanRoots() async {
  final roots = <String, _ScanRoot>{};
  final downloadPath = downloadSetting.downloadPath.value;
  final downloadRevision = galleryDownloadService.downloadPathRevision;
  final paths = downloadSetting.extraGalleryScanPath.where(_validRoot).map(normalize).toSet();
  for (final path in paths) {
    try {
      if (dirname(path) == path || await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.directory) {
        continue;
      }
      final resolved = await Directory(path).resolveSymbolicLinks();
      if (!equals(path, resolved) && FileUtil.hasLinkedParent(path)) {
        continue;
      }
      roots.putIfAbsent(resolved, () => (path: path, resolved: resolved, downloadPath: downloadPath, downloadRevision: downloadRevision));
    } on FileSystemException catch (error, stack) {
      log.error('Failed to resolve local gallery root', error, stack);
    }
  }
  return roots;
}

class _LocalDirectory {
  final _ScanRoot root;
  final String path;
  final _Stamp _scanned;

  _LocalDirectory(this.root, this.path) : _scanned = _stamp(path, directory: true);

  String get parentPath => path == root.path ? LocalGalleryService.rootPath : dirname(path);
  late final String resolved = _resolvedPath(root, path);

  bool isCurrent({bool unchanged = false}) {
    if (!downloadSetting.extraGalleryScanPath.any((p) => _validRoot(p) && normalize(p) == root.path) ||
        Directory(path).resolveSymbolicLinksSync() != resolved ||
        _isDownloadStaging(resolved)) {
      return false;
    }
    for (var folder = path; ; folder = dirname(folder)) {
      if (!_isLocalDirectory(folder)) {
        return false;
      }
      if (folder == root.path) {
        break;
      }
      if (!isWithin(root.path, folder)) {
        return false;
      }
    }
    final current = _stamp(path, directory: true);
    return current.id == _scanned.id && (!unchanged || current == _scanned);
  }

  Future<void> deleteImages() async {
    void check({bool unchanged = false}) {
      if (downloadSetting.downloadPath.value != root.downloadPath ||
          galleryDownloadService.downloadPathRevision != root.downloadRevision ||
          !isCurrent(unchanged: unchanged)) {
        throw FileSystemException('Local gallery changed', path);
      }
    }

    check(unchanged: true);
    // A task can start writing before it has published metadata.
    final base = _downloadRoot();
    final album = isWithin(base, resolved) ? split(relative(resolved, from: base)).first : null;
    if (equals(base, resolved) || (album != null && FileUtil.isJHenTaiGalleryDirectory(Directory(album)))) {
      throw FileSystemException('Local gallery is managed', path);
    }

    final fd = Platform.isMacOS ? DarwinFile.openNoFollow(resolved, DarwinFile.directory) : null;
    try {
      if (fd != null && DarwinFile.stamp('.', fd: fd, directory: true) != _scanned) {
        throw FileSystemException('Local gallery replaced', path);
      }
      // Only list entries from this directory can become deletion targets.
      final pages = <String, _Stamp>{};
      await for (final image in Directory(path).list(followLinks: false)) {
        if (image is! File || !FileUtil.isImageExtension(image.path)) {
          continue;
        }
        final name = basename(image.path);
        if (join(path, name) != image.path || name.contains('\x00') || name.contains('\uFFFD')) {
          throw FileSystemException('Invalid local image name', image.path);
        }
        pages[name] = _stamp(image.path, fd: fd);
      }
      if (pages.isEmpty) {
        throw FileSystemException('Local gallery has no images', path);
      }
      var removed = 0;
      for (final page in pages.entries) {
        if (removed > 0 && removed % 16 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        check(unchanged: removed == 0);
        final file = join(path, page.key);
        if (_stamp(file, fd: fd) != page.value) {
          throw FileSystemException('Local image replaced', file);
        }
        if (fd != null) {
          DarwinFile.unlink(fd, page.key);
        } else {
          File(file).deleteSync();
        }
        removed++;
      }
      if (await Directory(path).list(followLinks: false).any((file) => file is File && FileUtil.isImageExtension(file.path))) {
        throw FileSystemException('Local images remain', path);
      }
      check();
    } finally {
      if (fd != null) {
        DarwinFile.close(fd);
      }
    }
  }
}

_Stamp _stamp(String path, {bool directory = false, int? fd}) {
  if (Platform.isMacOS) {
    return DarwinFile.stamp(fd == null ? path : basename(path), fd: fd ?? DarwinFile.currentDirectory, directory: directory);
  }
  final type = directory ? FileSystemEntityType.directory : FileSystemEntityType.file;
  if (FileSystemEntity.typeSync(path, followLinks: false) != type) {
    throw FileSystemException('Unexpected local entry type', path);
  }
  final stat = FileStat.statSync(path);
  return (id: type, revision: (stat.changed, stat.modified, stat.size));
}
