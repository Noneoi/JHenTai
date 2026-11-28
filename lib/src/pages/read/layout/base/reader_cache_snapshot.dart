import 'dart:io';

import 'package:flutter/services.dart';

import '../../../../utils/image_file_type.dart';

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

  try {
    await cache.copy(source.path);
  } on FileSystemException catch (error) {
    // File.copy can report the cache path for a staging error. Check the cache
    // itself only when the copy failed with a missing path or access error.
    final couldBeCacheMiss = error is PathNotFoundException || (Platform.isMacOS && error is PathAccessException);
    if (!couldBeCacheMiss || !await _cacheUnavailable(cache)) {
      rethrow;
    }
    await discardStagedReaderCacheImage(source);
    return false;
  }
  return true;
}

Future<bool> _cacheUnavailable(File cache) async {
  try {
    await readImageFileHeader(cache);
    return false;
  } on FileSystemException catch (error) {
    return error is PathNotFoundException || error is PathAccessException;
  }
}

Future<void> discardStagedReaderCacheImage(File source) async {
  try {
    await source.delete();
  } on PathNotFoundException {
    // A failed copy may have left no staged file.
  }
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
