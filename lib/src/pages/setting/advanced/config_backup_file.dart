import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:uuid/uuid.dart';

/// Mobile pickers write the supplied bytes. Desktop pickers only select a path.
Future<bool> saveConfigBackup(FilePicker picker, String name, String contents, {required bool mobile}) async {
  final bytes = utf8.encode(contents);
  final destination = await picker.saveFile(
    fileName: name,
    type: FileType.custom,
    allowedExtensions: ['json'],
    bytes: mobile ? bytes : null,
    lockParentWindow: true,
  );
  if (destination == null) {
    return false;
  }
  if (destination.isEmpty) {
    throw const FileSystemException('Missing backup destination');
  }
  if (mobile) {
    return true;
  }

  // Only replace the selected file after a complete, flushed write on the same volume.
  final staged = File(path.join(path.dirname(destination), '.jhentai-${const Uuid().v4()}.tmp'));
  await staged.create(exclusive: true);
  try {
    await staged.writeAsBytes(bytes, flush: true);
    if (!listEquals(bytes, await staged.readAsBytes())) {
      throw const FileSystemException('Incomplete backup');
    }
    final kind = await FileSystemEntity.type(destination, followLinks: false);
    if (kind != FileSystemEntityType.notFound && kind != FileSystemEntityType.file) {
      throw const FileSystemException('Expected a regular backup file');
    }
    await staged.rename(destination);
    return true;
  } catch (_) {
    try {
      await staged.delete();
    } on FileSystemException {
      // Keep the original failure. The destination must never be cleaned up here.
    }
    rethrow;
  }
}
