import 'dart:io';

import 'package:flutter/services.dart';

const macosReaderPageOperations = MethodChannel('jhentai/reader_page_operations');

/// A file revision includes sub-millisecond times and the device/inode, which
/// Dart's FileStat does not expose. The content ID also survives an atomic rename.
typedef ReaderPageFileStamp = ({String revision, String contentId});
typedef ReaderDecodedFile = ({String path, String revision});

/// Read the same descriptor that supplies the revision. Keep the regular
/// Flutter byte-loading path when the native reader is unavailable.
Future<({Uint8List bytes, ReaderPageFileStamp? stamp})> readReaderPageForDecode(File file) async {
  List<String>? handle;
  try {
    handle = await macosReaderPageOperations.invokeListMethod<String>('openForDecode', file.path);
  } on MissingPluginException {
    // Widget hosts and detached engines can still decode the original.
  } on PlatformException {
    // The regular file read can still succeed.
  }
  if (handle case [final id, final descriptorPath]) {
    ReaderPageFileStamp? stamp;
    Uint8List? bytes;
    try {
      bytes = await File(descriptorPath).readAsBytes();
    } on FileSystemException {
      // Fall back to the current path without attaching this handle's revision.
    } finally {
      try {
        final value = await macosReaderPageOperations.invokeListMethod<String>('finishDecode', id);
        if (value case [final revision, final contentId]) {
          stamp = (revision: revision, contentId: contentId);
        }
      } on MissingPluginException {
        // The engine detached during the read.
      } on PlatformException {
        // The pixels remain usable without a verified revision.
      }
    }
    if (bytes != null) {
      return (bytes: bytes, stamp: stamp);
    }
  }
  return (bytes: await file.readAsBytes(), stamp: null);
}

Future<List<ReaderPageFileStamp?>> readReaderPageFileStamps(List<String> paths) async {
  final values = await macosReaderPageOperations.invokeListMethod<Object?>('fileStamps', paths);
  return [
    for (final value in values ?? const [])
      if (value case [String revision, String contentId]) (revision: revision, contentId: contentId) else null,
  ];
}

Future<ReaderPageFileStamp?> tryReadReaderPageFileStamp(File file) async {
  try {
    return (await readReaderPageFileStamps([file.path])).firstOrNull;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}
