part of 'gallery_download_service.dart';

/// The writer and the final rename use the same album on macOS. Keep both
/// descriptors open so a late response cannot follow a reused directory name.
class _StagedGalleryImage {
  static final String _session = const Uuid().v4();
  static int _sequence = 0;

  final String root;
  final String destination;
  final io.File _file;
  final _RepairDirectory? _album;
  final int? _fd;
  final _RepairFile? _previous;
  final String _name;
  bool _published = false;
  _RepairStage? _metadataBackup;
  io.File? _portableMetadataBackup;
  io.FileStat? _portableMetadataWritten;

  _StagedGalleryImage._(this.root, this.destination, this._name, this._file, this._album, this._fd, this._previous);

  static _StagedGalleryImage open(String root, String destination, {_RepairDirectoryId? existingAlbum}) {
    final name = '${FileUtil.galleryDownloadStagingPrefix}$_session-${_sequence++}.part';
    if (!io.Platform.isMacOS) {
      final file = io.File(path.join(root, name))..createSync(exclusive: true);
      return _StagedGalleryImage._(root, destination, name, file, null, null, null);
    }

    _requireMountedDownloadVolume(root);
    // A speculative write must not recreate a directory deleted by a peer.
    final album = existingAlbum == null ? _openAlbum(path.dirname(destination)) : _RepairDirectory.open(path.dirname(destination), expected: existingAlbum);
    var fd = -1;
    try {
      final previous = _repairPosix.fileAt(album._fd, path.basename(destination), regular: true);
      fd = using<int>((arena) => _repairPosix.createAt(album._fd, name.toNativeUtf8(allocator: arena), _Darwin.createReadWritePage, 0x1b6));
      if (fd < 0) {
        throw _repairPosix.failure('create temporary gallery image');
      }
      // Dio opens a duplicate of our reserved descriptor and can keep its
      // existing asynchronous writer. No pathname under the album is reopened.
      return _StagedGalleryImage._(root, destination, name, io.File('/dev/fd/$fd'), album, fd, previous);
    } catch (_) {
      if (fd >= 0) {
        _repairPosix.close(fd);
      }
      album.close();
      rethrow;
    }
  }

  static _RepairDirectory _openAlbum(String album) {
    try {
      return _RepairDirectory.open(album, followLinks: true);
    } on _RepairDiskFailure catch (error) {
      if (error.errno != _Darwin.noEntry) {
        rethrow;
      }
      io.Directory(album).createSync(recursive: true);
      return _RepairDirectory.open(album, followLinks: true);
    }
  }

  String get downloadPath => _file.path;

  bool get hasContents {
    final fd = _fd;
    if (fd == null) {
      final stat = _file.statSync();
      return stat.type == io.FileSystemEntityType.file && stat.size > 0;
    }
    try {
      return _repairPosix.file(fd, regular: true).size > 0;
    } on _RepairDiskFailure catch (error) {
      if (error.unavailable) {
        return false;
      }
      rethrow;
    }
  }

  bool get isInCurrentAlbum {
    final album = _album;
    try {
      return root == downloadSetting.downloadPath.value &&
          (album == null || _repairPosix.fileAt(_Darwin.currentDirectory, album.id.path, followLinks: true)?.id == album.id.file);
    } on _RepairDiskFailure catch (error) {
      if (error.unavailable) {
        return false;
      }
      rethrow;
    }
  }

  bool get destinationIsUnchanged {
    final album = _album;
    try {
      return album == null || _repairPosix.fileAt(album._fd, path.basename(destination)) == _previous;
    } on _RepairDiskFailure catch (error) {
      if (error.unavailable) {
        return false;
      }
      rethrow;
    }
  }

  void reset() {
    final fd = _fd;
    if (fd != null && (_repairPosix.truncate(fd, 0) != 0 || _repairPosix.seek(fd, 0, 0) < 0)) {
      throw _repairPosix.failure('reset temporary gallery image');
    }
  }

  void _rewind() {
    final fd = _fd;
    if (fd != null && _repairPosix.seek(fd, 0, 0) < 0) {
      throw _repairPosix.failure('rewind temporary gallery image');
    }
  }

  String readAsString() {
    _rewind();
    return _file.readAsStringSync();
  }

  /// Decode just the first frame from the exact file to be published.
  Future<bool> hasReadableFrame(bool Function() isCurrent) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      _rewind();
      buffer = await ui.ImmutableBuffer.fromFilePath(_file.path);
      if (!isCurrent()) {
        return false;
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (!isCurrent()) {
        return false;
      }
      const maxSide = 64;
      final width = descriptor.width;
      final height = descriptor.height;
      if (width <= 0 || height <= 0) {
        return false;
      }
      final longestSide = math.max(width, height);
      final scaleTo = math.min(longestSide, maxSide);
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, width * scaleTo ~/ longestSide),
        targetHeight: math.max(1, height * scaleTo ~/ longestSide),
      );
      if (!isCurrent()) {
        return false;
      }
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      return isCurrent();
    } on Exception {
      return false;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<void> copyFrom(io.File source) async {
    final fd = _fd;
    if (fd == null) {
      await source.copy(_file.path);
    } else {
      await _copyDownloadImage(source.path, fd);
    }
  }

  _RepairFile? _ownedEntry(_RepairDirectory album) {
    final entry = _repairPosix.fileAt(album._fd, _name);
    if (entry == null) {
      return null;
    }
    // exFAT can assign a different inode when the first bytes are written.
    // Compare the current entry against the still-open descriptor.
    final candidate = _repairPosix.file(_fd!, regular: true);
    return entry.id == candidate.id ? candidate : null;
  }

  bool publish() {
    final album = _album;
    if (album == null) {
      if (!hasContents) {
        return false;
      }
      io.File(destination).parent.createSync(recursive: true);
      _file.renameSync(destination);
    } else {
      final name = path.basename(destination);
      try {
        if (!isInCurrentAlbum || (_ownedEntry(album)?.size ?? 0) == 0 || _repairPosix.fileAt(album._fd, name) != _previous) {
          return false;
        }
        // An exclusive rename also covers a new page appearing between the
        // check and rename. Filesystems without the flag use the checked path.
        int error = album._rename(_name, name, _previous == null ? _Darwin.renameExclusive : 0);
        if (_previous == null && (error == _Darwin.notSupported || error == _Darwin.operationNotSupported)) {
          if (_repairPosix.fileAt(album._fd, name) != null) {
            return false;
          }
          error = album._rename(_name, name, 0);
        }
        if (error == _Darwin.alreadyExists || error == _Darwin.noEntry || _isDisconnected(error)) {
          return false;
        }
        if (error != 0) {
          throw _RepairDiskFailure('publish gallery image', errno: error);
        }
      } on _RepairDiskFailure catch (error) {
        if (error.unavailable) {
          return false;
        }
        rethrow;
      }
    }
    _published = true;
    return true;
  }

  /// Retain the previous restore file until the user's SQLite edit commits.
  void backUpMetadata() {
    final album = _album;
    if (album != null) {
      if (_previous != null) {
        _metadataBackup = album.stage(destination, allowEmpty: true);
      }
      return;
    }
    final target = io.File(destination);
    if (target.existsSync()) {
      final backup = _portableMetadataBackup = io.File('${_file.path}.backup.part');
      target.copySync(backup.path);
    }
    _portableMetadataWritten = _file.statSync();
  }

  void rollBackMetadata() {
    if (!_published) {
      return;
    }
    final album = _album;
    if (album != null) {
      final written = _repairPosix.file(_fd!, regular: true);
      if (_repairPosix.fileAt(album._fd, path.basename(destination)) == written) {
        final backup = _metadataBackup;
        _metadataBackup = null; // Keep the backup on disk if rollback itself fails.
        album.replaceMetadata(backup, written);
      }
      return;
    }
    final target = io.File(destination);
    final stat = target.statSync();
    final written = _portableMetadataWritten;
    if (written == null || stat.type != written.type || stat.size != written.size || stat.modified != written.modified) {
      return;
    }
    if (_portableMetadataBackup case final backup?) {
      _portableMetadataBackup = null;
      backup.renameSync(destination);
    } else {
      target.deleteSync();
    }
  }

  void discard() {
    final album = _album;
    try {
      if (!_published) {
        if (album == null) {
          if (_file.existsSync()) {
            _file.deleteSync();
          }
        } else if (_ownedEntry(album) != null) {
          album._remove(_name);
        }
      }
      if (_metadataBackup case final backup?) {
        album!.discardStage(backup);
      }
      if (_portableMetadataBackup case final backup? when backup.existsSync()) {
        backup.deleteSync();
      }
    } catch (error, stack) {
      log.error('Remove temporary gallery image failed', error, stack);
    } finally {
      if (album != null) {
        _repairPosix.close(_fd!);
        album.close();
      }
    }
  }
}

Future<void> _copyDownloadImage(String source, int output) => Isolate.run(() {
      final input = using((arena) => _repairPosix.open(source.toNativeUtf8(allocator: arena), _Darwin.openPage & ~_Darwin._noFollow));
      if (input < 0) {
        throw _repairPosix.failure('open image for download copy');
      }
      try {
        _repairPosix.file(input, regular: true);
        if (_repairPosix.copy(input, output, ffi.nullptr, _Darwin.copyData) != 0) {
          throw _repairPosix.failure('copy temporary gallery image');
        }
      } finally {
        _repairPosix.close(input);
      }
    });
