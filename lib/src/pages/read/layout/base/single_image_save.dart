import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:mime/mime.dart';
import 'package:path/path.dart';

import '../../../../exception/eh_image_exception.dart';
import '../../../../model/gallery_image.dart';
import '../../../../network/eh_request.dart';
import '../../../../service/gallery_download/eh_image_exception_matcher.dart';
import '../../../../service/path_service.dart';
import '../../../../utils/image_file_type.dart';
import 'reader_cache_snapshot.dart';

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
    try {
      if (!await stageReaderCacheImage(cache, source)) {
        continue;
      }
      return await _prepareImage(source, sourceName: sourceName, fileNameStem: fileNameStem);
    } on PathNotFoundException {
      // The reader's cache can be cleared while an image is being saved.
    } on FormatException {
      // Fetch a fresh copy if the cached response had no usable image data.
    } on FileSystemException {
      if (!Platform.isMacOS) {
        rethrow;
      }
      // An unreadable or replaced cache file may still have a usable network copy.
    }
    if (Platform.isMacOS) {
      try {
        await source.delete();
      } on PathNotFoundException {
        // A failed cache attempt may not have created a staged file.
      }
    }
  }

  await _writeResampledImage(source, displayUrl);
  return _prepareImage(source, sourceName: sourceName, fileNameStem: fileNameStem);
}

Future<void> _writeResampledImage(File source, String url) async {
  final uri = Uri.base.resolve(url);
  final response = await _getResampledResponse(url, uri);
  final body = response.compressionState == HttpClientResponseCompressionState.compressed ? gzip.decoder.bind(response) : response;
  final contents = body.handleError((Object error) => throw _resampledRequestError(url, error));

  RandomAccessFile? output;
  try {
    await for (final chunk in contents) {
      if (chunk.isNotEmpty) {
        output ??= await source.open(mode: FileMode.write);
        await output.writeFrom(chunk);
      }
    }
  } finally {
    await output?.close();
  }
  if (output == null) {
    throw StateError('NetworkImage is an empty file: $uri');
  }
}

Future<HttpClientResponse> _getResampledResponse(String url, Uri uri) async {
  final provider = ExtendedNetworkImageProvider(url);
  try {
    // Reuse the reader's proxy and redirect handling and its retry policy up
    // through the response headers.
    final response = await RetryHelper.tryRun<HttpClientResponse>(
      () async {
        final HttpClient client = ExtendedNetworkImageProvider.httpClient;
        final request = await client.getUrl(uri);
        return request.close();
      },
      retries: provider.retries,
      timeRetry: provider.timeRetry,
    );
    if (response != null && response.statusCode == HttpStatus.ok) {
      return response;
    }
    await response?.drain<void>();
  } catch (error) {
    throw _resampledRequestError(url, error);
  }
  throw StateError('Could not load the online image');
}

StateError _resampledRequestError(String url, Object error) {
  if (error is OperationCanceledError) {
    debugPrintSynchronously('User cancel request $url.');
    return StateError('User cancel request $url.');
  }
  debugPrintSynchronously(error.toString());
  return StateError('Could not load the online image');
}

Future<PreparedSingleImageSave> _prepareOriginal(File source, String url, String fileNameStem, Future<String?> Function() refreshOriginalUrl) async {
  var downloadUrl = url;
  for (var attempt = 0;; attempt++) {
    final response = await ehRequest.download<Response<dynamic>>(url: downloadUrl, path: source.path);
    final mediaType = response.headers.value(Headers.contentTypeHeader)?.split(';').first.trim().toLowerCase();
    try {
      return await _prepareImage(source, sourceName: basename(response.realUri.path), fileNameStem: fileNameStem, mediaType: mediaType);
    } on FormatException {
      final body = decodeImageTextPrefix(await _readPrefix(source, 32 * 1024));
      if (mediaType == 'text/html' || (body.isNotEmpty && looksLikeImageText(body))) {
        final exception = EHImageExceptionMatcher.match(body);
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
      }
      rethrow;
    }
  }
}

Future<PreparedSingleImageSave> _prepareImage(File source, {required String sourceName, String? fileNameStem, String? mediaType}) async {
  final header = await readImageFileHeader(source);
  final declaredExtension = sourceName.startsWith('.') && extension(sourceName).isEmpty ? sourceName : extension(sourceName);
  final declaredType = lookupMimeType('image$declaredExtension');
  final hintedType = mediaType?.startsWith('image/') == true ? mediaType : declaredType;
  final imageType = identifyImageFileType(header.bytes, fileLength: header.length, hintedType: hintedType);
  if (imageType == null) {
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

Future<Uint8List> _readPrefix(File source, int length) async {
  final file = await source.open();
  try {
    return await file.read(length);
  } finally {
    await file.close();
  }
}
