import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'file_util.dart';

Future<bool> extractZipArchive(String archivePath, String extractPath, {bool updateModel = false}) {
  return compute(_extract, (archivePath, extractPath, updateModel));
}

Future<bool> _extract((String, String, bool) request) async {
  final (source, target, updateModel) = request;
  InputFileStream? input;
  try {
    input = InputFileStream(source);
    final decoder = ZipDecoder();
    final archive = decoder.decodeBuffer(input);
    if (updateModel) {
      // Model upgrades can replace files in a previously installed model.
      await extractArchiveToDisk(archive, target);
      return true;
    }

    // A gallery is extracted into a new, private staging directory. The ZIP
    // decoder coalesces duplicate names. The volume may additionally treat
    // different case or Unicode spellings as one file.
    final directory = decoder.directory;
    final headers = directory.fileHeaders;
    if (headers.length != directory.totalCentralDirectoryEntries || headers.length != archive.length) {
      return false;
    }
    for (final (i, entry) in archive.files.indexed) {
      if (entry.isSymbolicLink) {
        return false;
      }
      if (!entry.isFile) {
        continue;
      }
      final name = path.normalize(path.join(target, entry.name));
      if (!path.isWithin(target, name) || path.isAbsolute(entry.name) || FileUtil.hasLinkedParent(name)) {
        return false;
      }
      // Check one page at a time. Decoder-wide verification retains all
      // decompressed pages until the decoder can be released.
      final bytes = entry.content as List<int>;
      if (bytes.length != headers[i].uncompressedSize || _checksum(bytes) != headers[i].crc32) {
        return false;
      }
      final file = File(name)..createSync(recursive: true, exclusive: true);
      file.writeAsBytesSync(bytes);
      entry.clear();
      headers[i].file = null;
    }
    return true;
  } on Exception {
    return false;
  } on RangeError {
    return false;
  } finally {
    await input?.close();
  }
}

// The ZIP checksum covers uncompressed bytes. Use the system zlib on macOS
// with bounded scratch space even for a single very large page.
typedef _Crc32 = int Function(int, ffi.Pointer<ffi.Uint8>, int);

_Crc32? _loadCrc32() {
  if (!Platform.isMacOS) {
    return null;
  }
  try {
    final zlib = ffi.DynamicLibrary.open('/usr/lib/libz.1.dylib');
    return zlib.lookupFunction<ffi.UnsignedLong Function(ffi.UnsignedLong, ffi.Pointer<ffi.Uint8>, ffi.UnsignedInt), _Crc32>('crc32');
  } on ArgumentError {
    return null;
  }
}

final _nativeCrc32 = _loadCrc32();

int _checksum(List<int> bytes) {
  final update = _nativeCrc32;
  if (update == null || bytes.isEmpty) {
    return getCrc32(bytes);
  }
  return using((arena) {
    final size = min(bytes.length, 128 * 1024);
    final buffer = arena<ffi.Uint8>(size);
    final chunk = buffer.asTypedList(size);
    var crc = 0;
    for (var start = 0; start < bytes.length; start += size) {
      final count = min(size, bytes.length - start);
      chunk.setRange(0, count, bytes, start);
      crc = update(crc, buffer, count);
    }
    return crc;
  }, malloc);
}

Future<List<int>> extractGZipArchive(String archivePath) {
  return compute(
    (String path) async {
      InputFileStream inputStream = InputFileStream(path);
      try {
        return GZipDecoder().decodeBuffer(inputStream);
      } on Exception catch (_) {
        return [];
      } finally {
        inputStream.close();
      }
    },
    archivePath,
  );
}
