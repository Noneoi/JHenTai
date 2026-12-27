import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart';

typedef _NaturalSortPart = (String, int?);

class FileUtil {
  static const galleryDownloadStagingPrefix = '.jhentai-download-';
  static final RegExp _galleryPathPattern = RegExp(r'\d+ - .*');
  static final RegExp _archivePathPattern = RegExp(r'Archive - \d+ - .*');
  static final RegExp _naturalSortPattern = RegExp(r'(\d+|\D+)');

  static bool hasLinkedParent(String path) {
    var parent = dirname(path);
    while (true) {
      final next = dirname(parent);
      if (next == parent) {
        return false;
      }
      // System aliases used by application containers and temporary directories.
      if (((Platform.isMacOS || Platform.isIOS) && (parent == '/var' || parent == '/tmp')) || (Platform.isAndroid && parent == '/sdcard')) {
        return false;
      }
      if (FileSystemEntity.typeSync(parent, followLinks: false) == FileSystemEntityType.link) {
        return true;
      }
      parent = next;
    }
  }

  static bool isImageExtension(String path) {
    String s = path.toLowerCase();
    return s.endsWith('.jpg') || s.endsWith('.png') || s.endsWith('.gif') || s.endsWith('.jpeg') || s.endsWith('.webp');
  }

  static bool isJHenTaiGalleryDirectory(Directory directory) {
    return _galleryPathPattern.hasMatch(directory.path) || _archivePathPattern.hasMatch(directory.path);
  }

  static bool isJHenTaiFile(File file) {
    final name = basename(file.path);
    if (name.endsWith('.part') && (name.startsWith(galleryDownloadStagingPrefix) || name.startsWith('._$galleryDownloadStagingPrefix'))) {
      return false;
    }
    return name == '.nomedia' || _galleryPathPattern.hasMatch(file.parent.path) || _archivePathPattern.hasMatch(file.parent.path);
  }

  static int naturalCompareFile(File aFile, File bFile) {
    return naturalCompare(basenameWithoutExtension(aFile.path), basenameWithoutExtension(bFile.path));
  }

  static int naturalCompare(String a, String b) {
    List<RegExpMatch> aParts = _naturalSortPattern.allMatches(a).toList();
    List<RegExpMatch> bParts = _naturalSortPattern.allMatches(b).toList();

    var minParts = aParts.length < bParts.length ? aParts.length : bParts.length;

    for (var i = 0; i < minParts; i++) {
      String aPart = aParts[i].group(0)!;
      String bPart = bParts[i].group(0)!;

      if (aPart == bPart) {
        continue;
      }

      final order = _compareNaturalPart(aPart, bPart, int.tryParse(aPart), int.tryParse(bPart));
      if (order != 0) {
        return order;
      }
    }

    return aParts.length - bParts.length;
  }

  /// Reuses lazily prepared keys over one scan or sort. [sortText] must return
  /// the same comparison text for a given input within that scope.
  static Comparator<String> cachedNaturalComparator([String Function(String)? sortText]) {
    final keys = <String, List<_NaturalSortPart>>{};
    List<_NaturalSortPart> keyFor(String value) => keys[value] ??= _naturalSortKey(sortText == null ? value : sortText(value));
    return (a, b) => _compareNaturalParts(keyFor(a), keyFor(b));
  }

  static List<_NaturalSortPart> _naturalSortKey(String value) {
    // Match the original \d and \D runs. Only ASCII digits form a number run.
    final parts = <_NaturalSortPart>[];
    var start = 0;
    while (start < value.length) {
      final first = value.codeUnitAt(start);
      final isDigitRun = first >= 0x30 && first <= 0x39;
      var end = start + 1;
      while (end < value.length) {
        final next = value.codeUnitAt(end);
        if ((next >= 0x30 && next <= 0x39) != isDigitRun) {
          break;
        }
        end++;
      }
      final text = value.substring(start, end);
      parts.add((text, isDigitRun ? int.tryParse(text) : null));
      start = end;
    }
    return parts;
  }

  static int _compareNaturalParts(List<_NaturalSortPart> aParts, List<_NaturalSortPart> bParts) {
    final minParts = aParts.length < bParts.length ? aParts.length : bParts.length;
    for (var i = 0; i < minParts; i++) {
      final (aPart, aNum) = aParts[i];
      final (bPart, bNum) = bParts[i];
      if (aPart == bPart) {
        continue;
      }
      final order = _compareNaturalPart(aPart, bPart, aNum, bNum);
      if (order != 0) {
        return order;
      }
    }

    return aParts.length - bParts.length;
  }

  static int _compareNaturalPart(String aPart, String bPart, int? aNum, int? bNum) {
    if (aNum != null && bNum != null && aNum - bNum != 0) {
      return aNum - bNum;
    }
    return aPart.compareTo(bPart);
  }

  static Future<String> computeSha1Hash(File file) {
    return file.readAsBytes().then((bytes) {
      return sha1.convert(bytes).toString();
    });
  }

  /// Truncates [title] so that its UTF-8 encoded length does not exceed
  /// [maxBytes], always cutting at a code-point boundary so the result is
  /// always valid UTF-8. [maxBytes] covers the title portion only; the caller
  /// is responsible for subtracting the byte length of any surrounding prefix
  /// or suffix before passing [maxBytes].
  static String truncateTitleToBytes(String title, int maxBytes) {
    List<int> bytes = utf8.encode(title);
    if (bytes.length <= maxBytes) {
      return title;
    }
    int end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end)).trim();
  }
}
