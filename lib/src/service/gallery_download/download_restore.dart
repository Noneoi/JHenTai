part of 'gallery_download_service.dart';

/// One direct child of the selected download root. The directory supplies
/// the queue key, so metadata is only read after earlier work for that key.
class DownloadRestoreFile {
  final int gid;
  final String _root;
  final io.File _file;
  final bool Function() _canContinue;
  late final Object _version;

  DownloadRestoreFile._(this.gid, this._root, this._file, this._canContinue);

  String get directory => _file.parent.path;

  static Future<int> scan({
    required String metadataName,
    required Future<bool> Function(DownloadRestoreFile) restore,
    required bool Function() canContinue,
    String prefix = '',
  }) async {
    final root = downloadSetting.downloadPath.value;
    final pattern = RegExp('^${RegExp.escape(prefix)}([1-9][0-9]*) - ');
    int count = 0;
    try {
      if (!path.isAbsolute(root) || io.FileSystemEntity.typeSync(root, followLinks: false) != io.FileSystemEntityType.directory) {
        return 0;
      }
      await for (final entry in io.Directory(root).list(followLinks: false)) {
        if (!canContinue() || downloadSetting.downloadPath.value != root) {
          break;
        }
        if (entry is! io.Directory) {
          continue;
        }
        final match = pattern.firstMatch(path.basename(entry.path));
        final gid = match == null ? null : int.tryParse(match.group(1)!);
        if (gid == null) {
          continue;
        }
        try {
          final file = io.File(path.join(entry.path, metadataName));
          if (await restore(DownloadRestoreFile._(gid, root, file, canContinue))) {
            count++;
          }
        } catch (error, stack) {
          log.error('Restore failed for ${entry.path}', error, stack);
        }
      }
    } on io.FileSystemException catch (error, stack) {
      log.error('Could not list download directory: $root', error, stack);
    }
    return count;
  }

  Object? _fileVersion() {
    if (!_canContinue() ||
        _root != downloadSetting.downloadPath.value ||
        io.FileSystemEntity.typeSync(_root, followLinks: false) != io.FileSystemEntityType.directory ||
        io.FileSystemEntity.typeSync(directory, followLinks: false) != io.FileSystemEntityType.directory ||
        io.FileSystemEntity.typeSync(_file.path, followLinks: false) != io.FileSystemEntityType.file) {
      return null;
    }
    if (io.Platform.isMacOS) {
      return _repairPosix.fileAt(_Darwin.currentDirectory, _file.path, regular: true);
    }
    final stat = _file.statSync();
    return (stat.size, stat.modified, stat.changed);
  }

  Map<String, dynamic>? read() {
    final version = _fileVersion();
    if (version == null) {
      return null;
    }
    _version = version;
    return jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
  }

  bool get isCurrent => _fileVersion() == _version;

  /// Recheck the snapshot after waiting for the SQLite writer and before
  /// commit. A changed source after the first write must cause a rollback.
  Future<T?> transaction<T>(Future<T?> Function(AppDb) restore) {
    final db = appDb;
    return _retryGalleryQueueWrite(() => db.transaction(() async {
      await _reserveGalleryQueueWriter(db);
      if (!await _hasCurrentDownloadRoot(db, path.normalize(_root), allowUnset: true) || !isCurrent) {
        return null;
      }
      final result = await restore(db);
      if (result != null && !isCurrent) {
        throw const _RepairDiskFailure('restore source changed');
      }
      return result;
    }));
  }

  /// Upgrade only the original snapshot, after the task has committed. A
  /// failed metadata write leaves the original bytes and database intact.
  Future<void> writeBack(Map<String, dynamic> data, Future<bool> Function() taskIsCurrent) async {
    final db = appDb;
    try {
      await db.transaction(() async {
        await _reserveGalleryQueueWriter(db);
        if (!await _hasCurrentDownloadRoot(db, path.normalize(_root), allowUnset: true) || !await taskIsCurrent() || !isCurrent) {
          return;
        }
        final staged = _StagedGalleryImage.open(_root, _file.path);
        try {
          await io.File(staged.downloadPath).writeAsString(jsonEncode(data));
          if (isCurrent && !staged.publish()) {
            throw const _RepairDiskFailure('publish restore metadata');
          }
        } finally {
          staged.discard();
        }
      });
    } catch (error, stack) {
      log.error('Could not update restore metadata, gid: $gid', error, stack);
    }
  }
}
