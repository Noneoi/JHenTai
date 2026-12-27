import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef DarwinFileId = ({int device, int inode, int bornSeconds, int bornNanoseconds});

/// Shared by local galleries, downloads and directory migration. Resolve each
/// symbol lazily so other platforms can import this library without using it.
abstract final class DarwinFile {
  static const currentDirectory = -2; // AT_FDCWD
  static const noFollowAt = 0x0020; // AT_SYMLINK_NOFOLLOW
  static const directory = 0x00100000; // O_DIRECTORY
  static const renameExclusive = 4; // RENAME_EXCL
  static final _system = ffi.DynamicLibrary.process();
  static final open = _system.lookupFunction<ffi.Int Function(ffi.Pointer<Utf8>, ffi.Int), int Function(ffi.Pointer<Utf8>, int)>('open');
  static final close = _system.lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>('close');
  static final statAt = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Pointer<DarwinStat>, ffi.Int),
      int Function(int, ffi.Pointer<Utf8>, ffi.Pointer<DarwinStat>, int)>(ffi.Abi.current() == ffi.Abi.macosX64 ? 'fstatat\$INODE64' : 'fstatat');
  static final renameAt = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int, ffi.Pointer<Utf8>, ffi.Uint32),
      int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int)>('renameatx_np');
  static final unlinkAt =
      _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int), int Function(int, ffi.Pointer<Utf8>, int)>('unlinkat');

  /// Pin a resolved directory before mutating children. Reject a symlink in
  /// any component, including one introduced after path validation.
  static int openNoFollow(String path, int flags) => using((arena) {
        const safeFlags = 0x01000000 | 0x20000000; // O_CLOEXEC | O_NOFOLLOW_ANY
        final fd = open(path.toNativeUtf8(allocator: arena), flags | safeFlags);
        if (fd < 0) {
          throw FileSystemException('Cannot open file or directory', path);
        }
        return fd;
      });

  static T withFile<T>(String path, int mode, T Function(int fd) action) {
    final fd = openNoFollow(path, mode | 4); // O_NONBLOCK
    try {
      return action(fd);
    } finally {
      close(fd);
    }
  }

  static ({DarwinFileId id, Object revision}) stamp(String name, {int fd = currentDirectory, bool directory = false, bool singleLink = false}) =>
      using((arena) {
        final stat = arena<DarwinStat>();
        if (statAt(fd, name.toNativeUtf8(allocator: arena), stat, noFollowAt) != 0 ||
            stat.ref.mode & 0xf000 != (directory ? 0x4000 : 0x8000) ||
            (singleLink && stat.ref.links != 1)) {
          throw FileSystemException('Cannot verify file or directory', name);
        }
        final data = stat.ref;
        final times = data.accessModificationChangeTimes;
        return (id: data.id, revision: (data.size, times[2], times[3], times[4], times[5]));
      });

  static void unlink(int fd, String name) => using((arena) {
        if (unlinkAt(fd, name.toNativeUtf8(allocator: arena), 0) != 0) {
          throw FileSystemException('Cannot remove file', name);
        }
      });
}

/// Darwin's 64-bit-inode struct stat, including the unused fields needed to
/// retain its layout. Identical on arm64 and x86_64 macOS.
final class DarwinStat extends ffi.Struct {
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

  DarwinFileId get id => (device: device, inode: inode, bornSeconds: bornSeconds, bornNanoseconds: bornNanoseconds);
}
