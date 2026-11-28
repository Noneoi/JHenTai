part of 'gallery_download_service.dart';

typedef _RepairFileId = ({int device, int inode, int bornSeconds, int bornNanoseconds});
typedef _RepairDirectoryId = ({String path, _RepairFileId file});
typedef _RepairFile = ({_RepairFileId id, int size});
typedef _RepairStage = ({String name, _RepairFile file});

bool _isDisconnected(int? errno) => const {6, 19, 57, 70}.contains(errno); // ENXIO, ENODEV, ENOTCONN, ESTALE.

class _RepairDiskFailure implements Exception {
  final String operation;
  final int? errno;
  final bool unavailable;

  const _RepairDiskFailure(this.operation, {this.errno, this.unavailable = false});

  @override
  String toString() => 'Gallery repair: $operation (errno $errno)';
}

class _RepairDiskScan {
  final _RepairDirectoryId directory;
  final List<GalleryRepairIssue> issues;

  const _RepairDiskScan(this.directory, this.issues);
}

Future<_RepairDiskScan> _scanRepairDisk(
  String root,
  List<String> paths,
  int pageCount,
  Map<int, String> storedPaths, {
  _RepairDirectoryId? expected,
}) =>
    Isolate.run(() {
      _requireMountedDownloadVolume(root);
      final directory = _openRepairDirectory(paths, expected);
      try {
        final names = directory.pageNames(pageCount, storedPaths);
        final issues = <GalleryRepairIssue>[];
        for (int serial = 0; serial < pageCount; serial++) {
          final kind = directory.issueFor(
            names[serial] ?? const [],
            preferredPath: storedPaths[serial],
          );
          if (kind != null) {
            issues.add(GalleryRepairIssue._(serial + 1, kind));
          }
        }
        directory.requireCurrent();
        return _RepairDiskScan(directory.id, issues);
      } finally {
        directory.close();
      }
    });

void _requireMountedDownloadVolume(String root) {
  final parts = path.split(path.normalize(root));
  if (parts.length < 3 || parts[1] != 'Volumes') {
    return;
  }
  final mount = path.join('/Volumes', parts[2]);
  // The system-volume alias and user-created links resolve normally.
  if (io.FileSystemEntity.typeSync(mount, followLinks: false) == io.FileSystemEntityType.link) {
    return;
  }
  final parent = _repairPosix.volumeDevice('/Volumes');
  final volume = _repairPosix.volumeDevice(mount);
  if (parent != null && parent == volume) {
    throw const _RepairDiskFailure('download volume is not mounted', unavailable: true);
  }
}

Future<_RepairStage> _stageRepairFile(_RepairDirectory directory, String source) => Isolate.run(() {
      directory.requireCurrent();
      return directory.stage(source);
    });

_RepairDirectory _openRepairDirectory(List<String> paths, _RepairDirectoryId? expected) {
  if (expected != null) {
    return _RepairDirectory.open(expected.path, expected: expected);
  }

  _RepairDirectory? selected;
  try {
    for (final path in paths) {
      _RepairDirectory candidate;
      try {
        candidate = _RepairDirectory.open(path);
      } on _RepairDiskFailure catch (e) {
        if (e.unavailable) {
          continue;
        }
        rethrow;
      }
      if (selected != null && selected.id.file != candidate.id.file) {
        candidate.close();
        throw const _RepairDiskFailure('ambiguous gallery directory');
      }
      if (selected == null) {
        selected = candidate;
      } else {
        candidate.close();
      }
    }
    return selected ?? (throw const _RepairDiskFailure('gallery directory is missing', unavailable: true));
  } catch (_) {
    selected?.close();
    rethrow;
  }
}

/// A directory handle keeps staging and renames bound to the checked inode,
/// even if the mount point or directory name is reused during the repair.
class _RepairDirectory {
  static final RegExp _serialName = RegExp(r'^(0|[1-9]\d*)\.');
  static const _additionalImageExtensions = {'.avif', '.bmp', '.heic', '.heif', '.tga'};

  final int _fd;
  final _RepairDirectoryId id;

  _RepairDirectory._(this._fd, this.id);

  static _RepairDirectory open(String path, {_RepairDirectoryId? expected}) {
    final fd = using((arena) => _repairPosix.open(path.toNativeUtf8(allocator: arena), _Darwin.openDirectory));
    if (fd < 0) {
      throw _repairPosix.failure('open gallery directory', directory: true);
    }
    try {
      final id = (path: path, file: _repairPosix.file(fd).id);
      if (expected != null && expected != id) {
        throw const _RepairDiskFailure('gallery directory changed', unavailable: true);
      }
      return _RepairDirectory._(fd, id);
    } catch (_) {
      _repairPosix.close(fd);
      rethrow;
    }
  }

  void close() => _repairPosix.close(_fd);

  void requireCurrent() {
    _RepairDirectory.open(id.path, expected: id).close();
  }

  Map<int, List<String>> pageNames(int pageCount, Map<int, String> storedPaths) {
    final names = <int, List<String>>{};
    for (final entry in io.Directory(id.path).listSync(followLinks: false)) {
      final name = path.basename(entry.path);
      final match = _serialName.firstMatch(name);
      if (match == null) {
        continue;
      }
      final serial = int.tryParse(match.group(1)!);
      if (serial == null || serial >= pageCount) {
        continue;
      }
      if (path.join(id.path, name) == storedPaths[serial] ||
          FileUtil.isImageExtension(name) ||
          _additionalImageExtensions.contains(path.extension(name).toLowerCase())) {
        (names[serial] ??= []).add(name);
      }
    }
    return names;
  }

  GalleryRepairIssueKind? issueFor(List<String> names, {String? preferredPath, String? destination}) {
    final namesToCheck = {
      ...names,
      if (preferredPath != null && path.dirname(preferredPath) == id.path) path.basename(preferredPath),
      if (destination != null) destination,
    };
    bool hasEmpty = false;
    bool hasData = false;
    for (final name in namesToCheck) {
      final file = _page(name);
      if (file == null) {
        continue;
      }
      hasEmpty |= file.size == 0;
      hasData |= file.size > 0;
    }
    if (hasData) {
      return null;
    }
    return hasEmpty ? GalleryRepairIssueKind.empty : GalleryRepairIssueKind.missing;
  }

  _RepairFile? _page(String name) => using((arena) {
        final fd = _repairPosix.openAt(_fd, name.toNativeUtf8(allocator: arena), _Darwin.openPage);
        if (fd < 0) {
          if (_repairPosix.errno == _Darwin.noEntry) {
            return null;
          }
          throw _repairPosix.failure('open gallery page');
        }
        try {
          final file = _repairPosix.file(fd, regular: true);
          if (file.size > 0 && _repairPosix.read(fd, arena<ffi.Uint8>(), 1) != 1) {
            throw const _RepairDiskFailure('read gallery page');
          }
          return file;
        } finally {
          _repairPosix.close(fd);
        }
      });

  ({_RepairFile file, Uint8List bytes})? readMetadata() => using((arena) {
        final name = _GalleryMetadataStore.metadataFileName.toNativeUtf8(allocator: arena);
        final fd = _repairPosix.openAt(_fd, name, _Darwin.openPage);
        if (fd < 0) {
          if (_repairPosix.errno == _Darwin.noEntry) {
            return null;
          }
          throw _repairPosix.failure('open restore metadata');
        }
        try {
          final file = _repairPosix.file(fd, regular: true);
          final bytes = arena<ffi.Uint8>(file.size);
          int offset = 0;
          while (offset < file.size) {
            final count = _repairPosix.read(fd, bytes + offset, file.size - offset);
            if (count < 0) {
              throw _repairPosix.failure('read restore metadata');
            }
            if (count == 0) {
              throw const _RepairDiskFailure('restore metadata changed while reading');
            }
            offset += count;
          }
          if (_repairPosix.file(fd, regular: true) != file) {
            throw const _RepairDiskFailure('restore metadata changed while reading');
          }
          return (file: file, bytes: Uint8List.fromList(bytes.asTypedList(file.size)));
        } finally {
          _repairPosix.close(fd);
        }
      });

  void replaceMetadata(_RepairStage? staged, _RepairFile? expected) {
    const name = _GalleryMetadataStore.metadataFileName;
    if (_page(name) != expected || (staged != null && _page(staged.name) != staged.file)) {
      throw const _RepairDiskFailure('restore metadata changed while saving');
    }
    if (staged == null) {
      _remove(name);
      return;
    }
    // A plain atomic replacement of our own metadata also works on exFAT.
    final error = _rename(staged.name, name, 0);
    if (error != 0) {
      throw _RepairDiskFailure('publish restore metadata', errno: error, unavailable: _isDisconnected(error));
    }
  }

  _RepairStage stage(String sourcePath) {
    final name = '.jhentai-repair-${const Uuid().v4()}';
    return using((arena) {
      final source = _repairPosix.open(sourcePath.toNativeUtf8(allocator: arena), _Darwin.openPage);
      if (source < 0) {
        throw _repairPosix.failure('open staged image');
      }
      try {
        final output = _repairPosix.createAt(_fd, name.toNativeUtf8(allocator: arena), _Darwin.createPage, 0x180);
        if (output < 0) {
          throw _repairPosix.failure('stage gallery page');
        }
        try {
          if (_repairPosix.copy(source, output, ffi.nullptr, _Darwin.copyData) != 0) {
            throw _repairPosix.failure('copy staged image');
          }
          final file = _repairPosix.file(output, regular: true);
          if (file.size == 0) {
            throw const _RepairDiskFailure('staged gallery page is empty');
          }
          if (_repairPosix.sync(output) != 0) {
            throw _repairPosix.failure('flush staged image');
          }
          return (name: name, file: file);
        } catch (_) {
          _remove(name);
          rethrow;
        } finally {
          _repairPosix.close(output);
        }
      } finally {
        _repairPosix.close(source);
      }
    });
  }

  int _rename(String from, String to, int flags) => using((arena) {
        final result = _repairPosix.renameAt(
          _fd,
          from.toNativeUtf8(allocator: arena),
          _fd,
          to.toNativeUtf8(allocator: arena),
          flags,
        );
        return result == 0 ? 0 : _repairPosix.errno;
      });

  void _remove(String name) => using((arena) {
        if (_repairPosix.unlinkAt(_fd, name.toNativeUtf8(allocator: arena), 0) != 0 && _repairPosix.errno != _Darwin.noEntry) {
          throw _repairPosix.failure('remove repair staging file');
        }
      });

  void discardStage(_RepairStage staged) {
    if (_page(staged.name) == staged.file) {
      _remove(staged.name);
    }
  }

  _RepairPublication? publish({
    required int pageCount,
    required int serial,
    required String? storedPath,
    required String destination,
    required _RepairStage staged,
  }) {
    requireCurrent();
    final names = pageNames(pageCount, {if (storedPath != null) serial: storedPath});
    if (issueFor(names[serial] ?? const [], preferredPath: storedPath, destination: destination) == null) {
      return null;
    }
    final existing = _page(destination);
    if (existing != null && existing.size > 0) {
      return null;
    }
    if (_page(staged.name) != staged.file) {
      throw const _RepairDiskFailure('staged gallery page changed');
    }
    requireCurrent();

    // Never truncate a destination. Exchange an empty file so a concurrent
    // write that won the race can be detected and put back.
    final flags = existing == null ? _Darwin.renameExclusive : _Darwin.renameSwap;
    final error = _rename(staged.name, destination, flags);
    if (error == _Darwin.alreadyExists) {
      return null;
    }
    if (error != 0) {
      throw _RepairDiskFailure('publish gallery page', errno: error);
    }
    final publication = _RepairPublication(this, staged.name, destination, staged.file, existing != null);
    bool displacedExpected;
    try {
      displacedExpected = existing == null || _page(staged.name) == existing;
      requireCurrent();
    } catch (_) {
      publication.rollback();
      rethrow;
    }
    if (!displacedExpected) {
      publication.rollback();
      return null;
    }
    return publication;
  }
}

class _RepairPublication {
  final _RepairDirectory directory;
  final String staged;
  final String destination;
  final _RepairFile _incoming;
  final bool _exchanged;

  _RepairPublication(this.directory, this.staged, this.destination, this._incoming, this._exchanged);

  void finish() {
    // A displaced inode may still be open in another process. Never remove
    // its bytes if that process has filled it since the exchange.
    if (_exchanged && directory._page(staged)?.size == 0) {
      directory._remove(staged);
    }
  }

  void rollback() {
    if (directory._page(destination) != _incoming) {
      throw const _RepairDiskFailure('gallery page changed during repair');
    }
    if (_exchanged) {
      final error = directory._rename(staged, destination, _Darwin.renameSwap);
      if (error != 0) {
        throw _RepairDiskFailure('restore previous gallery page', errno: error);
      }
      directory._remove(staged);
    } else {
      directory._remove(destination);
    }
  }
}

final _Darwin _repairPosix = _Darwin();

/// Darwin declarations from sys/fcntl.h, sys/stat.h, stdio.h and copyfile.h.
class _Darwin {
  static const int _closeOnExec = 0x01000000;
  static const int _noFollow = 0x100;
  static const int openDirectory = _closeOnExec | _noFollow | 0x00100000;
  static const int openPage = _closeOnExec | _noFollow | 4; // O_NONBLOCK protects against FIFOs.
  static const int createPage = openPage | 1 | 0x200 | 0x800; // O_WRONLY | O_CREAT | O_EXCL.
  static const int copyData = 1 << 3;
  static const int renameSwap = 2;
  static const int renameExclusive = 4;
  static const int noEntry = 2;
  static const int alreadyExists = 17;

  final ffi.DynamicLibrary _system = ffi.DynamicLibrary.process();

  late final _errno = _system.lookupFunction<ffi.Pointer<ffi.Int> Function(), ffi.Pointer<ffi.Int> Function()>('__error', isLeaf: true);
  late final open = _system.lookupFunction<ffi.Int Function(ffi.Pointer<Utf8>, ffi.Int), int Function(ffi.Pointer<Utf8>, int)>('open');
  late final openAt = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int), int Function(int, ffi.Pointer<Utf8>, int)>('openat');
  late final createAt = _system
      .lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int, ffi.VarArgs<(ffi.Int,)>), int Function(int, ffi.Pointer<Utf8>, int, int)>('openat');
  late final close = _system.lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>('close');
  late final sync = _system.lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>('fsync');
  late final _fstat = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<_DarwinStat>), int Function(int, ffi.Pointer<_DarwinStat>)>(
      ffi.Abi.current() == ffi.Abi.macosX64 ? 'fstat\$INODE64' : 'fstat');
  late final _stat =
      _system.lookupFunction<ffi.Int Function(ffi.Pointer<Utf8>, ffi.Pointer<_DarwinStat>), int Function(ffi.Pointer<Utf8>, ffi.Pointer<_DarwinStat>)>(
          ffi.Abi.current() == ffi.Abi.macosX64 ? 'stat\$INODE64' : 'stat');
  late final read =
      _system.lookupFunction<ffi.IntPtr Function(ffi.Int, ffi.Pointer<ffi.Uint8>, ffi.Size), int Function(int, ffi.Pointer<ffi.Uint8>, int)>('read');
  late final copy = _system
      .lookupFunction<ffi.Int Function(ffi.Int, ffi.Int, ffi.Pointer<ffi.Void>, ffi.Uint32), int Function(int, int, ffi.Pointer<ffi.Void>, int)>('fcopyfile');
  late final renameAt = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int, ffi.Pointer<Utf8>, ffi.Uint32),
      int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int)>('renameatx_np');
  late final unlinkAt = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int), int Function(int, ffi.Pointer<Utf8>, int)>('unlinkat');

  int get errno => _errno().value;

  _RepairDiskFailure failure(String operation, {bool directory = false}) {
    final code = errno;
    return _RepairDiskFailure(operation, errno: code, unavailable: (directory && code == noEntry) || _isDisconnected(code));
  }

  int? volumeDevice(String path) => using((arena) {
        final stat = arena<_DarwinStat>();
        if (_stat(path.toNativeUtf8(allocator: arena), stat) == 0) {
          return stat.ref.device;
        }
        // The sandbox can grant access to a child without granting access
        // to its volume root. The gallery itself is still checked below.
        final error = errno;
        if (error == 1 || error == 13) {
          return null;
        }
        throw _RepairDiskFailure('stat download volume', errno: error, unavailable: error == noEntry || _isDisconnected(error));
      });

  _RepairFile file(int fd, {bool regular = false}) => using((arena) {
        final stat = arena<_DarwinStat>();
        if (_fstat(fd, stat) != 0) {
          throw failure('stat repair file');
        }
        final data = stat.ref;
        if (regular && data.mode & 0xf000 != 0x8000) {
          throw const _RepairDiskFailure('gallery page is not a regular file');
        }
        return (id: (device: data.device, inode: data.inode, bornSeconds: data.bornSeconds, bornNanoseconds: data.bornNanoseconds), size: data.size);
      });
}

/// Darwin's 64-bit-inode struct stat, including the unused fields needed to
/// retain its layout. Identical on arm64 and x86_64 macOS.
final class _DarwinStat extends ffi.Struct {
  @ffi.Int32()
  external int device;
  @ffi.Uint16()
  external int mode;
  @ffi.Uint16()
  external int links;
  @ffi.Uint64()
  external int inode;
  @ffi.Uint32()
  external int uid;
  @ffi.Uint32()
  external int gid;
  @ffi.Int32()
  external int deviceType;
  @ffi.Array(6)
  external ffi.Array<ffi.Int64> accessModificationChangeTimes;
  @ffi.Int64()
  external int bornSeconds;
  @ffi.Int64()
  external int bornNanoseconds;
  @ffi.Int64()
  external int size;
  @ffi.Array(5)
  external ffi.Array<ffi.Uint64> remaining;
}
