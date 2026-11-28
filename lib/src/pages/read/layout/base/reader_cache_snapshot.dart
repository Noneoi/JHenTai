import 'dart:io';

import 'package:flutter/services.dart';

const _saveAsChannel = MethodChannel('jhentai/single_image_save_as');
// The 8 MiB Release sample saved time even on the first native call.
const _minimumCloneSize = 8 * 1024 * 1024;

/// Stages one reader-cache file in the private directory for the current save.
Future<bool> stageReaderCacheImage(File cache, File source) async {
  if (Platform.isMacOS) {
    final stat = await cache.stat();
    if (stat.type != FileSystemEntityType.file) {
      return false;
    }
    if (stat.size >= _minimumCloneSize && await _tryClone(cache, source)) {
      return true;
    }
  } else if (!await cache.exists()) {
    return false;
  }

  await cache.copy(source.path);
  return true;
}

Future<bool> _tryClone(File cache, File source) async {
  try {
    return await _saveAsChannel.invokeMethod<bool>('cloneCache', {'cachePath': cache.path, 'stagingPath': source.path}) == true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}
