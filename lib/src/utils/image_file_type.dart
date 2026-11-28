import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mime/mime.dart';
import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart' show XmlStartElementEvent, parseEvents;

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

/// Type hints are optional and enable the single-image save fallback for
/// formats without a recognized signature.
String? identifyImageFileType(Uint8List bytes, {required int fileLength, String? hintedType}) {
  final header = ByteData.sublistView(bytes);
  final type = bytes.length >= 8 && header.getUint32(4) == _fileTypeBox
      ? _imageTypeFromFileTypeBox(header, fileLength)
      : _imageMimeTypes.lookup('', headerBytes: bytes) ??
          (_hasTgaHeader(header, fileLength) ? 'image/x-tga' : _fallbackImageType(bytes, hintedType));
  return type?.startsWith('image/') == true ? type : null;
}

Future<({Uint8List bytes, int length})> readImageFileHeader(File source) async {
  final file = await source.open();
  try {
    return (bytes: await file.read(_imagePrefixLength), length: await file.length());
  } finally {
    await file.close();
  }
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

// Older TGA files have no fixed signature. Check the header fields and the
// minimum data size so a filename or media type is unnecessary.
bool _hasTgaHeader(ByteData header, int fileLength) {
  const headerLength = 18;
  if (header.lengthInBytes < headerLength) {
    return false;
  }

  final colorMapType = header.getUint8(1);
  final imageType = header.getUint8(2);
  final pixelDepth = header.getUint8(16);
  final validPixelDepth = switch (imageType) {
    1 || 9 => colorMapType == 1 && (pixelDepth == 8 || pixelDepth == 16),
    2 || 10 => const {15, 16, 24, 32}.contains(pixelDepth),
    3 || 11 => pixelDepth == 8 || pixelDepth == 16,
    _ => false,
  };
  final colorCount = header.getUint16(5, Endian.little);
  final colorDepth = header.getUint8(7);
  final validColorMap = switch (colorMapType) {
    0 => header.getUint16(3, Endian.little) == 0 && colorCount == 0 && colorDepth == 0,
    1 => colorCount > 0 && const {15, 16, 24, 32}.contains(colorDepth),
    _ => false,
  };
  final pixelCount = header.getUint16(12, Endian.little) * header.getUint16(14, Endian.little);
  if (!validPixelDepth || !validColorMap || pixelCount == 0) {
    return false;
  }

  final dataOffset = headerLength + header.getUint8(0) + colorCount * ((colorDepth + 7) ~/ 8);
  final pixelBytes = (pixelDepth + 7) ~/ 8;
  // An RLE packet has a control byte and at least one pixel for up to 128 pixels.
  final minimumDataLength = imageType < 9 ? pixelCount * pixelBytes : ((pixelCount + 127) ~/ 128) * (1 + pixelBytes);
  return fileLength >= dataOffset + minimumDataLength;
}

String? _fallbackImageType(Uint8List bytes, String? hintedType) {
  if (bytes.isEmpty || hintedType == null || !hintedType.startsWith('image/') || _imageTypesWithMagic.contains(hintedType)) {
    return null;
  }
  final text = decodeImageTextPrefix(bytes);
  // Keep the fallback for formats without binary magic. Text formats need an identifying prefix.
  if (!looksLikeImageText(text)) {
    return hintedType;
  }
  final matches = hintedType == 'image/svg+xml' ? _hasSvgRoot(text) : _textImageSignatures[hintedType]?.hasMatch(text) == true;
  return matches ? hintedType : null;
}

bool looksLikeImageText(String prefix) => !_binaryCharacters.hasMatch(prefix) || _markupStart.hasMatch(prefix);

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

String decodeImageTextPrefix(Uint8List bytes) {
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
