import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Synthetic one-process stand-in for the reader's file handles and stamps.
Future<Object?> readerFileOperation(MethodCall call) async {
  String? revision(String path) {
    final file = File(path);
    return file.existsSync() ? base64Encode(file.readAsBytesSync()) : null;
  }

  switch (call.method) {
    case 'fileStamps':
      return [
        for (final path in (call.arguments as List).cast<String>())
          if (revision(path) case final stamp?) [stamp, stamp] else null,
      ];
    case 'openForDecode':
      final path = call.arguments as String;
      final stamp = revision(path);
      return stamp == null ? null : [stamp, path];
    case 'finishDecode':
      return [call.arguments, call.arguments];
    default:
      throw UnsupportedError(call.method);
  }
}
