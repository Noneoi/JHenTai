import 'dart:io';

import 'package:flutter/services.dart';

const macosReaderPageOperations = MethodChannel('jhentai/reader_page_operations');

/// A file revision includes sub-millisecond times and the device/inode, which
/// Dart's FileStat does not expose. The content ID also survives an atomic rename.
typedef ReaderPageFileStamp = ({String revision, String contentId});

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
