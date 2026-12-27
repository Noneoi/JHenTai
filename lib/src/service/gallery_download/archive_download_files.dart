part of 'gallery_download_service.dart';

/// Local only. Keep failed ZIPs out of the downloader, including after a
/// restart. This key is not among the cloud configuration export keys.
class ArchiveUnpackState {
  static const _key = 'archivePendingUnpack';
  final _db = appDb;
  String? _value;

  ArchiveUnpackState([this._value]);

  bool get recorded => _value != null;

  // Loading a second window must not pause a peer's extraction. If the
  // user moves the root first, reconcile the row with the verified copy.
  (ArchiveDownloadedData, int)? _interrupted;
  void deferPause(ArchiveDownloadedData row, int paused) => _interrupted = (row, paused);

  static Future<Map<String, ArchiveUnpackState>> load() async {
    final db = appDb;
    final rows = await (db.select(db.localConfig)..where((row) => row.configKey.equals(_key))).get();
    if (!identical(db, appDb)) {
      throw const _GalleryBatchChanged();
    }
    return {for (final row in rows) row.subConfigKey: ArchiveUnpackState(row.value)};
  }

  Future<void> pause(ArchiveDownloadedData task, int status) async {
    if (!recorded || !identical(_db, appDb)) {
      return;
    }
    final pending = _db.select(_db.localConfig)
      ..where((row) => row.configKey.equals(_key) & row.subConfigKey.equals(task.gid.toString()) & row.value.equals(_value!));
    // A peer may already have completed or deleted the task during extraction.
    final updated = await (_db.update(_db.archiveDownloaded)..where((row) => ArchiveDao.matchesTask(row, task) & existsQuery(pending)))
        .write(ArchiveDownloadedCompanion(archiveStatusCode: Value(status)));
    if (updated == 1) {
      _interrupted = null;
    }
  }
}

/// Capture the exact siblings that belong to one archive before yielding.
/// A restored suffix is authoritative, but it must still be a single name.
class ArchiveDownloadFiles {
  static bool get changingRoot => galleryDownloadService._repair._pathChanges != 0;

  static const metadataName = 'ametadata';
  // Portable snapshots must not carry temporary download credentials.
  static Map<String, dynamic> metadata(ArchiveDownloadedData row) => row.toJson()
    ..['downloadPageUrl'] = null
    ..['downloadUrl'] = null;

  static String directoryName(ArchiveDownloadedData archive) => 'Archive - ${archive.gid} - ${archive.sanitizedTitle}';
  static String zipName(ArchiveDownloadedData archive) => 'ArchiveV2 - ${archive.gid} - ${archive.sanitizedTitle}.zip';

  final ArchiveDownloadedData archive;
  late final directory = path.join(_root, directoryName(archive));
  late final zip = path.join(_root, zipName(archive));
  String get partial => '$zip.jdtemp';

  final _db = appDb;
  final _downloads = galleryDownloadService;
  final _revision = galleryDownloadService.downloadPathRevision;
  final String _root;
  late final _DownloadIdentity _rootId;
  late final Map<String, _DownloadIdentity> _entries;
  final ArchiveUnpackState? _pending;
  String? _expected;
  String? _unpackVersion;

  static _DownloadIdentity _captureRoot(String root) {
    final normalized = path.normalize(root);
    if (!path.isAbsolute(root) || path.split(root).contains('..') || path.dirname(normalized) == normalized || FileUtil.hasLinkedParent(root)) {
      throw const _GalleryBatchChanged();
    }
    if (io.Platform.isMacOS) {
      _requireMountedDownloadVolume(normalized);
    }
    final id = _readDownloadEntry(normalized);
    if (id.type != io.FileSystemEntityType.directory) {
      throw const _GalleryBatchChanged();
    }
    return id;
  }

  ArchiveDownloadFiles(ArchiveDownloadedData archive, {ArchiveUnpackState? interrupted}) : this._(archive, pending: interrupted);

  ArchiveDownloadFiles._(this.archive, {ArchiveUnpackState? pending, _DownloadIdentity? rootId, String? root})
      : _pending = pending, _expected = pending?._value, _root = root ?? downloadSetting.downloadPath.value {
    final suffix = archive.sanitizedTitle;
    if ((pending != null && !identical(pending._db, _db)) || suffix == null || suffix.contains(RegExp(r'[/\\\x00]'))) {
      throw const _GalleryBatchChanged();
    }
    _rootId = rootId ?? _captureRoot(_root);
    _entries = {for (final name in [directory, zip, partial]) name: _readDownloadEntry(name)};
    for (final entry in _entries.entries) {
      final type = entry.key == directory ? io.FileSystemEntityType.directory : io.FileSystemEntityType.file;
      if (entry.value.type != io.FileSystemEntityType.notFound && entry.value.type != type) {
        throw const _GalleryBatchChanged();
      }
    }
    if (_expected != null) {
      final saved = jsonDecode(_expected!) as Map;
      if (saved['task'] != _task || saved['root'] != _root || saved['rootId'] != _entryId(_rootId) ||
          saved['directory'] != _entryId(_entries[directory]!) || saved['partial'] != _entryId(_entries[partial]!)) {
        throw const _GalleryBatchChanged();
      }
      // Explicit deletion may forget a missing ZIP, never its replacement.
      if (_entries[zip]!.type == io.FileSystemEntityType.file) {
        _unpackVersion = _zipVersion();
        if (_unpackVersion != saved['zip']) {
          throw const _GalleryBatchChanged();
        }
      }
    }
  }

  String get _task => jsonEncode([
        archive.gid, archive.token, archive.title, archive.galleryUrl, archive.insertTime, archive.isOriginal, archive.pageCount, archive.sanitizedTitle,
      ]);

  String _fileId(_RepairFileId id) => '${id.device}:${id.inode}:${id.bornSeconds}:${id.bornNanoseconds}';

  String _entryId(_DownloadIdentity entry) => entry.file == null ? entry.type.toString() : _fileId(entry.file!);

  String _zipVersion() => _fileVersion(zip);

  String _fileVersion(String name) {
    if (io.Platform.isMacOS) {
      final file = _repairPosix.fileAt(_Darwin.currentDirectory, name, regular: true);
      if (file == null) {
        throw const _GalleryBatchChanged();
      }
      return '${_fileId(file.id)}:${file.size}:${file.modifiedSeconds}:${file.modifiedNanoseconds}';
    }
    final stat = io.FileStat.statSync(name);
    return '${stat.size}:${stat.modified.microsecondsSinceEpoch}';
  }

  String _snapshot() => jsonEncode({
        'task': _task,
        'root': _root,
        'rootId': _entryId(_rootId),
        'directory': _entryId(_entries[directory]!),
        'partial': _entryId(_entries[partial]!),
        'zip': _unpackVersion,
      });

  Expression<bool> _matchesKey($LocalConfigTable row) =>
      row.configKey.equals(ArchiveUnpackState._key) & row.subConfigKey.equals(archive.gid.toString());

  Future<String?> _stored() async => (await (_db.select(_db.localConfig)..where(_matchesKey)).getSingleOrNull())?.value;

  // Always called under the queue writer. Another window may have finished
  // or replaced this attempt since confirmation, even for the same book.
  Future<void> _replaceSnapshot(String? next) async {
    if (await _stored() != _expected) {
      throw const _GalleryBatchChanged();
    }
    if (next == null) {
      if (_expected != null && await (_db.delete(_db.localConfig)..where(_matchesKey)).go() != 1) {
        throw const _GalleryBatchChanged();
      }
      return;
    }
    await _db.into(_db.localConfig).insertOnConflictUpdate(LocalConfigData(
      configKey: ArchiveUnpackState._key,
      subConfigKey: archive.gid.toString(),
      value: next,
      utime: DateTime.now().toString(),
    ));
    if (await _stored() != next) {
      throw const _GalleryBatchChanged();
    }
  }

  void _remember(String snapshot) {
    _expected = snapshot;
    _pending!._value = snapshot;
  }

  bool get canUnpack {
    try {
      return isCurrent &&
          _entries[zip]!.type == io.FileSystemEntityType.file &&
          _matchesDownloadEntry(zip, _entries[zip]!) &&
          (_unpackVersion == null || _unpackVersion == _zipVersion());
    } on _RepairDiskFailure {
      return false;
    } on io.FileSystemException {
      return false;
    }
  }

  bool _sameRoot() => _matchesDownloadEntry(path.normalize(_root), _rootId) && !FileUtil.hasLinkedParent(_root);

  bool get _ownsRoot =>
      identical(_db, appDb) &&
      identical(_downloads, galleryDownloadService) &&
      _root == downloadSetting.downloadPath.value &&
      _sameRoot();

  bool get isCurrent => !changingRoot && _revision == _downloads.downloadPathRevision && _ownsRoot;

  bool get _entriesCurrent => _entries.entries.every((e) => _matchesDownloadEntry(e.key, e.value));

  // JDownloader truncates .jdcopy before renaming it and treats an existing
  // ZIP as complete. Neither name is a safe input for a new transfer.
  bool get canTransfer => isCurrent && _outputFree && _matchesDownloadEntry(partial, _entries[partial]!);

  bool get _outputFree =>
      !hasZip &&
      io.FileSystemEntity.typeSync('$zip.jdcopy', followLinks: false) == io.FileSystemEntityType.notFound &&
      _matchesDownloadEntry(zip, _entries[zip]!);

  bool get canFinishTransfer => _ownsRoot && _outputFree;

  Future<bool> completeParts(int expected) async {
    final identity = _readDownloadEntry(partial);
    if (identity.type != io.FileSystemEntityType.file || (hasPartial && identity != _entries[partial])) {
      return false;
    }
    // The last progress callback runs before the downloader queues its
    // header write. Wait briefly for it, never restart an incomplete range.
    for (final delay in const [0, 2, 10, 50, 200]) {
      if (delay > 0) {
        await Future<void>.delayed(Duration(milliseconds: delay));
      }
      if (!canFinishTransfer || !_matchesDownloadEntry(partial, identity)) {
        return false;
      }
      if (_checkProgress(complete: expected)) {
        return true;
      }
    }
    return false;
  }

  bool get hasPartial => _entries[partial]!.type == io.FileSystemEntityType.file;
  bool get hasZip => _entries[zip]!.type == io.FileSystemEntityType.file;

  // The caller holds SQLite's queue writer. Never let a new row become
  // authority for a folder, partial or ZIP left at the same location.
  Future<bool> canRegister() async =>
      !hasZip &&
      !hasPartial &&
      _entries[directory]!.type == io.FileSystemEntityType.notFound &&
      await _hasCurrentDownloadRoot(_db, path.normalize(_root), allowUnset: true) &&
      await _stored() == null &&
      isCurrent && _entriesCurrent;

  ({String path, String? version}) get partialStamp => (path: partial, version: hasPartial ? _fileVersion(partial) : null);

  // JDownloader reads a 16 KiB metadata header and trusts its offsets. A
  // moved root or a renewed URL is normal. The archive name must still match.
  late final bool validProgress = !hasPartial || _checkProgress();

  bool _checkProgress({int? complete}) {
    const headerSize = 16 * 1024;
    try {
      final file = io.File(partial).openSync();
      try {
        final bytes = file.readSync(headerSize);
        final available = file.lengthSync() - headerSize;
        if (available < 0 || bytes.length != headerSize) {
          return false;
        }
        final length = bytes[0] + (bytes[1] << 8);
        if (length > headerSize - 2) {
          return false;
        }
        final data = jsonDecode(utf8.decode(bytes.sublist(2, 2 + length)));
        if (data case {'savePath': String saved, 'totalBytes': int total, 'chunks': String encoded, 'url': String url}) {
          if (path.basename(saved) != path.basename(zip) || total <= 0 || available > total || url.isEmpty) {
            return false;
          }
          if (complete != null && (total != complete || available != total)) {
            return false;
          }
          final chunks = jsonDecode(encoded);
          if (chunks is! List || chunks.isEmpty) {
            return false;
          }
          var offset = 0;
          for (final chunk in chunks) {
            if (chunk case {'size': int size, 'downloadedBytes': int progress}) {
              if (size < 0 || size > total - offset || progress < 0 || progress > size || (progress > 0 && progress > available - offset)) {
                return false;
              }
              if (complete != null && progress != size) {
                return false;
              }
              offset += size;
            } else {
              return false;
            }
          }
          return offset == total;
        }
        return false;
      } finally {
        file.closeSync();
      }
    } on Exception {
      return false;
    }
  }

  /// Claim the exact transfer under the same writer as a directory change.
  Future<void> updateTransfer(ArchiveDownloadedCompanion change, bool Function() current, {String? unlockAccount}) {
    return _downloads._waitBeforeChangingPath(_withCurrentRow(current, (row, _) async {
      if (!canTransfer ||
          await _stored() != null ||
          await ArchiveDao.updateTransferIfCurrent(_db, archive, change) != 1 ||
          await _currentRow() != row.copyWithCompanion(change) ||
          !current() || !canTransfer || !_entriesCurrent) {
        throw const _GalleryBatchChanged();
      }
      if (change.archiveStatusCode.present || change.parseSource.present) {
        await ArchiveDao.bindUnlock(_db, archive, unlockAccount);
        if (!current()) {
          throw const _GalleryBatchChanged();
        }
      }
    }));
  }

  Future<ArchiveDownloadedData?> _currentRow() =>
      (_db.select(_db.archiveDownloaded)..where((row) => ArchiveDao.matchesTask(row, archive))).getSingleOrNull();

  // An incomplete download may have no snapshot. Never replace or remove
  // a directory whose own metadata identifies another download.
  String? _readMetadata() {
    final file = io.File(path.join(directory, metadataName));
    final type = io.FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == io.FileSystemEntityType.notFound) {
      return null;
    }
    if (type != io.FileSystemEntityType.file) {
      throw const _GalleryBatchChanged();
    }
    final content = file.readAsStringSync();
    final data = jsonDecode(content) as Map;
    if (data['gid'] != archive.gid ||
        data['token'] != archive.token ||
        data['isOriginal'] != archive.isOriginal ||
        data['insertTime'] != archive.insertTime) {
      throw const _GalleryBatchChanged();
    }
    return content;
  }

  // Another window can replace the task after a group edit commits. Compare
  // against the latest row under the writer lock, even for unchanged files.
  Future<void> _withCurrentRow(
    bool Function() current,
    Future<void> Function(ArchiveDownloadedData, String?) action, {
    bool finishingCopy = false,
  }) {
    return _db.transaction(() async {
      await _reserveGalleryQueueWriter(_db);
      final row = await _currentRow();
      if (row == null ||
          !await _hasCurrentDownloadRoot(_db, path.normalize(_root), allowUnset: true) ||
          !current() ||
          !(isCurrent || (finishingCopy && changingRoot && _ownsRoot)) ||
          !_entriesCurrent) {
        throw const _GalleryBatchChanged();
      }
      await action(row, _readMetadata());
    });
  }

  Future<void> _commit(
    bool Function() current,
    Future<void> Function(ArchiveDownloadedData) write, {
    List<String> remove = const [],
    FutureOr<void> Function(ArchiveDownloadedData)? afterMove,
    ({io.Directory source, Map<String, String> files})? extracted,
    void Function()? committed,
  }) async {
    final staged = _DownloadRemovalStaging(_root, _sameRoot);
    final publication = extracted == null ? null : _ArchivePublication(staged);
    void restore() {
      publication?.restore();
      staged.restore(remove);
    }

    try {
      await _withCurrentRow(current, (row, _) async {
        await _replaceSnapshot(null);
        await write(row);
        if (!current() || !isCurrent || (_unpackVersion != null && _zipVersion() != _unpackVersion)) {
          throw const _GalleryBatchChanged();
        }
        try {
          for (final name in remove) {
            staged.move(name, _entries[name]!, file: name != directory);
          }
          if (afterMove != null) {
            await afterMove(row);
            if (extracted != null) {
              publication!.publish(extracted.source, directory);
              // A page can disappear after the preflight but before the
              // directory is enumerated. An old file of the same name is not
              // proof of publication. Keep the ZIP until the entire set lands.
              final folders = <String>{};
              for (final entry in extracted.files.entries) {
                final name = path.join(directory, entry.key);
                if (!publication.installed(directory, name) ||
                    (folders.add(path.dirname(name)) && FileUtil.hasLinkedParent(name)) ||
                    io.FileSystemEntity.typeSync(name, followLinks: false) != io.FileSystemEntityType.file ||
                    _fileVersion(name) != entry.value) {
                  throw const _GalleryBatchChanged();
                }
              }
            }
            if (!current() || !isCurrent || remove.any((p) => io.FileSystemEntity.typeSync(p, followLinks: false) != io.FileSystemEntityType.notFound)) {
              throw const _GalleryBatchChanged();
            }
          }
        } catch (_) {
          restore();
          rethrow;
        }
      });
    } catch (_) {
      await staged.restoreAfterRollback(_db, () async {
        if (await _currentRow() != null) {
          restore();
        }
      }, published: publication?.hasChanges ?? false);
      rethrow;
    }
    try {
      committed?.call();
    } finally {
      await staged.cleanup();
    }
  }

  Future<void> delete(bool Function() current, Future<void> Function() dispose, void Function() committed) => _downloads._waitBeforeChangingPath(_commit(
        current,
        (row) async {
          if (_pending != null && _expected == null && _entries[zip]!.type != io.FileSystemEntityType.notFound) {
            throw const _GalleryBatchChanged();
          }
          final gid = row.gid;
          final type = SuperResolutionType.archive.index;
          if (await ArchiveDao.deleteArchive(gid) != 1) {
            throw const _GalleryBatchChanged();
          }
          await SuperResolutionInfoDao.deleteSuperResolutionInfo(gid, type);
          final remaining = _db.select(_db.superResolutionInfo)..where((s) => s.gid.equals(gid) & s.type.equals(type));
          if (await remaining.getSingleOrNull() != null || (await ArchiveDao.selectArchivesByGid([gid])).isNotEmpty) {
            throw const _GalleryBatchChanged();
          }
        },
        remove: [directory, zip, partial],
        // JDownloader.dispose also unlinks its original .jdtemp name.
        // Keep that name reserved until the old worker has actually exited.
        afterMove: (_) => dispose(),
        committed: committed,
      ));

  // Record ownership of a newly created directory before a late ComicInfo
  // or group write can put anything there. If SQLite refuses the handoff,
  // only the still-empty directory created here may be withdrawn.
  Future<void> _createPendingDirectory(bool Function() current) async {
    io.Directory? created;
    _DownloadIdentity? identity;
    late String snapshot;
    try {
      await _withCurrentRow(current, (_, __) async {
        if (_expected == null || !canUnpack) {
          throw const _GalleryBatchChanged();
        }
        final temporary = io.Directory(_root).createTempSync('.jhentai-unpack-');
        created = temporary;
        identity = _readDownloadEntry(temporary.path);
        _ArchivePublication._moveToVacantName(temporary, directory);
        created = io.Directory(directory);
        identity = _entries[directory] = _readDownloadEntry(directory);
        snapshot = _snapshot();
        await _replaceSnapshot(snapshot);
        if (!current() || !canUnpack || !_entriesCurrent) {
          throw const _GalleryBatchChanged();
        }
      });
      _remember(snapshot);
    } catch (_) {
      final folder = created;
      if (folder != null && identity != null && _sameRoot() && _matchesDownloadEntry(folder.path, identity!)) {
        try {
          folder.deleteSync();
        } on io.FileSystemException catch (error, stack) {
          log.error('Could not remove empty archive directory ${folder.path}', error, stack);
        }
      }
      rethrow;
    }
  }

  Future<void> writeMetadata(bool Function() current, {String? comicInfo}) async {
    if (_pending != null && _entries[directory]!.type == io.FileSystemEntityType.notFound) {
      await _downloads._waitBeforeChangingPath(_createPendingDirectory(current));
    }
    await _downloads._waitBeforeChangingPath(_withCurrentRow(current, (row, existing) async {
      if (_pending != null && (!canUnpack || await _stored() != _expected)) {
        throw const _GalleryBatchChanged();
      }
      final content = comicInfo ?? jsonEncode(metadata(row));
      if (comicInfo == null && existing == content) {
        return;
      }
      final name = comicInfo == null ? metadataName : 'ComicInfo.xml';
      final album = _entries[directory]!.file;
      final staged = _StagedGalleryImage.open(_root, path.join(directory, name), existingAlbum: album == null ? null : (path: directory, file: album));
      try {
        await io.File(staged.downloadPath).writeAsString(content);
        if (!current() || !isCurrent || io.FileSystemEntity.typeSync(directory, followLinks: false) == io.FileSystemEntityType.link || !staged.publish()) {
          throw const _GalleryBatchChanged();
        }
      } finally {
        staged.discard();
      }
    }));
  }

  /// Prepare a small group of completed books without holding a SQLite
  /// writer. Nothing becomes visible until both the task and file versions
  /// have been checked again under the lock.
  static Future<void> writeGroupMetadata(
    Iterable<ArchiveDownloadedData> rows,
    bool Function(ArchiveDownloadedData) ready,
    Future<void> Function(ArchiveDownloadedData) writeOne,
  ) async {
    if (rows.isEmpty) {
      return;
    }
    final root = downloadSetting.downloadPath.value;
    _DownloadIdentity? rootId;
    for (final batch in rows.slices(8)) {
      if (root != downloadSetting.downloadPath.value ||
          (rootId != null && (!_matchesDownloadEntry(path.normalize(root), rootId) || FileUtil.hasLinkedParent(root)))) {
        return;
      }
      if (!io.Platform.isMacOS || batch.length == 1 || !batch.every(ready)) {
        for (final row in batch) {
          await writeOne(row);
        }
        continue;
      }
      try {
        await galleryDownloadService._waitBeforeChangingPath(_writeBatch(batch, rootId ??= _captureRoot(root), ready));
      } catch (error, stack) {
        log.error('Could not capture archive download directory', error, stack);
        return;
      }
    }
  }

  // Each entry is a new, private file. Keep all descriptors open in the
  // caller until this worker finishes. A failed write discards the whole
  // batch before the individual retry, so no partial output is published.
  static Future<void> _stageMetadata(Map<int, String> writes) => Isolate.run(() {
        for (final entry in writes.entries) {
          using((arena) {
            final bytes = utf8.encode(entry.value);
            final buffer = arena<ffi.Uint8>(bytes.length);
            buffer.asTypedList(bytes.length).setAll(0, bytes);
            _RepairCopyPublication._writeAll(entry.key, buffer, bytes.length, 0);
          });
        }
      });

  static Future<void> _writeBatch(List<ArchiveDownloadedData> rows, _DownloadIdentity rootId, bool Function(ArchiveDownloadedData) current) async {
    final db = appDb;
    final root = downloadSetting.downloadPath.value;
    final prepared = <ArchiveDownloadFiles, _StagedGalleryImage>{};
    final retry = <ArchiveDownloadFiles>{};
    try {
      final writes = <int, String>{};
      for (final row in rows) {
        if (!current(row)) {
          continue;
        }
        ArchiveDownloadFiles? files;
        try {
          files = ArchiveDownloadFiles._(row, rootId: rootId);
          final album = files._entries[files.directory]!.file;
          if (album == null) {
            // A missing directory can only be created under the writer lock.
            retry.add(files);
            continue;
          }
          final staged = _StagedGalleryImage.open(root, path.join(files.directory, metadataName), existingAlbum: (path: files.directory, file: album));
          prepared[files] = staged;
          final content = jsonEncode(metadata(row));
          if (files._readMetadata() != content) {
            writes[staged._fd!] = content;
          }
        } catch (error, stack) {
          prepared.remove(files)?.discard();
          log.error('Could not stage archive metadata ${row.gid}', error, stack);
        }
      }
      if (writes.isNotEmpty) {
        await _stageMetadata(writes);
      }

      if (prepared.isNotEmpty) {
        await db.transaction(() async {
          await _reserveGalleryQueueWriter(db);
          if (!identical(db, appDb) || !await _hasCurrentDownloadRoot(db, path.normalize(root), allowUnset: true)) {
            return;
          }
          final latest = await ArchiveDao.selectArchivesByGid(prepared.keys.map((files) => files.archive.gid), database: db);
          for (final entry in prepared.entries) {
            final files = entry.key;
            final row = files.archive;
            final staged = entry.value;
            try {
              if (!current(row) || !files.isCurrent || !files._entriesCurrent) {
                continue;
              }
              if (latest[row.gid] != row) {
                // A tag refresh or another edit won. Re-read the row and
                // write it individually after releasing this batch's lock.
                if (staged.destinationIsUnchanged && latest[row.gid] != null) {
                  retry.add(files);
                }
              } else if (staged.hasContents && !staged.publish()) {
                throw const _GalleryBatchChanged();
              }
            } catch (error, stack) {
              log.error('Could not publish archive metadata ${row.gid}', error, stack);
            }
          }
        });
      }
    } catch (error, stack) {
      log.error('Could not verify archive metadata batch', error, stack);
      retry.addAll(prepared.keys);
    } finally {
      for (final file in prepared.values) {
        file.discard();
      }
    }
    for (final files in retry) {
      try {
        await files.writeMetadata(() => current(files.archive));
      } catch (error, stack) {
        log.error('Could not update archive metadata ${files.archive.gid}', error, stack);
      }
    }
  }

  /// A path change waits for a worker already copying its last bytes. While
  /// the old root is still mounted, commit its ZIP identity together with
  /// the downloaded status. Only that worker can finish during the pause.
  Future<ArchiveUnpackState> finishCopy(ArchiveDownloadedData transfer, bool Function() current, int downloadedStatus) async {
    final pending = ArchiveUnpackState();
    final finished = ArchiveDownloadFiles(transfer, interrupted: pending);
    bool ownsCopy() => current() && _ownsRoot && finished._rootId == _rootId;
    if (!ownsCopy() || !finished.hasZip) {
      throw const _GalleryBatchChanged();
    }
    await finished._recordUnpack(ownsCopy, downloadedStatus: downloadedStatus);
    return pending;
  }

  Future<void> _recordUnpack(bool Function() current, {int? downloadedStatus}) async {
    if (_entries[zip]!.type == io.FileSystemEntityType.file) {
      _unpackVersion = _zipVersion();
    }
    final snapshot = _snapshot();
    await _downloads._waitBeforeChangingPath(_withCurrentRow(current, (row, _) async {
      await _replaceSnapshot(snapshot);
      if (downloadedStatus != null) {
        await ArchiveDao.clearUnlock(_db, row.gid);
        final change = ArchiveDownloadedCompanion(gid: Value(row.gid), archiveStatusCode: Value(downloadedStatus));
        if (await ArchiveDao.updateTransferIfCurrent(_db, archive, change) != 1 ||
            await _currentRow() != row.copyWithCompanion(change) ||
            !current() || !_entriesCurrent || _zipVersion() != _unpackVersion) {
          throw const _GalleryBatchChanged();
        }
      }
    }, finishingCopy: downloadedStatus != null));
    _remember(snapshot);
  }

  /// Extraction can take minutes. Keep it outside the writer transaction and
  /// out of the live directory until the download and root are checked again.
  Future<void> unpack(
    Future<bool> Function(String, String) extract,
    bool Function() current,
    int completedStatus,
  ) async {
    if (!current() || !isCurrent) {
      throw const _GalleryBatchChanged();
    }
    if (_expected == null) {
      await _recordUnpack(current);
    }
    if (!current() || !canUnpack) {
      throw const _GalleryBatchChanged();
    }
    final scratch = io.Directory(_root).createTempSync('.jhentai-unpack-');
    final identity = _readDownloadEntry(scratch.path);
    bool owned() => _sameRoot() && _matchesDownloadEntry(scratch.path, identity);
    try {
      final files = await extract(zip, scratch.path) && owned() ? await _checkedFiles(scratch) : null;
      if (files == null || !owned()) {
        throw const FormatException('Could not unpack ZIP');
      }
      await _downloads._waitBeforeChangingPath(_commit(
        current,
        (row) async {
          final changed = await ArchiveDao.updateArchive(
            ArchiveDownloadedCompanion(gid: Value(row.gid), archiveStatusCode: Value(completedStatus)),
            task: archive,
          );
          if (changed != 1) {
            throw const _GalleryBatchChanged();
          }
        },
        remove: downloadSetting.deleteArchiveFileAfterDownload.isTrue ? [zip] : const [],
        extracted: (source: scratch, files: files),
        afterMove: (row) {
          if (!owned() || !_matchesDownloadEntry(directory, _entries[directory]!)) {
            throw const _GalleryBatchChanged();
          }
          final metadata = io.File(path.join(scratch.path, metadataName));
          metadata.createSync(exclusive: true);
          metadata.writeAsStringSync(jsonEncode(ArchiveDownloadFiles.metadata(row.copyWith(archiveStatusCode: completedStatus))));
          files[metadataName] = _fileVersion(metadata.path);
        },
      ));
    } finally {
      if (owned()) {
        try {
          await _deleteStagedDownload(scratch);
        } on io.FileSystemException catch (error, stack) {
          log.error('Could not clean temporary archive at ${scratch.path}', error, stack);
        }
      }
    }
  }

  // The reader only lists direct image files. Reject links even when the
  // complete directory could otherwise be published with one rename.
  Future<Map<String, String>?> _checkedFiles(io.Directory scratch) async {
    var readable = false;
    final files = <String, String>{};
    await for (final entry in scratch.list(recursive: true, followLinks: false)) {
      if (entry is io.Directory) {
        continue;
      }
      if (entry is! io.File) {
        return null;
      }
      final relative = path.relative(entry.path, from: scratch.path);
      if (relative == metadataName || relative.contains('\uFFFD') || path.join(scratch.path, relative) != entry.path) {
        return null;
      }
      files[relative] = _fileVersion(entry.path);
      if (!readable && entry.parent.path == scratch.path && FileUtil.isImageExtension(entry.path) && entry.lengthSync() > 0) {
        readable = true;
      }
    }
    return readable ? files : null;
  }
}

/// A settings migration has two filesystem phases and one database commit.
/// Never derive ownership of a copied ZIP from its name or new inode alone.
class ArchivePathChange {
  final String _destination;
  final Map<ArchiveDownloadFiles, bool Function()> _tasks;
  final _db = appDb;
  final _root = downloadSetting.downloadPath.value;
  final _revision = galleryDownloadService.downloadPathRevision;
  final _versions = <ArchiveDownloadFiles, ({String? zip, String? partial})>{};
  final _updates = <ArchiveDownloadFiles, String>{};
  bool _verified = false;

  ArchivePathChange._(this._destination, this._tasks);

  static Future<ArchivePathChange> prepare(String newRoot, Map<ArchiveDownloadFiles, bool Function()> tasks) async {
    final change = ArchivePathChange._(newRoot, tasks);
    if (path.equals(change._root, newRoot) || path.isWithin(change._root, newRoot) || path.isWithin(newRoot, change._root)) {
      throw const _GalleryBatchChanged();
    }
    for (final source in tasks.keys) {
      final versions = change._versions[source] = change._readVersions(source);
      if (source._pending != null && (versions.zip == null || versions.zip != source._unpackVersion)) {
        throw const _GalleryBatchChanged();
      }
      source._readMetadata();
    }
    await change._checkQueue();
    return change;
  }

  ({String? zip, String? partial}) _readVersions(ArchiveDownloadFiles files) {
    if (!files._sameRoot() || !files._entriesCurrent) {
      throw const _GalleryBatchChanged();
    }
    String? version(String name) => files._entries[name]!.type == io.FileSystemEntityType.file ? files._fileVersion(name) : null;
    return (zip: version(files.zip), partial: version(files.partial));
  }

  void _checkFiles() {
    if (!ArchiveDownloadFiles.changingRoot ||
        !identical(appDb, _db) ||
        _root != downloadSetting.downloadPath.value ||
        _revision != galleryDownloadService.downloadPathRevision ||
        !_tasks.values.every((current) => current()) ||
        _versions.entries.any((entry) => _readVersions(entry.key) != entry.value)) {
      throw const _GalleryBatchChanged();
    }
  }

  Future<void> _checkQueue() async {
    final pending = await ArchiveUnpackState.load();
    if (!await _hasCurrentDownloadRoot(_db, path.normalize(_root), allowUnset: true)) {
      throw StateError('The stored download directory changed');
    }
    for (final source in _tasks.keys) {
      if (pending.remove(source.archive.gid.toString())?._value != source._expected || await source._currentRow() == null) {
        throw const _GalleryBatchChanged();
      }
    }
    if (pending.isNotEmpty) {
      throw const _GalleryBatchChanged();
    }
    _checkFiles();
  }

  /// Run after copying, outside SQLite's writer. Compare one file at a time
  /// in a worker isolate, then pin both versions through the settings write.
  Future<void> verifyCopies() async {
    _verified = false;
    _checkFiles();
    for (final source in _tasks.keys) {
      final copy = ArchiveDownloadFiles._(source.archive, root: _destination);
      final before = _versions[source]!;
      final after = _versions[copy] = _readVersions(copy);
      final aliasesSource = io.Platform.isMacOS &&
          (source._rootId == copy._rootId || (before.zip != null && before.zip == after.zip) || (before.partial != null && before.partial == after.partial));
      if (aliasesSource ||
          (before.zip == null) != (after.zip == null) ||
          (before.partial == null) != (after.partial == null) ||
          source._entries[source.directory]!.type != copy._entries[copy.directory]!.type ||
          source._readMetadata() != copy._readMetadata() ||
          (before.zip != null && !await _sameBytes(source.zip, copy.zip)) ||
          (before.partial != null && !await _sameBytes(source.partial, copy.partial))) {
        throw const _GalleryBatchChanged();
      }
      if (source._pending != null) {
        copy._unpackVersion = after.zip;
        _updates[source] = copy._snapshot();
      }
    }
    _checkFiles();
    _verified = true;
  }

  static Future<bool> _sameBytes(String original, String copy) => Isolate.run(() => _digest(original) == _digest(copy));

  static String _digest(String name) {
    if (io.Platform.isMacOS) {
      final fd = using((arena) => _repairPosix.open(name.toNativeUtf8(allocator: arena), _Darwin.openPage));
      if (fd < 0) {
        throw _repairPosix.failure('open archive transfer');
      }
      try {
        final file = _repairPosix.file(fd, regular: true);
        return _RepairCopyPublication._hash(fd, file.size);
      } finally {
        _repairPosix.close(fd);
      }
    }
    final file = io.File(name).openSync();
    try {
      return hashGalleryRepairPage(file.lengthSync(), 128 * 1024, (buffer, count, offset) {
        if (file.readIntoSync(buffer.asTypedList(count)) != count) {
          throw const _GalleryBatchChanged();
        }
      });
    } finally {
      file.closeSync();
    }
  }

  /// Call first inside the transaction that saves the new download root.
  Future<void> write(AppDb db) async {
    if (!_verified || !identical(_db, db)) {
      throw const _GalleryBatchChanged();
    }
    await _reserveGalleryQueueWriter(db);
    await _checkQueue();
    for (final entry in _updates.entries) {
      await entry.key._replaceSnapshot(entry.value);
      if (entry.key._pending?._interrupted case (final before, final paused)) {
        final change = ArchiveDownloadedCompanion(archiveStatusCode: Value(paused));
        if (await ArchiveDao.updateTransferIfCurrent(db, before, change) != 1 || (await entry.key._currentRow())?.archiveStatusCode != paused) {
          throw const _GalleryBatchChanged();
        }
      }
    }
    _checkFiles();
  }

  /// Update the live tasks only after the settings transaction commits.
  void publish() {
    for (final entry in _updates.entries) {
      entry.key._remember(entry.value);
      entry.key._pending!._interrupted = null;
    }
  }
}

/// New entries can be moved back into the extraction directory. Keep every
/// displaced original in the same protected staging area as the ZIP until
/// SQLite has committed, including when the user opted to keep the ZIP.
class _ArchivePublication {
  final _DownloadRemovalStaging staged;
  final _installed = <String, ({io.FileSystemEntity source, Object version})>{};
  final _parents = <String, _DownloadIdentity>{};
  final _displaced = <String>[];

  _ArchivePublication(this.staged);

  bool get hasChanges => _installed.isNotEmpty || _displaced.isNotEmpty;

  // A whole directory can be moved at once. Its children then have one
  // shared entry in the rollback journal.
  bool installed(String root, String name) {
    while (!_installed.containsKey(name)) {
      if (name == root || path.dirname(name) == name) {
        return false;
      }
      name = path.dirname(name);
    }
    return true;
  }

  Object _version(String name) {
    if (io.Platform.isMacOS) {
      return _repairPosix.fileAt(_Darwin.currentDirectory, name) ?? (throw const _GalleryBatchChanged());
    }
    final stat = io.FileStat.statSync(name);
    return (stat.type, stat.size, stat.modified);
  }

  void publish(io.FileSystemEntity source, String destination) {
    final existing = _readDownloadEntry(destination);
    if (source is io.Directory && existing.type == io.FileSystemEntityType.directory) {
      _parents[destination] = existing;
      io.File? metadata;
      for (final entry in source.listSync(followLinks: false)) {
        final name = path.basename(entry.path);
        if (entry is io.File && name == ArchiveDownloadFiles.metadataName) {
          metadata = entry;
        } else {
          publish(entry, path.join(destination, name));
        }
      }
      if (metadata != null) {
        publish(metadata, path.join(destination, ArchiveDownloadFiles.metadataName));
      }
      return;
    }
    if (source is io.Link || !staged.rootIsCurrent() || !_parentCurrent(destination)) {
      throw const _GalleryBatchChanged();
    }
    if (existing.type != io.FileSystemEntityType.notFound) {
      if (source is! io.File || existing.type != io.FileSystemEntityType.file ||
          (!FileUtil.isImageExtension(destination) && path.basename(destination) != ArchiveDownloadFiles.metadataName)) {
        throw const _GalleryBatchChanged();
      }
      _displaced.add(destination);
      staged.move(destination, existing, file: true, stagingName: 'original-${_displaced.length}');
    }
    final version = _version(source.path);
    _moveToVacantName(source, destination);
    _installed[destination] = (source: source, version: version);
  }

  static void _moveToVacantName(io.FileSystemEntity entry, String name) {
    if (io.Platform.isMacOS) {
      final result = using((arena) => _repairPosix.renameAt(
            _Darwin.currentDirectory, entry.path.toNativeUtf8(allocator: arena),
            _Darwin.currentDirectory, name.toNativeUtf8(allocator: arena), _Darwin.renameExclusive,
          ));
      if (result == 0) {
        return;
      }
      if (_repairPosix.errno != _Darwin.notSupported && _repairPosix.errno != _Darwin.operationNotSupported) {
        throw _repairPosix.failure('move archive entry');
      }
    }
    if (io.FileSystemEntity.typeSync(name, followLinks: false) != io.FileSystemEntityType.notFound) {
      throw const _GalleryBatchChanged();
    }
    entry.renameSync(name);
  }

  bool _parentCurrent(String name) {
    final parent = path.dirname(name);
    final expected = _parents[parent];
    return !FileUtil.hasLinkedParent(name) && (expected == null || _matchesDownloadEntry(parent, expected));
  }

  void restore() {
    for (final name in _installed.keys.toList().reversed) {
      final move = _installed[name]!;
      try {
        if (!staged.rootIsCurrent() || !_parentCurrent(name) || FileUtil.hasLinkedParent(move.source.path) ||
            _version(name) != move.version) {
          throw io.FileSystemException('Archive publication changed', name);
        }
        final io.FileSystemEntity output = move.source is io.File ? io.File(name) : io.Directory(name);
        _moveToVacantName(output, move.source.path);
        _installed.remove(name);
      } catch (error, stack) {
        log.error('Could not withdraw archive entry at $name', error, stack);
      }
    }
    staged.restore(_displaced.reversed.where(_parentCurrent));
    _displaced.clear();
  }
}
