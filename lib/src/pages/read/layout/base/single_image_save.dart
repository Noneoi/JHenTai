import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart';
import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart' show XmlStartElementEvent, parseEvents;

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
    try {
      return await _prepareImage(source, sourceName: basename(response.realUri.path), fileNameStem: fileNameStem, mediaType: mediaType);
    } on FormatException {
      final body = _decodeTextPrefix(await _readPrefix(source, 32 * 1024));
      if (mediaType == 'text/html' || (body.isNotEmpty && _looksLikeText(body))) {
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

const _imagePrefixLength = 4 * 1024;
const _fileTypeBox = 0x66747970; // ftyp
const _avifBrands = {'avif', 'avis', 'avio', 'MA1A', 'MA1B'};
const _heicBrands = {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'hevm', 'hevs'};
const _heifBrands = {'mif1', 'msf1'};

final _imageMimeTypes = MimeTypeResolver()..addMagicNumber([0x42, 0x4d], 'image/bmp');

const _imageTypesWithMagic = {
  'image/avif',
  'image/bmp',
  'image/gif',
  'image/heic',
  'image/heif',
  'image/jpeg',
  'image/png',
  'image/tiff',
  'image/webp',
};

final _binaryCharacters = RegExp(r'[\x00-\x08\x0B\x0E-\x1F]');
final _markupStart = RegExp(r'^\s*<[A-Za-z!?]');
final _textImageSignatures = {
  'image/x-portable-anymap': RegExp(r'^P[1-7]\s'),
  'image/x-portable-bitmap': RegExp(r'^P[14]\s'),
  'image/x-portable-graymap': RegExp(r'^P[25]\s'),
  'image/x-portable-pixmap': RegExp(r'^P[36]\s'),
  'image/x-xbitmap': RegExp(r'^\s*(?:/\*(?:[^*]|\*(?!/))*\*/\s*)*#define\s+\w+_width\s+\d+'),
  'image/x-xpixmap': RegExp(r'^\s*(?:/\*\s*XPM\s*\*/|!\s+XPM2\b)'),
};

Future<PreparedSingleImageSave> _prepareImage(File source, {required String sourceName, String? fileNameStem, String? mediaType}) async {
  final bytes = await _readPrefix(source, _imagePrefixLength);
  final declaredExtension = sourceName.startsWith('.') && extension(sourceName).isEmpty ? sourceName : extension(sourceName);
  final declaredType = lookupMimeType('image$declaredExtension');
  final hintedType = mediaType?.startsWith('image/') == true ? mediaType : declaredType;
  final header = ByteData.sublistView(bytes);
  final imageType = bytes.length >= 8 && header.getUint32(4) == _fileTypeBox
      ? _imageTypeFromFileTypeBox(header, await source.length())
      : _imageMimeTypes.lookup('', headerBytes: bytes) ?? _fallbackImageType(bytes, hintedType);
  if (imageType == null || !imageType.startsWith('image/')) {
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

String? _imageTypeFromFileTypeBox(ByteData header, int fileLength) {
  var boxLength = header.getUint32(0);
  var majorBrandOffset = 8;
  if (boxLength == 1 && header.lengthInBytes >= 16) {
    boxLength = header.getUint64(8);
    majorBrandOffset = 16;
  }
  final compatibleBrandsOffset = majorBrandOffset + 8; // Skip the minor version after the major brand.
  // The box must fit in the file and leave room for the image's other boxes.
  if (header.lengthInBytes < compatibleBrandsOffset || boxLength < compatibleBrandsOffset || boxLength % 4 != 0 || boxLength > fileLength - 8) {
    return null;
  }
  if (boxLength + 8 <= header.lengthInBytes) {
    final nextBoxLength = header.getUint32(boxLength);
    final remainingLength = fileLength - boxLength;
    if (nextBoxLength > remainingLength || (nextBoxLength > 1 && nextBoxLength < 8) || (nextBoxLength == 1 && remainingLength < 16)) {
      return null;
    }
  }

  final bytes = Uint8List.sublistView(header);
  final end = min(boxLength, bytes.length);
  final brands = {
    String.fromCharCodes(bytes, majorBrandOffset, majorBrandOffset + 4),
    for (var offset = compatibleBrandsOffset; offset + 4 <= end; offset += 4) String.fromCharCodes(bytes, offset, offset + 4),
  };
  // A codec-specific brand identifies the format even with a generic HEIF major brand.
  if (brands.any(_avifBrands.contains)) {
    return 'image/avif';
  }
  if (brands.any(_heicBrands.contains)) {
    return 'image/heic';
  }
  return brands.any(_heifBrands.contains) ? 'image/heif' : null;
}

String? _fallbackImageType(Uint8List bytes, String? hintedType) {
  if (bytes.isEmpty || hintedType == null || !hintedType.startsWith('image/') || _imageTypesWithMagic.contains(hintedType)) {
    return null;
  }
  final text = _decodeTextPrefix(bytes);
  // Keep the fallback for formats without binary magic. Text formats need an identifying prefix.
  if (!_looksLikeText(text)) {
    return hintedType;
  }
  final matches = hintedType == 'image/svg+xml' ? _hasSvgRoot(text) : _textImageSignatures[hintedType]?.hasMatch(text) == true;
  return matches ? hintedType : null;
}

bool _looksLikeText(String prefix) => !_binaryCharacters.hasMatch(prefix) || _markupStart.hasMatch(prefix);

bool _hasSvgRoot(String prefix) {
  try {
    for (final event in parseEvents(prefix, validateDocument: true)) {
      if (event is XmlStartElementEvent) {
        return event.localName == 'svg';
      }
    }
  } on XmlException {
    return false;
  }
  return false;
}

String _decodeTextPrefix(Uint8List bytes) {
  if (bytes.length >= 2) {
    final header = ByteData.sublistView(bytes);
    final endian = switch (header.getUint16(0)) {
      0xfeff => Endian.big,
      0xfffe => Endian.little,
      _ => null,
    };
    if (endian != null) {
      return String.fromCharCodes([
        for (var offset = 2; offset + 1 < bytes.length; offset += 2) header.getUint16(offset, endian),
      ]);
    }
  }
  return utf8.decode(bytes, allowMalformed: true);
}

Future<Uint8List> _readPrefix(File source, int length) async {
  final file = await source.open();
  try {
    return await file.read(length);
  } finally {
    await file.close();
  }
}
