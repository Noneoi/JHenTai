part of 'archive_download_service.dart';

Stream<File> _listUnpackedImageFiles(Directory directory) {
  return directory.list().where((entry) => entry is File && FileUtil.isImageExtension(entry.path)).cast<File>();
}

int _compareUnpackedImageFiles(File left, File right) {
  final int order = FileUtil.naturalCompareFile(left, right);
  // Different extensions can share the same natural sort key.
  return order == 0 ? basename(left.path).compareTo(basename(right.path)) : order;
}

class _ArchiveCoverResolver {
  static const Duration _refreshInterval = Duration(minutes: 1);

  String? _downloadRoot;
  final Map<int, _ArchiveCoverLookup> _lookups = {};

  void updateDownloadRoot(String downloadRoot) {
    if (_downloadRoot != downloadRoot) {
      _downloadRoot = downloadRoot;
      clear();
    }
  }

  void clear() => _lookups.clear();

  void invalidate(int gid) => _lookups.remove(gid);

  Future<File?> lookup(int gid, String directoryPath) {
    final _ArchiveCoverLookup? previous = _lookups[gid];
    final DateTime? refreshAt = previous?.refreshAt;
    if (previous != null && previous.directoryPath == directoryPath && (refreshAt == null || DateTime.now().isBefore(refreshAt))) {
      return previous.future;
    }

    final String? root = _downloadRoot;
    final _ArchiveCoverLookup lookup = _lookups[gid] = _ArchiveCoverLookup(directoryPath);
    final _ArchiveCover? previousCover = previous?.directoryPath == directoryPath ? previous?.cover : null;
    return lookup.future = _findCover(Directory(absolute(directoryPath)), previousCover).then((cover) {
      if (!identical(_lookups[gid], lookup) || downloadSetting.downloadPath.value != root) {
        return null;
      }
      lookup.cover = cover;
      lookup.refreshAt = DateTime.now().add(_refreshInterval);
      return cover?.file;
    });
  }

  void reportReadFailure(int gid, Future<File?> future) {
    final _ArchiveCoverLookup? lookup = _lookups[gid];
    if (lookup != null && identical(lookup.future, future)) {
      lookup.cover = null;
      lookup.future = Future<File?>.value();
      lookup.refreshAt = DateTime.now().add(_refreshInterval);
    }
  }

  Future<_ArchiveCover?> _findCover(Directory directory, _ArchiveCover? previous) async {
    try {
      // An automatic thumbnail lookup stays in the archive's own directory.
      if (await FileSystemEntity.type(directory.path, followLinks: false) != FileSystemEntityType.directory) {
        return null;
      }
      final FileStat directoryStat = await directory.stat();
      if (directoryStat.type != FileSystemEntityType.directory) {
        return null;
      }
      if (previous != null && directoryStat.modified == previous.directoryModified) {
        final _ArchiveCover? cover = await _checkFile(previous.file, directoryStat.modified, previous);
        if (cover != null) {
          return cover;
        }
      }

      File? first;
      await for (final File file in _listUnpackedImageFiles(directory)) {
        if (first == null || _compareUnpackedImageFiles(file, first) < 0) {
          first = file;
        }
      }
      return first == null ? null : await _checkFile(first, directoryStat.modified, previous);
    } on FileSystemException {
      // A missing or inaccessible directory can disappear between any of the
      // above operations. Keep paths and contents out of logs and telemetry.
      return null;
    }
  }

  Future<_ArchiveCover?> _checkFile(File file, DateTime directoryModified, _ArchiveCover? previous) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
      return null;
    }
    final FileStat stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size == 0) {
      return null;
    }

    final bool unchanged = previous != null &&
        file.path == previous.file.path &&
        stat.modified == previous.stat.modified &&
        stat.changed == previous.stat.changed &&
        stat.size == previous.stat.size;
    return (file: unchanged ? previous.file : File(file.path), stat: stat, directoryModified: directoryModified);
  }
}

typedef _ArchiveCover = ({File file, FileStat stat, DateTime directoryModified});

class _ArchiveCoverLookup {
  _ArchiveCoverLookup(this.directoryPath);

  final String directoryPath;
  late Future<File?> future;
  _ArchiveCover? cover;
  DateTime? refreshAt;
}
