import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart';

import '../../../../exception/eh_image_exception.dart';
import '../../../../model/gallery_image.dart';
import '../../../../network/eh_request.dart';
import '../../../../service/gallery_download/eh_image_exception_matcher.dart';
import '../../../../service/path_service.dart';

class PreparedSingleImageSave {
  const PreparedSingleImageSave({required this.fileName, required this.sourcePath});

  final String fileName;
  final String sourcePath;
}

Future<PreparedSingleImageSave> prepareLocalSingleImageSave(File source, {String? fileNameStem}) {
  return _prepareImage(source, sourceName: basename(source.path), fileNameStem: fileNameStem);
}

/// Online files live until the caller finishes using the source, including the save panel.
Future<T> withPreparedOnlineSingleImageSave<T>({
  required String url,
  required String fileNameStem,
  required Future<T> Function(PreparedSingleImageSave image) use,
  Future<String?> Function()? refreshOriginalUrl,
}) async {
  final temporaryDirectory = await pathService.tempDir.createTemp('jhentai-image-save-');
  final source = File(join(temporaryDirectory.path, 'image'));
  try {
    final image =
        refreshOriginalUrl == null ? await _prepareResampled(source, url, fileNameStem) : await _prepareOriginal(source, url, fileNameStem, refreshOriginalUrl);
    return await use(image);
  } finally {
    await temporaryDirectory.delete(recursive: true);
  }
}

Future<PreparedSingleImageSave> _prepareResampled(File source, String url, String fileNameStem) async {
  final sourceName = basename(Uri.parse(url).path);
  final displayUrl = galleryImageDisplayUrl(url);
  for (final cacheUrl in {displayUrl, url}) {
    final cache = File(join(pathService.tempDir.path, cacheImageFolderName, keyToMd5(cacheUrl)));
    if (!await cache.exists()) {
      continue;
    }
    try {
      await cache.copy(source.path);
      return await _prepareImage(source, sourceName: sourceName, fileNameStem: fileNameStem);
    } on PathNotFoundException {
      // The reader's cache can be cleared while an image is being saved.
    } on FormatException {
      // Fetch a fresh copy if the cached response had no usable image data.
    }
  }

  final bytes = await getNetworkImageData(displayUrl, useCache: false);
  if (bytes == null) {
    throw StateError('Could not load the online image');
  }
  await source.writeAsBytes(bytes);
  return _prepareImage(source, sourceName: sourceName, fileNameStem: fileNameStem);
}

Future<PreparedSingleImageSave> _prepareOriginal(File source, String url, String fileNameStem, Future<String?> Function() refreshOriginalUrl) async {
  var downloadUrl = url;
  for (var attempt = 0;; attempt++) {
    final response = await ehRequest.download<Response<dynamic>>(url: downloadUrl, path: source.path);
    final mediaType = response.headers.value(Headers.contentTypeHeader)?.split(';').first.trim().toLowerCase();
    if (mediaType != 'text/html') {
      return _prepareImage(source, sourceName: basename(response.realUri.path), fileNameStem: fileNameStem, mediaType: mediaType);
    }

    final body = await _readPrefix(source, 32 * 1024);
    final exception = EHImageExceptionMatcher.match(utf8.decode(body, allowMalformed: true));
    if (exception?.type == EHImageExceptionType.peakHours) {
      throw exception!;
    }
    if (attempt == 0 && exception?.operation == EHImageExceptionAfterOperation.reParse) {
      final refreshed = await refreshOriginalUrl();
      if (refreshed != null) {
        downloadUrl = refreshed;
        continue;
      }
    }
    throw const FormatException('The original image request returned HTML');
  }
}

const _fileTypeBoxMask = [0, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255];

final _imageMimeTypes = MimeTypeResolver()
  ..addMagicNumber([0x42, 0x4d], 'image/bmp')
  ..addMagicNumber([0, 0, 0, 0, ...'ftypavif'.codeUnits], 'image/avif', mask: _fileTypeBoxMask)
  ..addMagicNumber([0, 0, 0, 0, ...'ftypavis'.codeUnits], 'image/avif', mask: _fileTypeBoxMask);

const _imageTypesWithMagic = {'image/bmp', 'image/gif', 'image/jpeg', 'image/png', 'image/tiff', 'image/webp'};

Future<PreparedSingleImageSave> _prepareImage(File source, {required String sourceName, String? fileNameStem, String? mediaType}) async {
  final bytes = await _readPrefix(source, _imageMimeTypes.magicNumbersMaxLength);
  final declaredExtension = sourceName.startsWith('.') && extension(sourceName).isEmpty ? sourceName : extension(sourceName);
  final declaredType = lookupMimeType('image$declaredExtension');
  final detectedType = _imageMimeTypes.lookup('', headerBytes: bytes);
  final imageType = detectedType ?? (mediaType?.startsWith('image/') == true ? mediaType : declaredType);
  if (bytes.isEmpty || imageType == null || !imageType.startsWith('image/') || (detectedType == null && _imageTypesWithMagic.contains(imageType))) {
    throw const FormatException('Could not identify the image format');
  }

  final imageExtension = declaredType == imageType ? declaredExtension : extensionFromMime(imageType);
  if (imageExtension == null) {
    throw const FormatException('Could not find an extension for the image format');
  }

  final sourceStem = sourceName.substring(0, sourceName.length - declaredExtension.length);
  final stem = fileNameStem ?? (sourceStem.isEmpty ? 'image' : sourceStem);
  final suffix = imageExtension.startsWith('.') ? imageExtension : '.$imageExtension';
  return PreparedSingleImageSave(fileName: '$stem$suffix', sourcePath: source.path);
}

Future<List<int>> _readPrefix(File source, int length) async {
  final file = await source.open();
  try {
    return await file.read(length);
  } finally {
    await file.close();
  }
}
