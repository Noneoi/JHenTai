import 'dart:convert';
import 'dart:io';

import 'package:get_storage/get_storage.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/darwin_file.dart';
import 'package:jhentai/src/utils/file_publication.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart';

import 'jh_service.dart';

StorageService storageService = StorageService();

class StorageService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String storageFileName = 'jhentai';

  // This store only supplies pre-SQLite upgrades. A normal launch needs a
  // single read and must not open a writer just to find out what is present.
  late final Map<String, dynamic> _values;
  String? _writableRoot;
  late final _storage = GetStorage(storageFileName, _writableRoot!);

  @override
  Future<void> doInitBean() async {
    migrateOldConfigFile();
    final root = _root();
    final primary = _checkedFile(root, 'gs');
    final backup = _checkedFile(root, 'bak');
    final current = primary == null ? null : await _decode(primary);
    if (current != null || (primary == null && backup == null)) {
      _values = current ?? {};
      _writableRoot = root;
      return;
    }

    // GetStorage flushes its empty initial map to both files if the primary
    // is missing or empty. Keep a recovery snapshot read-only on disk.
    final recovered = backup == null ? null : await _decode(backup);
    if (recovered == null) {
      throw const FormatException('Unreadable legacy settings');
    }
    _values = recovered;
  }

  static Future<Map<String, dynamic>?> _decode(File file) async {
    try {
      final contents = jsonDecode(utf8.decode(await file.readAsBytes()));
      return contents is Map<String, dynamic> ? contents : null;
    } on FormatException {
      return null;
    }
  }

  static String _root() {
    final root = pathService.getVisibleDir();
    if (!isAbsolute(root.path) || split(root.path).contains('..') || FileUtil.hasLinkedParent(root.path) ||
        FileSystemEntity.typeSync(root.path, followLinks: false) != FileSystemEntityType.directory) {
      throw const FileSystemException('Legacy settings directory unavailable');
    }
    return root.resolveSymbolicLinksSync();
  }

  static File? _checkedFile(String root, String extension) {
    final file = File(join(root, '$storageFileName.$extension'));
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return null;
    }
    if (type != FileSystemEntityType.file) {
      throw const FileSystemException('Unsafe legacy settings file');
    }
    if (Platform.isMacOS) {
      DarwinFile.stamp(file.path, singleLink: true);
    }
    return file;
  }

  @override
  Future<void> doAfterBeanReady() async {}

  // Alias changes made to a backup are only needed by this upgrade pass.
  // The durable destination is SQLite, not the sole surviving backup.
  Future<void> write(String key, dynamic value) async {
    if (_writableRoot != null) {
      await _storage.initStorage;
      await _storage.write(key, value);
    }
    _values[key] = value;
  }

  T? read<T>(String key) => _values[key] as T?;

  T getKeys<T>() => _values.keys as T;

  Future<void> remove(String key) async {
    if (_writableRoot != null) {
      await _storage.initStorage;
      await _storage.remove(key);
    }
    _values.remove(key);
  }

  // A current backup may be the only usable copy of the newer settings.
  // Do not mix it with an older primary file, or vice versa.
  void migrateOldConfigFile() {
    final root = _root();
    const parts = ['gs', 'bak'];
    String target(String suffix) => join(root, '$storageFileName.$suffix');
    if (parts.any((suffix) => FileSystemEntity.typeSync(target(suffix), followLinks: false) != FileSystemEntityType.notFound)) {
      return;
    }
    for (final suffix in parts) {
      final old = join(root, '.GetStorage.$suffix');
      if (FileSystemEntity.typeSync(old, followLinks: false) == FileSystemEntityType.file) {
        publishFileExclusively(old, target(suffix));
      }
    }
  }
}
