import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'darwin_file.dart';
import 'file_util.dart';

Never _unsafe(String path) => throw FileSystemException('Cannot safely publish file', path);

// File.rename can replace a file that arrived during the copy. Publish only
// with a no-replace operation, in the same directory as the staged file.
void publishFileExclusively(String stage, String output) => using((arena) {
      if (p.dirname(stage) != p.dirname(output) ||
          FileUtil.hasLinkedParent(stage) ||
          FileSystemEntity.typeSync(stage, followLinks: false) != FileSystemEntityType.file) {
        _unsafe(output);
      }
      if (Platform.isWindows) {
        final move = ffi.DynamicLibrary.open('kernel32.dll')
            .lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>), int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>)>('MoveFileW');
        if (move(stage.toNativeUtf16(allocator: arena), output.toNativeUtf16(allocator: arena)) == 0) {
          _unsafe(output);
        }
        return;
      }
      if (Platform.isMacOS) {
        DarwinFile.stamp(stage, singleLink: true);
        DarwinFile.withFile(p.dirname(output), DarwinFile.directory, (fd) {
          final from = p.basename(stage).toNativeUtf8(allocator: arena);
          final to = p.basename(output).toNativeUtf8(allocator: arena);
          if (DarwinFile.renameAt(fd, from, fd, to, DarwinFile.renameExclusive) != 0) {
            _unsafe(output);
          }
        });
        return;
      }
      final from = stage.toNativeUtf8(allocator: arena);
      final to = output.toNativeUtf8(allocator: arena);
      if (_system.providesSymbol('renameat2')) {
        final rename = _system.lookupFunction<_RenameNative, _Rename>('renameat2');
        if (rename(-100, from, -100, to, 1) == 0) {
          // AT_FDCWD, RENAME_NOREPLACE
          return;
        }
      }
      final link = _system.lookupFunction<ffi.Int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)>('link');
      if (link(from, to) != 0 || !FileSystemEntity.identicalSync(stage, output)) {
        _unsafe(output);
      }
      File(stage).deleteSync();
    });

typedef _RenameNative = ffi.Int Function(ffi.Int, ffi.Pointer<Utf8>, ffi.Int, ffi.Pointer<Utf8>, ffi.Uint32);
typedef _Rename = int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int);

final _system = ffi.DynamicLibrary.process();
