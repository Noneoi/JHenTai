part of 'gallery_download_service.dart';

/// The payload was already validated and flushed before publishing. Keep it
/// until the page, SQLite row and restore metadata have all been committed.
class _RepairCopyIntent {
  final String nonce;
  final String destination;
  final int length;
  final String digest;
  final GalleryImage image;

  _RepairCopyIntent(this.nonce, this.destination, this.length, this.digest, this.image);

  bool matches(_RepairCopyIntent? other) =>
      other != null &&
      nonce == other.nonce &&
      destination == other.destination &&
      length == other.length &&
      digest == other.digest &&
      image.url == other.image.url &&
      image.originalImageUrl == other.image.originalImageUrl &&
      image.imageHash == other.image.imageHash;

  Uint8List encode(String book, _RepairDirectory directory) => Uint8List.fromList(utf8.encode(jsonEncode({
        'version': 1,
        'book': book,
        'volume': _repairPosix.volumeUuid(directory._fd),
        // st_dev can change after attaching the same volume again.
        'directory': _directoryKey(directory),
        'nonce': nonce,
        'destination': destination,
        'length': length,
        'sha256': digest,
        'image': image.toJson(),
      })));

  static _RepairCopyIntent decode(Uint8List bytes, String book, _RepairDirectory directory, int serial) {
    final volume = _repairPosix.volumeUuid(directory._fd);
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final nonce = data['nonce'] as String;
      final destination = data['destination'] as String;
      final length = data['length'] as int;
      final digest = data['sha256'] as String;
      if (data['version'] == 1 &&
          data['book'] == book &&
          data['volume'] == volume &&
          data['directory'] == _directoryKey(directory) &&
          Uuid.isValidUUID(fromString: nonce) &&
          _isPageName(destination, serial) &&
          length > 0 &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
        return _RepairCopyIntent(nonce, destination, length, digest, GalleryImage.fromJson(data['image'] as Map<String, dynamic>));
      }
    } catch (_) {
      // A damaged journal is an I/O error.
    }
    throw const _RepairDiskFailure('unrecognized gallery page copy journal');
  }

  static String _directoryKey(_RepairDirectory directory) {
    final file = directory.id.file;
    return '${file.inode}:${file.bornSeconds}:${file.bornNanoseconds}';
  }
}

class _RepairCopyPublication implements _RepairPublication {
  static const _journalName = 'journal';
  static const _sourceName = 'source';
  static const _previousName = 'previous';
  static const _ownerAttribute = 'com.jhentai.repair-copy';
  static const _maxJournalBytes = 64 * 1024;
  static const _bufferSize = 1024 * 1024;

  final _RepairDirectory _directory;
  final _RepairDirectory _pending;
  final int _serial;
  final bool _resuming;
  late final _RepairCopyIntent intent;
  int _source = -1;
  int _output = -1;
  _RepairFile? _sourceFile;
  _RepairFile? _journalFile;
  _RepairFile? _written;
  bool _reservedOutput = false;
  bool _displacedEmpty = false;

  _RepairCopyPublication._(this._directory, this._pending, this._serial, {required bool resuming}) : _resuming = resuming;

  static _RepairCopyPublication? publish(
    _RepairDirectory directory,
    String book,
    ImageData row,
    String destination,
    _RepairStage staged,
    _RepairFile? existing,
  ) {
    final serial = row.serialNo;
    final pending = directory._createCopyDirectory('$_repairPendingCopyPrefix$serial');
    final copy = _RepairCopyPublication._(directory, pending, serial, resuming: false);
    bool published = false;
    try {
      copy._prepare(book, destination, GalleryImage.fromImageData(row), staged);
      if (existing != null && !copy._displaceEmpty(existing)) {
        return null;
      }
      if (!copy._reserveTarget()) {
        return null;
      }
      copy._writeSuffix(0);
      directory.requireCurrent();
      published = true;
      return copy;
    } finally {
      if (!published) {
        copy.rollback();
      }
    }
  }

  static _RepairCopyPublication open(_RepairDirectory directory, int serial, String book) {
    final pending = directory._openCopyDirectory('$_repairPendingCopyPrefix$serial');
    final copy = _RepairCopyPublication._(directory, pending, serial, resuming: true);
    try {
      copy._readJournal(book);
      copy._source = using((arena) => pending._openPage(_sourceName, arena));
      if (copy._source < 0) {
        throw const _RepairDiskFailure('missing gallery page copy payload');
      }
      final source = _repairPosix.file(copy._source, regular: true);
      if (source.size != copy.intent.length ||
          _hash(copy._source, source.size) != copy.intent.digest ||
          _repairPosix.file(copy._source, regular: true) != source ||
          pending._page(_sourceName) != source) {
        throw const _RepairDiskFailure('changed gallery page copy payload');
      }
      copy._sourceFile = source;
      return copy;
    } catch (_) {
      copy.close();
      rethrow;
    }
  }

  void _prepare(String book, String destination, GalleryImage image, _RepairStage staged) {
    _source = using((arena) => _directory._openPage(staged.name, arena));
    if (_source < 0 || _repairPosix.file(_source, regular: true) != staged.file) {
      throw const _RepairDiskFailure('staged gallery page changed');
    }
    final error = _directory._renameTo(staged.name, _pending, _sourceName, 0);
    if (error != 0) {
      throw _RepairDiskFailure('keep gallery page copy payload', errno: error, unavailable: _isDisconnected(error));
    }
    final source = _repairPosix.file(_source, regular: true);
    if (source.size != staged.file.size || _pending._page(_sourceName) != source) {
      throw const _RepairDiskFailure('staged gallery page changed while saving');
    }
    _sourceFile = source;
    intent = _RepairCopyIntent(const Uuid().v4(), destination, source.size, _hash(_source, source.size), image);
    using((arena) {
      final bytes = intent.encode(book, _directory);
      if (bytes.length > _maxJournalBytes) {
        throw const _RepairDiskFailure('gallery page copy journal is too large');
      }
      final fd = _pending._createPage(_journalName);
      if (fd < 0) {
        throw const _RepairDiskFailure('gallery page copy journal already exists');
      }
      try {
        final buffer = arena<ffi.Uint8>(bytes.length);
        buffer.asTypedList(bytes.length).setAll(0, bytes);
        _writeAll(fd, buffer, bytes.length, 0);
        _journalFile = _repairPosix.file(fd, regular: true);
        _flush(fd);
      } finally {
        _repairPosix.close(fd);
      }
    });
    _pending._syncCopyDirectory();
    _directory._syncCopyDirectory();
  }

  void _readJournal(String book) => using((arena) {
        final fd = _pending._openPage(_journalName, arena);
        if (fd < 0) {
          throw const _RepairDiskFailure('missing gallery page copy journal');
        }
        try {
          final file = _repairPosix.file(fd, regular: true);
          if (file.size == 0 || file.size > _maxJournalBytes) {
            throw const _RepairDiskFailure('invalid gallery page copy journal length');
          }
          final buffer = arena<ffi.Uint8>(file.size);
          _readAll(fd, buffer, file.size, 0);
          if (_repairPosix.file(fd, regular: true) != file || _pending._page(_journalName) != file) {
            throw const _RepairDiskFailure('changed gallery page copy journal');
          }
          intent = _RepairCopyIntent.decode(buffer.asTypedList(file.size), book, _directory, _serial);
          _journalFile = file;
        } finally {
          _repairPosix.close(fd);
        }
      });

  void requireNoOtherPage(List<String> names, String? storedPath) {
    final destination = intent.destination;
    if (_directory.issueFor(
          names.where((name) => name != destination),
          preferredPath: storedPath == path.join(_directory.id.path, destination) ? null : storedPath,
        ) ==
        null) {
      throw const _RepairDiskFailure('another file exists for an interrupted gallery page');
    }
    _requirePreviousEmpty();
  }

  _RepairFile? inspectTarget() {
    _output = using((arena) => _directory._openPage(intent.destination, arena));
    return _output < 0 ? null : _inspectOutput();
  }

  _RepairFile _inspectOutput() {
    final file = _repairPosix.file(_output, regular: true);
    final matches = file.size == intent.length
        ? _hash(_output, file.size) == intent.digest
        : file.size < intent.length && _ownsOutput(file) && _samePrefix(file.size);
    if (!matches || _repairPosix.file(_output, regular: true) != file || _directory._page(intent.destination) != file) {
      throw const _RepairDiskFailure('cannot verify interrupted gallery page');
    }
    return file;
  }

  void resume() {
    final file = inspectTarget();
    if (file == null) {
      if (!_reserveTarget()) {
        throw const _RepairDiskFailure('interrupted page destination appeared');
      }
      _writeSuffix(0);
    } else if (file.size == intent.length) {
      // The expected bytes may already have reached disk or been supplied by
      // the user. Only the database and restore metadata need to be saved.
      _written = file;
    } else {
      _repairPosix.close(_output);
      _output = using((arena) => _directory._openPage(intent.destination, arena, writable: true));
      if (_output < 0 || _inspectOutput() != file) {
        throw const _RepairDiskFailure('interrupted page changed before resuming');
      }
      _writeSuffix(file.size);
    }
  }

  bool _reserveTarget() {
    _output = _directory._createPage(intent.destination);
    if (_output < 0) {
      return false;
    }
    final file = _repairPosix.file(_output, regular: true);
    if (file.size != 0 || _directory._page(intent.destination) != file) {
      throw const _RepairDiskFailure('gallery page changed after reservation');
    }
    _reservedOutput = true;
    _tagTarget(file, _Darwin.xattrCreate);
    return true;
  }

  void _tagTarget(_RepairFile file, int flags) => using((arena) {
        final owner = _owner(file, reserved: file.size == 0);
        final name = _ownerAttribute.toNativeUtf8(allocator: arena);
        final value = owner.toNativeUtf8(allocator: arena);
        if (_repairPosix.setXattr(_output, name, value, owner.length, 0, flags) != 0) {
          throw _repairPosix.failure('tag gallery page copy');
        }
        _flush(_output);
        // On exFAT Darwin stores the tag in an AppleDouble file. Flush it
        // before the destination can acquire any image bytes.
        final sidecar = _directory._openPage('._${intent.destination}', arena);
        if (sidecar >= 0) {
          try {
            _repairPosix.file(sidecar, regular: true);
            _flush(sidecar);
          } finally {
            _repairPosix.close(sidecar);
          }
        }
        _directory._syncCopyDirectory();
      });

  String _owner(_RepairFile file, {required bool reserved}) =>
      '${intent.nonce}:${file.id.bornSeconds}:${file.id.bornNanoseconds}:${reserved ? 'empty' : file.id.inode}';

  bool _ownsOutput(_RepairFile file) {
    if (_hasOwnerTag(_owner(file, reserved: file.size == 0))) {
      return true;
    }
    // The durable reservation predates the first byte. At exactly that
    // length the writer may still have been recording the allocated inode.
    // The caller also checks that the byte matches the verified payload.
    return file.size == 1 && _hasOwnerTag(_owner(file, reserved: true));
  }

  bool _hasOwnerTag(String owner) => using((arena) {
        final expected = utf8.encode(owner);
        final buffer = arena<ffi.Uint8>(expected.length);
        final name = _ownerAttribute.toNativeUtf8(allocator: arena);
        return _repairPosix.getXattr(_output, name, buffer, expected.length, 0, 0) == expected.length &&
            const ListEquality<int>().equals(buffer.asTypedList(expected.length), expected);
      });

  void _writeSuffix(int offset) {
    using((arena) {
      final remainingBytes = intent.length - offset;
      final buffer = arena<ffi.Uint8>(remainingBytes < _bufferSize ? remainingBytes : _bufferSize);
      if (offset == 0) {
        _readAll(_source, buffer, 1, 0);
        _writeAll(_output, buffer, 1, 0);
        offset = 1;
      }
      if (offset == 1) {
        // exFAT assigns a different inode on the first write. Flush the tag
        // bound to the new inode before appending more bytes.
        final allocated = _repairPosix.file(_output, regular: true);
        if (allocated.size != 1 || _directory._page(intent.destination) != allocated || !_ownsOutput(allocated)) {
          throw const _RepairDiskFailure('gallery page changed while allocating copy');
        }
        _tagTarget(allocated, _Darwin.xattrReplace);
      }
      while (offset < intent.length) {
        final remaining = intent.length - offset;
        final count = remaining < _bufferSize ? remaining : _bufferSize;
        _readAll(_source, buffer, count, offset);
        _writeAll(_output, buffer, count, offset);
        offset += count;
      }
    });
    _flush(_output);
    final written = _inspectOutput();
    if (written.size != intent.length || _repairPosix.file(_source, regular: true) != _sourceFile) {
      throw const _RepairDiskFailure('gallery page changed during copy');
    }
    _requirePreviousEmpty();
    _written = written;
  }

  bool _displaceEmpty(_RepairFile expected) {
    final previous = using((arena) => _directory._openPage(intent.destination, arena));
    if (previous < 0) {
      return false;
    }
    try {
      if (_repairPosix.file(previous, regular: true) != expected || !_moveToPending(_previousName)) {
        return false;
      }
      // exFAT can change an empty file's inode number on rename.
      final moved = _repairPosix.file(previous, regular: true);
      if (moved.size != 0 || _pending._page(_previousName) != moved) {
        throw const _RepairDiskFailure('gallery page changed while saving previous file');
      }
      _displacedEmpty = true;
      return true;
    } finally {
      _repairPosix.close(previous);
    }
  }

  void _requirePreviousEmpty() {
    if ((_pending._page(_previousName)?.size ?? 0) > 0) {
      throw const _RepairDiskFailure('previous gallery page changed during repair');
    }
  }

  @override
  void finish() {
    try {
      _requirePreviousEmpty();
      if (_directory._page(intent.destination) != _written) {
        throw const _RepairDiskFailure('published gallery page changed before verification');
      }
      _retire();
      if (_ownsOutput(_written!)) {
        using((arena) {
          _repairPosix.removeXattr(_output, _ownerAttribute.toNativeUtf8(allocator: arena), 0);
        });
      }
    } finally {
      close();
    }
  }

  @override
  void rollback() {
    try {
      if (_resuming) {
        // A failed DB or metadata write leaves the same verified prefix (or
        // the complete page) available for the next confirmed retry.
        return;
      }
      if (_reservedOutput) {
        final current = _repairPosix.file(_output, regular: true);
        if (_directory._page(intent.destination)?.id == current.id) {
          if (current.size > intent.length || !_samePrefix(current.size)) {
            throw const _RepairDiskFailure('gallery page changed before undoing copy');
          }
          const incoming = 'incoming';
          if (_moveToPending(incoming)) {
            final moved = _repairPosix.file(_output, regular: true);
            if (moved.size != current.size || _pending._page(incoming) != moved) {
              throw const _RepairDiskFailure('gallery page changed while undoing copy');
            }
            _pending._remove(incoming);
          }
        }
      }
      final restoreEmpty = _displacedEmpty && _pending._page(_previousName)?.size == 0;
      _retire();
      if (restoreEmpty) {
        final placeholder = _directory._createPage(intent.destination);
        if (placeholder >= 0) {
          try {
            _flush(placeholder);
            _directory._syncCopyDirectory();
          } finally {
            _repairPosix.close(placeholder);
          }
        }
      }
    } finally {
      close();
    }
  }

  bool _moveToPending(String name) {
    final error = _directory._renameTo(intent.destination, _pending, name, 0);
    if (error == 0) {
      return true;
    }
    if (error == _Darwin.noEntry) {
      return false;
    }
    throw _RepairDiskFailure('move gallery page to repair directory', errno: error, unavailable: _isDisconnected(error));
  }

  void _retire() {
    _directory.requireCurrent();
    _pending.requireCurrent();
    final name = path.basename(_pending.id.path);
    final recovery = '.jhentai-repair-saved-$_serial-${const Uuid().v4()}';
    final error = _directory._rename(name, recovery, 0);
    if (error != 0) {
      throw _RepairDiskFailure('retire gallery page copy journal', errno: error, unavailable: _isDisconnected(error));
    }
    // Retire the marker before deleting its evidence. A previous empty
    // inode remains reachable in case an older descriptor is still open.
    _directory._syncCopyDirectory();
    final retired = _directory._openCopyDirectory(recovery);
    try {
      if (retired.id.file != _pending.id.file) {
        throw const _RepairDiskFailure('retired gallery page copy directory changed');
      }
      if (_journalFile case final journal?) {
        retired.discardStage((name: _journalName, file: journal));
      }
      if (_sourceFile case final source?) {
        retired.discardStage((name: _sourceName, file: source));
      }
      final removeError = _directory._removeCopyDirectory(recovery);
      if (removeError != 0 && removeError != _Darwin.notEmpty && removeError != _Darwin.alreadyExists) {
        throw _RepairDiskFailure('remove gallery page copy directory', errno: removeError, unavailable: _isDisconnected(removeError));
      }
    } finally {
      retired.close();
    }
  }

  void close() {
    if (_output >= 0) {
      _repairPosix.close(_output);
    }
    if (_source >= 0) {
      _repairPosix.close(_source);
    }
    _pending.close();
  }

  bool _samePrefix(int length) => using((arena) {
        if (length == 0) {
          return true;
        }
        final capacity = length < _bufferSize ? length : _bufferSize;
        final source = arena<ffi.Uint8>(capacity);
        final output = arena<ffi.Uint8>(capacity);
        for (int offset = 0; offset < length;) {
          final remaining = length - offset;
          final count = remaining < _bufferSize ? remaining : _bufferSize;
          _readAll(_source, source, count, offset);
          _readAll(_output, output, count, offset);
          if (!const ListEquality<int>().equals(source.asTypedList(count), output.asTypedList(count))) {
            return false;
          }
          offset += count;
        }
        return true;
      });

  static String _hash(int fd, int length) => using((arena) {
        late final Digest digest;
        final sink = sha256.startChunkedConversion(ChunkedConversionSink<Digest>.withCallback((values) => digest = values.single));
        final buffer = arena<ffi.Uint8>(length < _bufferSize ? length : _bufferSize);
        for (int offset = 0; offset < length;) {
          final remaining = length - offset;
          final count = remaining < _bufferSize ? remaining : _bufferSize;
          _readAll(fd, buffer, count, offset);
          sink.add(buffer.asTypedList(count));
          offset += count;
        }
        sink.close();
        return digest.toString();
      });

  static void _readAll(int fd, ffi.Pointer<ffi.Uint8> buffer, int length, int offset) {
    for (int read = 0; read < length;) {
      final count = _repairPosix.readAt(fd, buffer + read, length - read, offset + read);
      if (count <= 0) {
        throw count == 0 ? const _RepairDiskFailure('gallery page copy ended early') : _repairPosix.failure('read gallery page copy');
      }
      read += count;
    }
  }

  static void _writeAll(int fd, ffi.Pointer<ffi.Uint8> buffer, int length, int offset) {
    for (int written = 0; written < length;) {
      final count = _repairPosix.writeAt(fd, buffer + written, length - written, offset + written);
      if (count <= 0) {
        throw count == 0 ? const _RepairDiskFailure('gallery page copy did not advance') : _repairPosix.failure('write gallery page copy');
      }
      written += count;
    }
  }

  static void _flush(int fd) {
    if (_repairPosix.sync(fd) != 0) {
      throw _repairPosix.failure('flush gallery page copy');
    }
  }
}
