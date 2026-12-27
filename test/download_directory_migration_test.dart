import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_directory_migration.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const album = '7 - Fixture';
  const archive = 'Archive - 8 - Frozen';
  const zip = 'ArchiveV2 - 8 - Frozen.zip';
  final page = p.join(album, '0.png');
  final nested = p.join(archive, 'super_resolution', '1.png');
  late Directory root, source, target;
  late _Store store;
  late Map<String, List<int>> copies;
  late String originalConfig;
  File at(Directory parent, String name) => File(p.join(parent.path, name));

  setUp(() async {
    final oldDb = appDb, oldLog = log, oldStore = localConfigService, oldPaths = pathService;
    final oldSettings = downloadSetting, oldGalleries = galleryDownloadService, oldArchives = archiveDownloadService;
    final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    root = await Directory.systemTemp.createTemp('jh-path-change-');
    source = Directory(p.join(root.path, 'old'))..createSync();
    target = Directory(p.join(root.path, 'next'))..createSync();
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    log = _Quiet();
    appDb = AppDb.forTesting(NativeDatabase.memory());
    localConfigService = store = _Store();
    galleryDownloadService = GalleryDownloadService();
    archiveDownloadService = ArchiveDownloadService();
    downloadSetting = DownloadSetting()
      ..downloadPath = source.path.obs
      ..defaultDownloadPath = target.path
      ..extraGalleryScanPath = <String>[].obs
      ..singleImageSavePath = 'sample'.obs;
    addTearDown(() async {
      await galleryDownloadService.shutdown();
      Get.reset();
      await appDb.close();
      downloadSetting = oldSettings;
      galleryDownloadService = oldGalleries;
      archiveDownloadService = oldArchives;
      appDb = oldDb;
      log = oldLog;
      localConfigService = oldStore;
      pathService = oldPaths;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
      await root.delete(recursive: true);
    });

    const stamp = '2026-01-01 00:00:00';
    final gallery = GalleryDownloadedData(
      gid: 7,
      token: 'gallery',
      title: 'Fixture',
      category: 'Manga',
      pageCount: 2,
      galleryUrl: 'https://example.invalid/gallery',
      publishTime: stamp,
      insertTime: stamp,
      downloadStatusIndex: DownloadStatus.paused.index,
      downloadOriginalImage: false,
      priority: 4,
      sortOrder: 0,
      groupName: 'sample',
      tags: '',
      sanitizedTitle: 'Fixture',
    );
    final task = ArchiveDownloadedData(
      gid: 8,
      token: 'archive',
      title: 'Original title',
      category: 'Manga',
      pageCount: 1,
      galleryUrl: 'https://example.invalid/archive',
      coverUrl: '',
      size: 3,
      publishTime: stamp,
      archiveStatusCode: ArchiveStatus.paused.code,
      archivePageUrl: 'https://example.invalid/zip',
      isOriginal: false,
      insertTime: stamp,
      sortOrder: 0,
      groupName: 'sample',
      tags: '',
      parseSource: 0,
      sanitizedTitle: 'Frozen',
    );
    await appDb.into(appDb.galleryDownloaded).insert(gallery);
    await appDb.into(appDb.archiveDownloaded).insert(task);
    await GalleryImageDao.insertImage(ImageData(
      gid: 7,
      serialNo: 0,
      url: 'https://example.invalid/page.jpg',
      path: p.join('old', page),
      imageHash: 'fixture',
      downloadStatusIndex: DownloadStatus.downloaded.index,
    ));
    originalConfig = downloadSetting.toConfigString();
    await store.write(configKey: ConfigEnum.downloadSetting, value: originalConfig);
    copies = {
      '.nomedia': [],
      page: List.generate(270013, (i) => i % 251),
      p.join(album, 'metadata'): utf8.encode(jsonEncode({'gallery': gallery.toJson(), 'images': '[]'})),
      p.join(archive, 'ametadata'): utf8.encode(jsonEncode(task.toJson())),
      nested: [1, 2, 3, 4],
      zip: ZipEncoder().encode(Archive()..addFile(ArchiveFile('1.png', 3, [4, 5, 6])))!,
      '$zip.jdtemp': [0, 1, 2, 3, 0, 4],
    };
    for (final entry in copies.entries) {
      at(source, entry.key)
        ..createSync(recursive: true)
        ..writeAsBytesSync(entry.value);
    }
    await galleryDownloadService.doInitBean();
    await archiveDownloadService.doInitBean();
    await galleryDownloadService.galleryDownloadInfos[7]!.ensureImagesLoaded();
  });

  void checkBytes(Directory dir) {
    for (final entry in copies.entries) {
      expect(listEquals(at(dir, entry.key).readAsBytesSync(), entry.value), isTrue, reason: entry.key);
    }
  }

  Future<void> checkOld() async {
    checkBytes(source);
    expect(downloadSetting.downloadPath.value, source.path);
    expect(await store.read(configKey: ConfigEnum.downloadSetting), originalConfig);
    expect((await GalleryImageDao.selectImage(7, 0))!.path, p.join('old', page));
    expect(galleryDownloadService.galleryDownloadInfos[7]!.imageAtSync(0)!.path, p.join('old', page));
  }

  test('copy verified pages, archive, partial and restorable album; keep originals, user files and unrelated names', () async {
    final restore = p.join('20 - Older', 'metadata');
    at(source, restore)
      ..createSync(recursive: true)
      ..writeAsStringSync('{"gallery":{"gid":20,"token":"old"}}');
    final skip = ['ArchiveV2 - 999 - Other.zip', p.join('3 - unrelated', 'mine.txt'), p.join(album, '.jhentai-download-busy.part')];
    for (final name in skip) {
      at(source, name)
        ..createSync(recursive: true)
        ..writeAsStringSync('keep');
    }
    at(target, 'JHenTaiTest').writeAsStringSync('mine');
    final existing = at(target, page)
      ..createSync(recursive: true)
      ..writeAsBytesSync(copies[page]!)
      ..setLastModifiedSync(DateTime(2001));
    await DownloadDirectoryMigration().change(target.path);
    checkBytes(source);
    checkBytes(target);
    expect(existing.lastModifiedSync().year, 2001);
    expect(at(target, restore).readAsBytesSync(), at(source, restore).readAsBytesSync());
    expect(at(target, 'JHenTaiTest').readAsStringSync(), 'mine');
    for (final name in skip) {
      expect(at(source, name).readAsStringSync(), 'keep');
      expect(at(target, name).existsSync(), isFalse);
    }
    expect(downloadSetting.downloadPath.value, target.path);
    expect(jsonDecode((await store.read(configKey: ConfigEnum.downloadSetting))!)['downloadPath'], target.path);
    expect((await GalleryImageDao.selectImage(7, 0))!.path, p.join('next', page));
    expect(galleryDownloadService.galleryDownloadInfos[7]!.imageAtSync(0)!.path, p.join('next', page));
  });

  test('a same-size different page aborts without overwriting and identical copies can be retried', () async {
    final conflict = [...copies[page]!]..last = 8;
    final file = at(target, page)
      ..createSync(recursive: true)
      ..writeAsBytesSync(conflict);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    await checkOld();
    expect(listEquals(file.readAsBytesSync(), conflict), isTrue);
    file.writeAsBytesSync(copies[page]!);
    await DownloadDirectoryMigration().change(target.path);
    checkBytes(target);
  });

  test('empty, missing, identical, parent and child selections cannot change or create the root', () async {
    final child = p.join(source.path, 'default');
    downloadSetting.defaultDownloadPath = child;
    for (final path in ['', p.join(root.path, 'gone'), source.path, root.path, p.join(source.path, album), child]) {
      await expectLater(DownloadDirectoryMigration().change(path, reset: path == child), throwsA(isA<FileSystemException>()));
    }
    expect(Directory(child).existsSync(), isFalse);
    await checkOld();
  });

  test('redirected parent, album, leaf or source link never reaches a different tree', () async {
    final outside = root.createTempSync('external-');
    final sentinel = at(outside, '1.png')..writeAsStringSync('mine');
    for (final (path, linkTo) in [
      (p.join(root.path, 'alias'), target.path),
      (p.join(target.path, zip), sentinel.path),
      (p.join(target.path, archive), outside.path),
      (p.join(source.path, album, 'linked'), outside.path),
    ]) {
      final link = Link(path)..createSync(linkTo);
      await expectLater(DownloadDirectoryMigration().change(path.endsWith('alias') ? path : target.path), throwsA(isA<FileSystemException>()));
      await checkOld();
      expect(sentinel.readAsStringSync(), 'mine');
      expect(link.targetSync(), linkTo);
      link.deleteSync();
    }
  }, skip: Platform.isWindows);

  for (final from in [true, false]) {
    test('an in-flight final ZIP copy at the ${from ? 'source' : 'destination'} blocks migration', () async {
      final file = at(from ? source : target, '$zip.jdcopy')..writeAsStringSync('still copying');
      await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
      await checkOld();
      expect(file.readAsStringSync(), 'still copying');
      file.renameSync(p.join(root.path, 'finished'));
      expect(await DownloadDirectoryMigration().change(target.path), isTrue);
      checkBytes(target);
    });
  }

  test('a final ZIP copy appearing before persistence cannot be adopted', () async {
    final file = at(target, '$zip.jdcopy');
    store.beforeSave = () async {
      file.writeAsStringSync('another transfer');
    };
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    expect(file.readAsStringSync(), 'another transfer');
    await checkOld();
  });

  test('a linked ancestor or an unexpected resume file blocks handoff', () async {
    final alias = Link(p.join(root.path, 'shortcut'))..createSync(target.path);
    final actual = Directory(p.join(target.path, 'child'))..createSync();
    await expectLater(DownloadDirectoryMigration().change(p.join(alias.path, 'child')), throwsA(isA<FileSystemException>()));
    expect(await actual.list().isEmpty, isTrue);
    at(source, '$zip.jdtemp').deleteSync();
    copies.remove('$zip.jdtemp');
    final foreign = at(target, '$zip.jdtemp')..writeAsStringSync('not ours');
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    expect(foreign.readAsStringSync(), 'not ours');
    await checkOld();
  }, skip: Platform.isWindows);

  for (final full in [true, false]) {
    test('${full ? 'a full disk' : 'silent corruption'} on the second chunk cannot publish the page or change the root', () async {
      final failure = _FaultyDisk(full);
      final attempt = IOOverrides.runWithIOOverrides(() => DownloadDirectoryMigration().change(target.path), failure);
      final error = isA<FileSystemException>();
      await expectLater(attempt, throwsA(full ? error.having((e) => e.osError?.errorCode, 'errno', 28) : error));
      expect(failure.fired, isTrue);
      await checkOld();
      expect(at(target, page).existsSync(), isFalse);
      expect(await target.list(recursive: true).any((file) => file.path.endsWith('.part')), isFalse);
      await DownloadDirectoryMigration().change(target.path);
      checkBytes(target);
    });
  }

  for (final lateResume in [false, true]) {
    test('never replace or adopt a ${lateResume ? 'resume file' : 'file'} created during the copy', () async {
      if (lateResume) {
        at(source, '$zip.jdtemp').deleteSync();
        copies.remove('$zip.jdtemp');
      }
      final foreign = at(target, lateResume ? '$zip.jdtemp' : '.nomedia');
      final parent = Zone.current;
      var created = false;
      final attempt = IOOverrides.runZoned(() => DownloadDirectoryMigration().change(target.path),
          createFile: (path) => parent.run(() {
                if (!created && path.endsWith('.part') && (!lateResume || p.basename(p.dirname(path)) == album)) {
                  foreign.writeAsStringSync('mine');
                  created = true;
                }
                return File(path);
              }));
      await expectLater(attempt, throwsA(isA<FileSystemException>()));
      expect(created, isTrue);
      expect(foreign.readAsStringSync(), 'mine');
      await checkOld();
    });
  }

  test('a replacement archive in SQLite cannot inherit the previous task files', () async {
    await appDb.customStatement("UPDATE archive_downloaded_v2 SET token = 'new' WHERE gid = 8");
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
    await checkOld();
    expect((await appDb.select(appDb.archiveDownloaded).getSingle()).token, 'new');
  });

  test('a changed nested file after verification prevents a stale commit', () async {
    store.beforeSave = () => at(target, nested).writeAsBytes([4, 3, 2, 1]);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    expect(at(target, nested).readAsBytesSync(), [4, 3, 2, 1]);
    await checkOld();
  });

  test('a foreign task marker is not adopted or copied from a coincidentally matching name', () async {
    final name = p.join(archive, 'ametadata');
    copies[name] = utf8.encode('{"gid":8,"token":"different"}');
    at(source, name).writeAsBytesSync(copies[name]!);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    expect(at(target, nested).existsSync(), isFalse);
    await checkOld();
  });

  test('a stored page outside the copied album cannot be redirected to a non-existent file', () async {
    final previous = p.join('old', 'other', '0.webp');
    final original = at(root, previous)
      ..createSync(recursive: true)
      ..writeAsStringSync('other');
    await appDb.customStatement('UPDATE image SET path = ? WHERE gid = 7', [previous]);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    expect(downloadSetting.downloadPath.value, source.path);
    expect(await store.read(configKey: ConfigEnum.downloadSetting), originalConfig);
    expect((await GalleryImageDao.selectImage(7, 0))!.path, previous);
    expect(original.readAsStringSync(), 'other');
    checkBytes(source);
  });

  test('a newer root stored by another window wins without publishing this selection', () async {
    final other = jsonEncode({'downloadPath': p.join(root.path, 'other')});
    await store.write(configKey: ConfigEnum.downloadSetting, value: other);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
    expect(downloadSetting.downloadPath.value, source.path);
    expect(await store.read(configKey: ConfigEnum.downloadSetting), other);
    expect((await GalleryImageDao.selectImage(7, 0))!.path, p.join('old', page));
    checkBytes(source);
  });

  test('configuration refusal cannot publish a root and a verified retry succeeds', () async {
    await appDb.customStatement('CREATE TRIGGER refuse_config BEFORE UPDATE ON local_config BEGIN SELECT RAISE(IGNORE); END');
    final roots = <String>[];
    final listener = ever(downloadSetting.downloadPath, roots.add);
    addTearDown(listener.dispose);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
    expect(roots, isEmpty);
    await checkOld();
    await appDb.customStatement('DROP TRIGGER refuse_config');
    await DownloadDirectoryMigration().change(target.path);
    expect(roots, [target.path]);
    checkBytes(target);
  });

  test('silent database refusal or deferred COMMIT failure rolls back the path and every image row', () async {
    await appDb.customStatement('CREATE TRIGGER ignore_move BEFORE UPDATE OF path ON image BEGIN SELECT RAISE(IGNORE); END');
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
    await checkOld();
    await appDb.customStatement('DROP TRIGGER ignore_move');
    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('CREATE TABLE reject_move (gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
    await appDb.customStatement('CREATE TRIGGER fail_move AFTER UPDATE OF path ON image BEGIN INSERT INTO reject_move VALUES (-1); END');
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<Exception>()));
    await checkOld();
    await appDb.customStatement('DROP TRIGGER fail_move');
    await DownloadDirectoryMigration().change(target.path);
    checkBytes(target);
  });

  test('moving the target while saving leaves the old root published and the replacement untouched', () async {
    store.beforeSave = () async {
      target.renameSync(p.join(root.path, 'parked'));
      target.createSync();
      at(target, 'mine').writeAsStringSync('keep');
    };
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsA(isA<FileSystemException>()));
    await checkOld();
    expect(at(target, 'mine').readAsStringSync(), 'keep');
  });

  test('reject competing changes and serialize an unrelated setting with the committed root', () async {
    final saving = Completer<void>(), release = Completer<void>();
    store.beforeSave = () {
      saving.complete();
      return release.future;
    };
    final stale = DownloadDirectoryMigration();
    final move = DownloadDirectoryMigration().change(target.path);
    await Future.any([saving.future, move]);
    expect(downloadSetting.downloadPath.value, source.path);
    final edit = downloadSetting.saveMaximum(5);
    try {
      await expectLater(DownloadDirectoryMigration().change(root.path), throwsStateError);
    } finally {
      release.complete();
    }
    await Future.wait([move, edit]);
    await expectLater(stale.change(source.path), throwsStateError);
    final stored = jsonDecode((await store.read(configKey: ConfigEnum.downloadSetting))!);
    expect(stored['maximum'], 5);
    expect(stored['downloadPath'], target.path);
  });
}

final class _FaultyDisk extends IOOverrides {
  _FaultyDisk(this.full);

  final bool full;
  final original = Zone.current;
  bool fired = false;

  @override
  File createFile(String path) {
    final file = original.run(() => File(path));
    if (!fired && (path.startsWith('/dev/fd/') || path.endsWith('.part'))) {
      return _WriteFault(file, this);
    }
    return file;
  }
}

class _WriteFault implements File {
  _WriteFault(this.file, this.disk);

  final File file;
  final _FaultyDisk disk;

  @override
  void createSync({bool recursive = false, bool exclusive = false}) => file.createSync(recursive: recursive, exclusive: exclusive);
  @override
  void deleteSync({bool recursive = false}) => file.deleteSync(recursive: recursive);
  @override
  String resolveSymbolicLinksSync() => file.resolveSymbolicLinksSync();
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    final handle = file.openSync(mode: mode);
    return mode == FileMode.read ? handle : _FaultyWriter(handle, disk);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FaultyWriter implements RandomAccessFile {
  _FaultyWriter(this.file, this.disk);

  final RandomAccessFile file;
  final _FaultyDisk disk;

  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) async {
    if (!disk.fired && file.lengthSync() > 0) {
      disk.fired = true;
      if (disk.full) {
        throw FileSystemException('Synthetic full disk', file.path, const OSError('ENOSPC', 28));
      }
      buffer = [...buffer]..[start] ^= 1;
    }
    return file.writeFrom(buffer, start, end);
  }

  @override
  int lengthSync() => file.lengthSync();
  @override
  Future<RandomAccessFile> flush() => file.flush();
  @override
  Future<void> close() => file.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Store extends LocalConfigService {
  Future<void> Function()? beforeSave;

  @override
  Future<LocalConfigSnapshot?> replaceSnapshot(ConfigEnum configKey, LocalConfigSnapshot? expected, String value) async {
    await beforeSave?.call();
    return super.replaceSnapshot(configKey, expected, value);
  }
}

class _Quiet extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
