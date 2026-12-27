part of 'gallery_download_service.dart';

/// Binds both progress edits and filesystem operations to the download that
/// supplied the images. Capture a fresh target on an explicit retry.
class SuperResolutionFiles {
  final int gid;
  final GalleryDownloadInfo? _gallery;
  final ArchiveDownloadedData? _archive;
  final _db = appDb;
  final _downloads = galleryDownloadService;
  final _root = downloadSetting.downloadPath.value;
  final _revision = galleryDownloadService.downloadPathRevision;

  ArchiveDownloadFiles? _files;
  GalleryBatchDiskScope? _scope;
  _DownloadIdentity? _directory;
  Object? _checkedMetadata;

  // Bind both directories before the first asynchronous read or queue wait.
  SuperResolutionFiles(this.gid, this._gallery, this._archive) {
    try {
      if (_gallery case final gallery?) {
        _scope = GalleryBatchDiskScope.capture(_root, _revision, [GalleryBatchTarget(gallery)]);
      } else if (_archive case final archive?) {
        _files = ArchiveDownloadFiles(archive);
      }
      if (!FileUtil.hasLinkedParent(_output)) {
        _directory = _readDownloadEntry(_output);
      }
    } catch (error, stack) {
      log.error('Could not verify super-resolution directories: $gid', error, stack);
    }
  }

  late final _album = _files?.directory ?? _scope?._directories[gid]?.path ?? (throw const _GalleryBatchChanged());
  late final _output = path.join(_album, SuperResolutionService.imageDirName);

  bool get current =>
      _directory != null &&
      identical(_db, appDb) &&
      _downloads._repair._pathChanges == 0 &&
      _revision == _downloads.downloadPathRevision &&
      _root == downloadSetting.downloadPath.value &&
      (_gallery == null || identical(_downloads.galleryDownloadInfos[gid], _gallery));

  bool _sameAlbum() =>
      !FileUtil.hasLinkedParent(_output) &&
      (_files == null ? _scope!._isCurrent : _files!._sameRoot() && _matchesDownloadEntry(_album, _files!._entries[_album]!));

  void _checkAlbum() {
    final suffix = _archive?.sanitizedTitle ?? _gallery?.sanitizedTitle;
    if (!current ||
        suffix == null ||
        suffix.contains(RegExp(r'[/\\\x00]')) ||
        !path.isAbsolute(_root) ||
        path.dirname(path.normalize(_root)) == path.normalize(_root) ||
        path.split(_root).contains('..') ||
        io.FileSystemEntity.typeSync(_album, followLinks: false) != io.FileSystemEntityType.directory ||
        !_sameAlbum()) {
      throw const _GalleryBatchChanged();
    }
  }

  void _checkMetadata() {
    final name = _files == null ? GalleryDownloadService.metadataFileName : ArchiveDownloadFiles.metadataName;
    final metadata = io.File(path.join(_album, name));
    final version = _resolutionVersion(metadata.path);
    if (version == _checkedMetadata) {
      return;
    }
    if (_files != null) {
      _files!._readMetadata();
    } else if (version != null) {
      final saved = jsonDecode(metadata.readAsStringSync())['gallery'] as Map;
      if (saved['gid'] != gid || saved['token'] != _gallery!.token || (saved['insertTime'] != null && saved['insertTime'] != _gallery!.insertTime)) {
        throw const _GalleryBatchChanged();
      }
    }
    _checkedMetadata = version;
  }

  Future<bool> _ownsSource(SuperResolutionInfoData row) async {
    if (row.gid != gid || !await _hasCurrentDownloadRoot(_db, path.normalize(_root), allowUnset: true)) {
      return false;
    }
    if (_archive case final archive?) {
      return row.type == SuperResolutionType.archive.index &&
          archive.gid == gid &&
          await (_db.select(_db.archiveDownloaded)..where((a) => ArchiveDao.matchesTask(a, archive))).getSingleOrNull() != null;
    }
    final entry = (await GalleryDao.selectQueueEntries(_db, gids: [gid])).singleOrNull;
    return row.type == SuperResolutionType.gallery.index &&
        entry != null &&
        entry.taskId == _gallery?.taskId &&
        entry.gallery.sanitizedTitle == _gallery?.sanitizedTitle &&
        entry.gallery.token == _gallery?.token;
  }

  // Only the short publication step waits for SQLite. No model process or
  // image decoding can hold up a pause, a root change or a whole-book delete.
  Future<void> save(SuperResolutionInfoData? expected, SuperResolutionInfoData row, bool Function() current, {SuperResolutionPage? page}) =>
      _downloads._waitBeforeChangingPath(_save(expected, row, current, page));

  Future<void> _save(SuperResolutionInfoData? expected, SuperResolutionInfoData row, bool Function() current, SuperResolutionPage? page) async {
    try {
      await _db.transaction(() async {
        final saved = expected == null ? await SuperResolutionInfoDao.insertResult(_db, row) : await SuperResolutionInfoDao.updateResult(_db, expected, row);
        if (!saved || !await _ownsSource(row)) {
          throw const _GalleryBatchChanged();
        }
        if (page?._expected case final source?) {
          final image = _db.select(_db.image)..where((i) => i.gid.equals(gid) & i.serialNo.equals(source.serialNo));
          if (await image.getSingleOrNull() != source) {
            throw const _GalleryBatchChanged();
          }
        }
        if (!this.current || !current() || (page == null && !_sameAlbum())) {
          throw const _GalleryBatchChanged();
        }
        page?._publish();
      });
    } catch (_) {
      page?._rollback();
      rethrow;
    }
  }

  // Derive names from this task's actual source pages. Other PNGs, GIFs,
  // sidecars and nested works must not inherit its deletion.
  Future<Set<String>> _outputNames() async {
    final gallery = _gallery;
    if (gallery == null) {
      return {
        for (final file in io.Directory(_album).listSync(followLinks: false).whereType<io.File>())
          if (FileUtil.isImageExtension(file.path)) SuperResolutionService.imageOutputName(file.path),
      };
    }
    final image = _db.image;
    final pages = _db.selectOnly(image)
      ..addColumns([image.serialNo, image.path])
      ..where(image.gid.equals(gid) & image.serialNo.isBetweenValues(0, gallery.pageCount - 1));
    final relativeAlbum = path.relative(_album, from: pathService.getVisibleDir().path);
    final names = <String>{};
    for (final (i, row) in (await pages.get()).indexed) {
      if (i > 0 && i % 128 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final source = row.read(image.path)!;
      final parent = path.dirname(source);
      // Avoid resolving the same album twice per page. Older stores may
      // contain absolute or unnormalized paths, so retain the full fallback.
      if (parent != relativeAlbum && parent != _album) {
        final resolved = DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(source);
        if (!path.equals(path.dirname(path.normalize(resolved)), _album)) {
          continue;
        }
      }
      final name = SuperResolutionService.imageOutputName(source);
      final serial = row.read(image.serialNo);
      if (name == '$serial.png' || name == '$serial.gif') {
        names.add(name);
      }
    }
    return names;
  }

  Future<void> delete(
    SuperResolutionInfoData result, {
    required bool Function() current,
    required void Function() committed,
  }) {
    _checkAlbum();
    final output = _output;
    final identity = _directory!;
    final staging = _DownloadRemovalStaging(_root, _sameAlbum);
    final original = _resolutionVersion(output);

    Future<void> remove() async {
      final pages = <String, Object>{};
      try {
        await _db.transaction(() async {
          await SuperResolutionInfoDao.deleteResult(_db, result);
          if (!await _ownsSource(result)) {
            throw const _GalleryBatchChanged();
          }
          final names = identity.type == io.FileSystemEntityType.directory ? await _outputNames() : const <String>{};
          _checkAlbum();
          if (!current() || _resolutionVersion(output) != original) {
            throw const _GalleryBatchChanged();
          }
          _checkMetadata();
          try {
            staging.move(output, identity);
            final directory = staging._moves[output]?.staged as io.Directory?;
            if (directory != null) {
              final version = _resolutionVersion(directory.path);
              for (final entry in directory.listSync(followLinks: false)) {
                final name = path.basename(entry.path);
                if (entry is! io.File || !names.contains(name) || name.contains('\uFFFD') || path.join(directory.path, name) != entry.path) {
                  throw const _GalleryBatchChanged();
                }
                pages[name] = io.Platform.isMacOS ? DarwinFile.stamp(entry.path) : _resolutionVersion(entry.path) ?? (throw const _GalleryBatchChanged());
                if (pages.length % 128 == 0) {
                  await Future<void>.delayed(Duration.zero);
                }
              }
              if (!current() || !_sameAlbum() || _resolutionVersion(directory.path) != version) {
                throw const _GalleryBatchChanged();
              }
            }
          } catch (_) {
            staging.restore([output]);
            rethrow;
          }
        });
      } catch (_) {
        await staging.restoreAfterRollback(_db, () async {
          if (await _ownsSource(result) && await SuperResolutionInfoDao.result(_db, gid, result.type) == result) {
            staging.restore([output]);
          }
        });
        rethrow;
      }
      committed();
      // Never recurse into a directory added during or after COMMIT. Only the
      // inspected files and the empty staged directory may be unlinked.
      final move = staging._moves.remove(output);
      if (move != null) {
        try {
          void checkDirectory() {
            if (!_sameAlbum() ||
                !_matchesDownloadEntry(staging._temporary!.path, staging._temporaryIdentity!) ||
                !_matchesDownloadEntry(move.staged.path, move.identity)) {
              throw const _GalleryBatchChanged();
            }
          }

          checkDirectory();
          final folder = move.staged.path;
          final id = move.identity.file;
          final pinned = id == null ? null : _RepairDirectory.open(folder, expected: (path: folder, file: id));
          try {
            for (final (i, entry) in pages.entries.indexed) {
              if (i > 0 && i % 32 == 0) {
                await Future<void>.delayed(Duration.zero);
                checkDirectory();
              }
              if (pinned != null) {
                if (DarwinFile.stamp(entry.key, fd: pinned._fd) != entry.value) {
                  throw const _GalleryBatchChanged();
                }
                DarwinFile.unlink(pinned._fd, entry.key);
              } else {
                final file = path.join(folder, entry.key);
                if (_resolutionVersion(file) != entry.value) {
                  throw const _GalleryBatchChanged();
                }
                io.File(file).deleteSync();
              }
            }
          } finally {
            pinned?.close();
          }
          checkDirectory();
          move.staged.deleteSync();
        } catch (error, stack) {
          log.error('Progress deleted, remaining files kept at ${move.staged.path}', error, stack);
          rethrow;
        }
      }
      await staging.cleanup();
      if (staging._temporary?.existsSync() == true) {
        throw io.FileSystemException('Could not clean staged super-resolution files', staging._temporary!.path);
      }
    }

    return _downloads._waitBeforeChangingPath(remove());
  }
}

// On macOS this includes the device, inode, birth time, size and nanosecond
// modification time. Check links separately on all platforms.
Object? _resolutionVersion(String name) {
  final type = io.FileSystemEntity.typeSync(name, followLinks: false);
  if (type == io.FileSystemEntityType.notFound) {
    return null;
  }
  if (type != io.FileSystemEntityType.file && type != io.FileSystemEntityType.directory) {
    throw const _GalleryBatchChanged();
  }
  if (io.Platform.isMacOS) {
    return _repairPosix.fileAt(_Darwin.currentDirectory, name);
  }
  final stat = io.FileStat.statSync(name);
  return (stat.type, stat.changed, stat.modified, stat.size);
}

class SuperResolutionPage {
  final SuperResolutionFiles files;
  final int index;
  final ImageData? _expected;
  final String input;
  final String destination;
  late final Object _source;
  late final Object? _previous;
  late _DownloadIdentity _directory;
  _StagedGalleryImage? _staged;
  _RepairRenamePublication? _published;
  Object? _validated;

  SuperResolutionPage(this.files, this.index, GalleryImage image)
      : _expected = files._gallery?._rowForImage(index, image),
        input = path.normalize(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(image.path!)),
        destination = path.normalize(superResolutionService.computeImageOutputAbsolutePath(image.path!)) {
    files._checkAlbum();
    if ((_expected != null && path.basenameWithoutExtension(input) != index.toString()) ||
        !path.equals(path.dirname(input), files._album) ||
        !path.equals(path.dirname(destination), files._output) ||
        io.FileSystemEntity.typeSync(input, followLinks: false) != io.FileSystemEntityType.file) {
      throw const _GalleryBatchChanged();
    }
    _source = _resolutionVersion(input) ?? (throw const _GalleryBatchChanged());
    _directory = files._directory!;
    if ((_directory.type != io.FileSystemEntityType.directory && _directory.type != io.FileSystemEntityType.notFound) ||
        !_matchesDownloadEntry(files._output, _directory)) {
      throw const _GalleryBatchChanged();
    }
    _previous = _resolutionVersion(destination);
  }

  void _check() {
    files._checkAlbum();
    if (!_matchesDownloadEntry(files._output, _directory) || _resolutionVersion(input) != _source || _resolutionVersion(destination) != _previous) {
      throw const _GalleryBatchChanged();
    }
  }

  Future<bool> prepare(bool Function() current, {Future<bool> Function(String path)? generate, String? copyFrom}) async {
    if (!current()) {
      return false;
    }
    if (generate == null) {
      return _copy(copyFrom ?? input, current, decode: false);
    }
    _check();
    files._checkMetadata();
    // The child can outlive its handle (and even this service). Never give it
    // a path or descriptor that can subsequently name a published image.
    final scratch = pathService.tempDir.createTempSync('jhentai-upscale-');
    final directory = _readDownloadEntry(scratch.path);
    final png = io.File(path.join(scratch.path, 'result.png'))..createSync(exclusive: true);
    final reserved = _readDownloadEntry(png.path);
    bool owned() => _matchesDownloadEntry(scratch.path, directory) && _matchesDownloadEntry(png.path, reserved);
    try {
      if (!await generate(png.path) || !current() || !owned()) {
        return false;
      }
      return await _copy(png.path, current, decode: true);
    } finally {
      if (owned()) {
        png.deleteSync();
        scratch.deleteSync();
      }
    }
  }

  Future<bool> _copy(String source, bool Function() current, {required bool decode}) async {
    _check();
    final sourceVersion = _resolutionVersion(source);
    if (sourceVersion == null || !current() || FileUtil.hasLinkedParent(source)) {
      return false;
    }
    if (_directory.type == io.FileSystemEntityType.notFound) {
      io.Directory(files._output).createSync();
      _directory = files._directory = _readDownloadEntry(files._output);
    }
    if (_directory.type != io.FileSystemEntityType.directory) {
      return false;
    }
    final id = _directory.file;
    final staged = _staged = _StagedGalleryImage.open(files._root, destination, existingAlbum: id == null ? null : (path: files._output, file: id));
    await staged.copyFrom(io.File(source));
    if (!current() || _resolutionVersion(source) != sourceVersion || !staged.hasContents) {
      return false;
    }
    _validated = _stageVersion(staged);
    return _validated != null && (!decode || await staged.hasReadableFrame(current));
  }

  Object? _stageVersion(_StagedGalleryImage staged) => staged._album == null ? _resolutionVersion(staged.downloadPath) : staged._ownedEntry(staged._album!);

  void _publish() {
    final staged = _staged!;
    _check();
    files._checkMetadata();
    if (!staged.destinationIsUnchanged || _validated != _stageVersion(staged)) {
      throw const _GalleryBatchChanged();
    }
    final directory = staged._album;
    if (directory == null) {
      staged.backUpMetadata();
      if (!staged.publish()) {
        throw const _GalleryBatchChanged();
      }
      return;
    }

    final name = path.basename(destination);
    final incoming = _validated as _RepairFile;
    if (staged._previous == null) {
      if (!staged.publish()) {
        throw const _GalleryBatchChanged();
      }
      _published = _RepairRenamePublication(directory, staged._name, name, incoming, false);
    } else {
      // Exchange instead of overwriting so we can check what was actually
      // displaced and restore it even if SQLite fails at COMMIT.
      final error = directory._rename(staged._name, name, _Darwin.renameSwap);
      if (error != 0) {
        throw _RepairDiskFailure('exchange super-resolution page', errno: error);
      }
      final publication = _RepairRenamePublication(directory, staged._name, name, incoming, true);
      try {
        if (directory._page(staged._name) != staged._previous) {
          throw const _GalleryBatchChanged();
        }
      } catch (_) {
        publication.rollback();
        rethrow;
      }
      _published = publication;
    }
  }

  void _rollback() {
    final publication = _published;
    _published = null;
    if (publication != null) {
      final staged = _staged!;
      try {
        if (staged._previous != null && publication.directory._page(staged._name) != staged._previous) {
          throw const _GalleryBatchChanged();
        }
        publication.rollback();
      } catch (error, stack) {
        log.error('Could not roll back $destination. Check ${path.join(publication.directory.id.path, staged._name)}', error, stack);
        rethrow;
      }
    } else if (_staged?._album == null) {
      _staged?.rollBackMetadata();
    }
  }

  void discard() {
    final staged = _staged;
    if (staged == null) {
      return;
    }
    try {
      if (_published != null && staged._previous != null) {
        staged._album!.discardStage((name: staged._name, file: staged._previous!));
      }
    } finally {
      staged.discard();
    }
  }
}
