import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_directory_migration.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/archive_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  const gid = 17;
  const archiveType = SuperResolutionType.archive;
  const temporaryPage = Value('https://example.invalid/session');
  const temporaryUrl = Value('https://example.invalid/temporary.zip');
  final row = ArchiveDownloadedData(
    gid: gid,
    token: 'fixture',
    title: 'Synthetic',
    category: 'Manga',
    pageCount: 1,
    galleryUrl: 'https://example.invalid/gallery',
    coverUrl: '',
    size: 3,
    publishTime: '2000-01-01 00:00:00',
    archiveStatusCode: ArchiveStatus.completed.code,
    archivePageUrl: 'https://example.invalid/archive',
    isOriginal: false,
    insertTime: '2000-01-01 00:00:00',
    sortOrder: 0,
    groupName: 'Saved',
    tags: '',
    parseSource: 0,
    sanitizedTitle: 'Demo',
  );
  late Directory root;
  late Directory downloads;
  late Directory folder;
  late File zip;
  late File partial;
  late File page;
  late ArchiveDownloadService service;
  late ArchiveDownloadInfo info;
  late SuperResolutionInfo upscale;
  late AppDb peer;
  late Future<void> Function() verifyRestore;

  setUp(() async {
    final previousDb = appDb;
    final previousPath = pathService;
    final previousSettings = downloadSetting;
    final previousLog = log;
    final previousUpscale = superResolutionService;
    final previousRequests = ehRequest;
    ehRequest = _Offline();
    root = await Directory.systemTemp.createTemp('jhentai-archive-deletion-');
    downloads = Directory(path.join(root.path, 'downloads'))..createSync();
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    log = _SilentLog();
    final database = File(path.join(root.path, 'sample.sqlite'));
    appDb = AppDb.forTesting(NativeDatabase(database));
    peer = AppDb.forTesting(NativeDatabase(database));
    superResolutionService = SuperResolutionService();
    addTearDown(() async {
      Get.reset();
      await peer.close();
      await appDb.close();
      appDb = previousDb;
      pathService = previousPath;
      downloadSetting = previousSettings;
      superResolutionService = previousUpscale;
      ehRequest = previousRequests;
      log = previousLog;
      await root.delete(recursive: true);
    });
  });

  Future<void> start({ArchiveDownloadedData? source, Future<bool> Function(String, String)? extract, bool withWorker = false, bool waiting = false}) async {
    final task = source ?? row;
    final other = row.copyWith(gid: gid + 1, archiveStatusCode: ArchiveStatus.paused.code);
    service = ArchiveDownloadService(extractArchive: extract ?? extractZipArchive);
    await appDb.into(appDb.archiveDownloaded).insert(task);
    if (waiting) {
      await appDb.into(appDb.archiveDownloaded).insert(other);
    }
    for (final type in SuperResolutionType.values) {
      await appDb.into(appDb.superResolutionInfo).insert(SuperResolutionInfoData(gid: gid, type: type.index, status: 0, imageStatuses: '0'));
    }
    upscale = SuperResolutionInfo(archiveType, SuperResolutionStatus.paused, [SuperResolutionStatus.paused]);
    superResolutionService.superResolutionInfoTable.put(gid, archiveType, upscale);
    await service.doInitBean();
    info = service.archiveDownloadInfos[gid]!;
    // Invalid persisted suffixes must not influence fixture creation.
    folder = Directory(service.computeArchiveUnpackingPath(row))..createSync();
    page = File(path.join(folder.path, '1.jpg'))..writeAsBytesSync([1, 2, 3]);
    File(path.join(folder.path, 'ametadata')).writeAsStringSync(jsonEncode(row.toJson()));
    final enlarged = File(path.join(folder.path, 'super_resolution', '1.png'))..createSync(recursive: true);
    enlarged.writeAsBytesSync([4, 5, 6]);
    final archive = Archive()..addFile(ArchiveFile('1.jpg', 3, [7, 8, 9]));
    zip = File(service.computePackingFileDownloadPath(row))..writeAsBytesSync(ZipEncoder().encode(archive)!);
    if (withWorker) {
      info.downloadTask = JDownloadTask.newTask(url: row.archivePageUrl, savePath: zip.path, isolateCount: 1);
    }
    if (waiting) {
      final secondZip = zip.copySync(service.computePackingFileDownloadPath(other));
      service.archiveDownloadInfos[other.gid]!
        ..archiveStatus = ArchiveStatus.waitingIsolate
        ..downloadTask = JDownloadTask.newTask(url: other.archivePageUrl, savePath: secondZip.path, isolateCount: 1);
    }
    partial = File('${zip.path}.jdtemp')..writeAsBytesSync([10]);
    File(path.join(downloads.path, 'unrelated.txt')).writeAsStringSync('keep');

    final backup = Directory(path.join(root.path, 'backup'))..createSync();
    final dbPath = path.join(backup.path, 'db.sqlite');
    await appDb.customStatement('VACUUM INTO ?', [dbPath]);
    final files = _contents(downloads);
    _copyFiles(downloads, backup);
    verifyRestore = () async {
      final restored = root.createTempSync('restored-');
      _copyFiles(backup, restored);
      final db = AppDb.forTesting(NativeDatabase(File(path.join(restored.path, 'db.sqlite'))));
      try {
        expect((await db.customSelect('PRAGMA integrity_check').getSingle()).data.values.single, 'ok');
        expect(await db.select(db.archiveDownloaded).get(), unorderedEquals([task, if (waiting) other]));
        expect(await db.select(db.superResolutionInfo).get(), hasLength(2));
        expect(_contents(restored)..removeWhere((key, _) => key.startsWith('db.sqlite')), files);
      } finally {
        await db.close();
      }
    };
    await verifyRestore();
  }

  Future<void> expectUnchanged(Map<String, List<int>> files, {ArchiveDownloadedData? stored}) async {
    expect(await peer.select(peer.archiveDownloaded).get(), [stored ?? row]);
    expect(await peer.select(peer.superResolutionInfo).get(), hasLength(2));
    expect(superResolutionService.get(gid, archiveType), same(upscale));
    expect(service.archiveDownloadInfos[gid], same(info));
    expect(info.cancelToken.isCancelled, isFalse);
    expect(service.isDeletingArchive(gid), isFalse);
    expect(_contents(downloads), files);
  }

  test('commits only the selected archive, waits for disposal and restores a real backup', () async {
    await start();
    final outside = Directory(path.join(root.path, 'other'))..createSync();
    final untouched = File(path.join(outside.path, 'keep'))..writeAsStringSync('other');
    if (!Platform.isWindows) {
      Link(path.join(folder.path, 'link')).createSync(outside.path);
    }
    final worker = _Worker(zip.path);
    info.downloadTask = worker;
    var finished = false;
    final deleting = service.deleteArchive(gid).whenComplete(() => finished = true);
    await worker.started.future;
    try {
      expect(finished, isFalse);
      expect(service.isDeletingArchive(gid), isTrue);
      expect(service.archiveDownloadInfos[gid], same(info));
      expect(service.getLocalArchiveCover(gid), isNull);
      await service.deleteArchive(gid);
      await service.downloadArchive(row, resume: true);
      expect(worker.calls, 1);
    } finally {
      worker.release.complete();
    }
    await deleting;
    expect(worker.status, TaskStatus.disposed);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect((await peer.select(peer.superResolutionInfo).get()).single.type, SuperResolutionType.gallery.index);
    expect(superResolutionService.get(gid, archiveType), isNull);
    expect(service.archives, isEmpty);
    expect(service.archiveDownloadInfos, isEmpty);
    expect(info.cancelToken.isCancelled, isTrue);
    expect(untouched.readAsStringSync(), 'other');
    expect(downloads.listSync().single.path, path.join(downloads.path, 'unrelated.txt'));
    await verifyRestore();
  });

  test('missing or replaced rows never authorize deletion or pause the new task', () async {
    await start();
    final before = _contents(downloads);
    await peer.delete(peer.archiveDownloaded).go();
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(_contents(downloads), before);
    for (final replacement in [
      row.copyWith(token: 'other'),
      row.copyWith(insertTime: '2001-01-01 00:00:00'),
      row.copyWith(isOriginal: true),
      row.copyWith(sanitizedTitle: const Value('Renamed')),
    ]) {
      await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(replacement);
      info.archiveStatus = ArchiveStatus.downloading;
      await service.deleteArchive(gid);
      await expectUnchanged(before, stored: replacement);
    }
  });

  test('confirmation cannot transfer to a replacement task, directory or download root', () async {
    await start();
    final before = _contents(downloads);
    final old = service.archives.single;
    final remove = service.prepareArchiveDeletion(gid, displayed: old);
    service.archives[0] = old.copyWith(token: 'different');
    await remove();
    await expectUnchanged(before);
    service.archives[0] = old;
    final moved = Directory(path.join(root.path, 'moved'))..createSync();
    _copyFiles(downloads, moved);
    final pending = service.deleteArchive(gid);
    downloadSetting.downloadPath.value = moved.path;
    await pending;
    expect(_contents(moved), before);
    downloadSetting.downloadPath.value = downloads.path;
    await expectUnchanged(before);
    final stale = service.prepareArchiveDeletion(gid);
    await galleryDownloadService.runWithGalleryDownloadPathChange(() async {});
    await stale();
    await expectUnchanged(before);

    final config = LocalConfigService(peer);
    await config.write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': moved.path}));
    await service.deleteArchive(gid);
    await expectUnchanged(before);
    await config.write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': downloads.path}));
    if (Platform.isMacOS) {
      final oldTarget = service.prepareArchiveDeletion(gid);
      final original = folder.renameSync(path.join(root.path, 'old'));
      folder.createSync();
      page.writeAsStringSync('new');
      final updated = _contents(downloads);
      await oldTarget();
      await expectUnchanged(updated);
      expect(File(path.join(original.path, '1.jpg')).readAsBytesSync(), [1, 2, 3]);
    }
  });

  test('a replacement task cannot inherit a pending removal even with identical persisted fields', () async {
    await start();
    final before = _contents(downloads);
    final remove = service.prepareArchiveDeletion(gid, displayed: service.archives.single);
    final replacement = ArchiveDownloadInfo(
      size: info.size,
      parseSource: info.parseSource,
      archiveStatus: info.archiveStatus,
      cancelToken: CancelToken(),
      speedComputer: SpeedComputer(),
      sortOrder: info.sortOrder,
      group: info.group,
    );
    service.archiveDownloadInfos[gid] = replacement;
    await service.getLocalArchiveCover(gid);
    await remove();
    expect(service.archiveDownloadInfos[gid], same(replacement));
    expect(replacement.cancelToken.isCancelled, isFalse);
    expect(await ArchiveDao.selectArchives(), [row]);
    expect(_contents(downloads), before);
  });

  test('a tag-only update keeps the same task through confirmation and disposal', () async {
    await start();
    final displayed = service.archives.single;
    service.applyRefreshedTags(0, 'other:first', '2000-01-01 00:00:00');
    final remove = service.prepareArchiveDeletion(gid, displayed: displayed);
    final refreshed = row.copyWith(tags: 'other:updated', tagRefreshTime: const Value('2001-01-01 00:00:00'));
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(refreshed);
    service.applyRefreshedTags(0, refreshed.tags, refreshed.tagRefreshTime!);
    await remove();
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(service.archives, isEmpty);
    expect(service.archiveDownloadInfos, isEmpty);
    expect(downloads.listSync(), hasLength(1));
  });

  test('metadata avoids rewriting identical bytes but still checks a peer’s new tags, group and task', () async {
    await start();
    final target = ArchiveDownloadFiles(service.archives.single);
    final metadata = File(path.join(folder.path, ArchiveDownloadService.metadataFileName));
    metadata.setLastModifiedSync(DateTime.utc(2001));
    final originalTime = metadata.lastModifiedSync();
    bool current() => identical(service.archiveDownloadInfos[gid], info);

    await target.writeMetadata(current);
    expect(metadata.lastModifiedSync(), originalTime);
    final updated = row.copyWith(groupName: 'New', tags: 'other:updated');
    final stored = updated.copyWith(downloadPageUrl: temporaryPage, downloadUrl: temporaryUrl);
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(stored);
    await target.writeMetadata(current);
    expect(await ArchiveDao.selectArchives(), [stored]);
    expect(jsonDecode(metadata.readAsStringSync()), updated.toJson());

    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(updated.copyWith(token: 'replacement'));
    await expectLater(target.writeMetadata(current), throwsA(isA<Exception>()));
    expect(jsonDecode(metadata.readAsStringSync()), updated.toJson());
  });

  test('rejects a path escaping the archive name', () async {
    final unsafe = row.copyWith(sanitizedTitle: const Value('Demo/../../other'));
    await start(source: unsafe);
    final sentinel = File(path.join(root.path, 'other', 'keep'))..createSync(recursive: true);
    final before = _contents(downloads);
    await service.deleteArchive(gid);
    await expectUnchanged(before, stored: unsafe);
    expect(sentinel.existsSync(), isTrue);
  });

  test('rejects another task’s metadata and permits a fresh removal after correction', () async {
    await start(withWorker: true);
    final worker = info.downloadTask!;
    final metadata = File(path.join(folder.path, 'ametadata'))..writeAsStringSync(jsonEncode(row.copyWith(token: 'other').toJson()));
    final before = _contents(downloads);
    await service.deleteArchive(gid);
    await expectUnchanged(before);
    expect(worker.status, TaskStatus.completed);
    metadata.writeAsStringSync(jsonEncode(row.toJson()));
    await service.deleteArchive(gid);
    expect(worker.status, TaskStatus.disposed);
    expect(service.archives, isEmpty);
    expect(partial.existsSync(), isFalse);
  });

  test('a linked archive, ZIP or root cannot redirect a removal', () async {
    await start();
    final original = folder.renameSync(path.join(root.path, 'other'));
    final alias = Link(folder.path)..createSync(original.path);
    final pages = _contents(original);
    final files = _contents(downloads);
    await service.deleteArchive(gid);
    await expectUnchanged(files);
    expect(alias.existsSync(), isTrue);
    expect(_contents(original), pages);
    alias.deleteSync();
    original.renameSync(folder.path);
    final originalZip = zip.renameSync(path.join(root.path, 'copy.zip'));
    Link(zip.path).createSync(originalZip.path);
    final withLink = _contents(downloads);
    await service.deleteArchive(gid);
    await expectUnchanged(withLink);
    expect(originalZip.existsSync(), isTrue);
    Link(zip.path).deleteSync();
    originalZip.renameSync(zip.path);
    final withRealFiles = _contents(downloads);
    final linkedRoot = Link(path.join(root.path, 'linked'))..createSync(downloads.path);
    downloadSetting.downloadPath.value = linkedRoot.path;
    await service.deleteArchive(gid);
    await expectUnchanged(withRealFiles);
  }, skip: Platform.isWindows);

  test('silent SQL skips, aborts and deferred commit failure put back every file and dependent row', () async {
    await start();
    final before = _contents(downloads);
    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES archive_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
    for (final clause in [
      'BEFORE DELETE ON archive_downloaded_v2 BEGIN SELECT RAISE(IGNORE); END',
      "BEFORE DELETE ON archive_downloaded_v2 BEGIN SELECT RAISE(ABORT, 'blocked'); END",
      'BEFORE DELETE ON super_resolution_info_v2 BEGIN SELECT RAISE(IGNORE); END',
      'AFTER DELETE ON archive_downloaded_v2 BEGIN INSERT INTO hold VALUES (OLD.gid); END',
    ]) {
      await appDb.customStatement('CREATE TRIGGER fail_delete $clause');
      await service.deleteArchive(gid);
      await expectUnchanged(before);
      await appDb.customStatement('DROP TRIGGER fail_delete');
    }
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(downloads.listSync(), hasLength(1));
  });

  test('disk failure after the directory moves rolls back SQLite and restores the directory', () async {
    await start();
    final before = _contents(downloads);
    final interrupted = _FailSecondMove(folder, zip);
    await IOOverrides.runWithIOOverrides(() => service.deleteArchive(gid), interrupted);
    expect(interrupted.fired, isTrue);
    await expectUnchanged(before);
    expect(downloads.listSync().where((file) => path.basename(file.path).startsWith('.jhentai-')), isEmpty);
    await service.deleteArchive(gid);
    expect(service.archives, isEmpty);
  });

  test('a downloader bound to a previous root cannot unlink its old partial file', () async {
    await start();
    final oldZip = path.join(root.path, 'old.zip');
    final oldWorker = _Worker(oldZip);
    final sentinel = File(oldWorker.downloadPath)..writeAsStringSync('keep');
    info.downloadTask = oldWorker;
    final before = _contents(downloads);
    await service.deleteArchive(gid);
    expect(oldWorker.calls, 0);
    expect(sentinel.readAsStringSync(), 'keep');
    await expectUnchanged(before);
  });

  test('a failed dispose or a root change while disposing rolls back staged files', () async {
    await start();
    final before = _contents(downloads);
    for (final fail in [true, false]) {
      final worker = _Worker(zip.path, fail: fail);
      info.downloadTask = worker;
      final deleting = service.deleteArchive(gid);
      await worker.started.future;
      if (!fail) {
        downloadSetting.downloadPath.value = root.path;
      }
      worker.release.complete();
      await deleting;
      downloadSetting.downloadPath.value = downloads.path;
      await expectUnchanged(before);
    }
  });

  Future<({Future<void> running, Completer<void> resume})> beginUnpack({bool waiting = false}) async {
    final extracted = Completer<void>();
    final resume = Completer<void>();
    await start(
      source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code),
      waiting: waiting,
      extract: (input, target) async {
        final success = await extractZipArchive(input, target);
        if (input == zip.path && !extracted.isCompleted) {
          extracted.complete();
          await resume.future;
        }
        return success;
      },
    );
    info.archiveStatus = ArchiveStatus.downloaded;
    final running = service.downloadArchive(row.copyWith(tags: 'other:previous'), resume: true);
    await extracted.future;
    return (running: running, resume: resume);
  }

  Future<void> reached(int id, [ArchiveStatus status = ArchiveStatus.completed]) {
    final done = Completer<void>();
    void check() {
      if (service.archiveDownloadInfos[id]?.archiveStatus == status && !done.isCompleted) {
        done.complete();
      }
    }
    final cancel = service.addListenerId('${ArchiveDownloadService.archiveStatusId}::$id', check);
    check();
    return done.future.timeout(const Duration(seconds: 3)).whenComplete(cancel);
  }

  Future<Directory> changeRoot({void Function(File)? copied, void Function(File)? verified, bool rollback = false}) async {
    final moved = root.createTempSync('moved-');
    await galleryDownloadService.runWithGalleryDownloadPathChange(() async {
      await service.pauseAllDownloadArchive();
      final change = await service.prepareArchivePathChange(moved.path);
      _copyFiles(downloads, moved);
      final target = File(path.join(moved.path, path.basename(zip.path)));
      copied?.call(target);
      await change.verifyCopies();
      verified?.call(target);
      await appDb.transaction(() async {
        await change.write(appDb);
        await LocalConfigService(appDb).write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': moved.path}));
        if (rollback) {
          throw const FileSystemException('save setting failed');
        }
      });
      downloadSetting.downloadPath.value = moved.path;
      change.publish();
    });
    return moved;
  }

  Future<void> restart() async {
    await Get.delete<ArchiveDownloadService>(force: true);
    await appDb.close();
    appDb = AppDb.forTesting(NativeDatabase(File(path.join(root.path, 'sample.sqlite'))));
    service = ArchiveDownloadService();
    await service.doInitBean();
    info = service.archiveDownloadInfos[gid]!;
  }

  Future<void> failLocalUnpack() async {
    final saved = row.copyWith(archiveStatusCode: ArchiveStatus.paused.code, downloadPageUrl: temporaryPage, downloadUrl: temporaryUrl);
    var attempts = 0;
    await start(source: saved, extract: (input, target) async {
      if (attempts++ == 0) {
        return false;
      }
      return extractZipArchive(input, target);
    });
    // A finished download need not have any partial file.
    partial.renameSync(path.join(root.path, 'saved-partial'));
    info.archiveStatus = ArchiveStatus.downloaded;
    await service.downloadArchive(saved, resume: true);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(await ArchiveDao.selectArchives(), [saved]);
  }

  test('local scanning cannot claim unpublished archive pages', () async {
    final job = await beginUnpack();
    try {
      final scratch = downloads.listSync(followLinks: false).whereType<Directory>().singleWhere(
            (entry) => path.basename(entry.path).startsWith('.jhentai-unpack-'),
          );
      expect(File(path.join(scratch.path, '1.jpg')).readAsBytesSync(), [7, 8, 9]);
      final scanner = LocalGalleryService();
      for (final scan in [root.path, downloads.path, scratch.path]) {
        downloadSetting.extraGalleryScanPath = [scan].obs;
        await scanner.refreshLocalGalleries();
        expect(scanner.allGalleries.any((book) => path.equals(book.path, scratch.path) || path.isWithin(scratch.path, book.path)), isFalse);
      }
    } finally {
      job.resume.complete();
      await job.running;
    }
    expect(page.readAsBytesSync(), [7, 8, 9]);
    expect(info.archiveStatus, ArchiveStatus.completed);
    await verifyRestore();
  });

  Future<void> initializeMigration() async {
    final previousGalleries = galleryDownloadService;
    final previousArchives = archiveDownloadService;
    final previousStore = localConfigService;
    addTearDown(() async {
      await galleryDownloadService.shutdown();
      galleryDownloadService = previousGalleries;
      archiveDownloadService = previousArchives;
      localConfigService = previousStore;
    });
    galleryDownloadService = GalleryDownloadService();
    localConfigService = LocalConfigService();
    await localConfigService.write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': downloads.path}));
    await galleryDownloadService.doInitBean();
  }

  test('changing the directory rejects an old confirmation but permits a new deletion in the copied library', () async {
    await initializeMigration();
    await start(withWorker: true);
    archiveDownloadService = service;
    final before = _contents(downloads);
    final removeOld = service.prepareArchiveDeletion(gid);
    final moved = root.createTempSync('moved-');
    final unrelated = File(path.join(moved.path, 'keep.txt'))..writeAsStringSync('unrelated');
    await DownloadDirectoryMigration().change(moved.path);
    final expected = Map.of(before)..remove('unrelated.txt');
    expected['keep.txt'] = unrelated.readAsBytesSync();
    expect(_contents(moved), expected);
    await removeOld();
    expect(_contents(moved), expected);
    expect(await ArchiveDao.selectArchives(), hasLength(1));
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(_contents(moved), {'keep.txt': 'unrelated'.codeUnits});
    expect(_contents(downloads), before);
    await verifyRestore();
  });

  for (final state in [ArchiveStatus.downloaded, ArchiveStatus.unpacking]) {
    test('a verified ZIP interrupted in ${state.name} can move immediately after restarting', () async {
      await initializeMigration();
      await failLocalUnpack();
      final previous = (await ArchiveDao.selectArchives()).single;
      final interrupted = previous.copyWith(archiveStatusCode: state.code);
      await appDb.update(appDb.archiveDownloaded).replace(interrupted);
      await restart();
      archiveDownloadService = service;
      expect(info.archiveStatus, ArchiveStatus.paused);
      final target = root.createTempSync('recovered-');
      final before = _contents(downloads);
      final oldSettings = await appDb.select(appDb.localConfig).get();
      await appDb.customStatement("""
        CREATE TRIGGER fail_after_zip BEFORE UPDATE ON local_config
        WHEN OLD.config_key = '${ConfigEnum.downloadSetting.key}'
        BEGIN SELECT RAISE(IGNORE); END
      """);
      await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
      expect((await ArchiveDao.selectArchives()).single, interrupted);
      expect(await appDb.select(appDb.localConfig).get(), oldSettings);
      expect(_contents(downloads), before);
      await appDb.customStatement('DROP TRIGGER fail_after_zip');
      expect(await DownloadDirectoryMigration().change(target.path), isTrue);
      expect((await ArchiveDao.selectArchives()).single, previous);
      await restart();
      archiveDownloadService = service;
      await service.resumeDownloadArchive(gid);
      await reached(gid);
      expect(File(path.join(service.computeArchiveUnpackingPath(row), '1.jpg')).readAsBytesSync(), [7, 8, 9]);
      expect(File(service.computePackingFileDownloadPath(row)).existsSync(), isFalse);
      expect(_contents(downloads), before);
    });
  }

  test('download settings move a failed ZIP and its retry record as one change', () async {
    await initializeMigration();
    await failLocalUnpack();
    archiveDownloadService = service;
    final target = root.createTempSync('transfer-');
    final oldFiles = _contents(downloads);
    final oldConfig = await appDb.select(appDb.localConfig).get();
    await appDb.customStatement("""
      CREATE TRIGGER refuse_setting BEFORE UPDATE ON local_config
      WHEN OLD.config_key = '${ConfigEnum.downloadSetting.key}'
      BEGIN SELECT RAISE(IGNORE); END
    """);
    await expectLater(DownloadDirectoryMigration().change(target.path), throwsStateError);
    expect(downloadSetting.downloadPath.value, downloads.path);
    expect(await appDb.select(appDb.localConfig).get(), oldConfig);
    expect(_contents(downloads), oldFiles);
    await appDb.customStatement('DROP TRIGGER refuse_setting');
    expect(await DownloadDirectoryMigration().change(target.path), isTrue);
    final config = await LocalConfigService(peer).read(configKey: ConfigEnum.downloadSetting);
    expect(jsonDecode(config!)['downloadPath'], target.path);
    await restart();
    archiveDownloadService = service;
    expect(info.downloadTask, isNull);
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(File(path.join(service.computeArchiveUnpackingPath(row), '1.jpg')).readAsBytesSync(), [7, 8, 9]);
    expect(File(service.computePackingFileDownloadPath(row)).existsSync(), isFalse);
    expect(_contents(downloads), oldFiles);
    await verifyRestore();
  });


  for (final variant in ['original', 'replaced', 'rewritten', 'missing']) {
    test('after restart a local retry checks the $variant ZIP before using either saved URL', () async {
      await failLocalUnpack();
      if (variant == 'replaced' || variant == 'missing') {
        zip.renameSync(path.join(root.path, 'saved.zip'));
      }
      if (variant == 'replaced' || variant == 'rewritten') {
        final other = Archive()..addFile(ArchiveFile('1.jpg', 3, [8, 8, 8]));
        zip.writeAsBytesSync(ZipEncoder().encode(other)!);
      }
      final before = _contents(downloads);
      await restart();
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect(info.downloadTask, isNull);
      await service.resumeDownloadArchive(gid);
      if (variant == 'original') {
        await reached(gid);
        expect(page.readAsBytesSync(), [7, 8, 9]);
        expect(zip.existsSync(), isFalse);
        expect((await ArchiveDao.selectArchives()).single.downloadUrl, temporaryUrl.value);
      } else {
        expect(info.archiveStatus, ArchiveStatus.paused);
        expect(info.downloadTask, isNull);
        expect(_contents(downloads), before);
        await service.deleteArchive(gid);
        if (variant == 'missing') {
          expect(await ArchiveDao.selectArchives(), isEmpty);
          expect(File(path.join(root.path, 'saved.zip')).existsSync(), isTrue);
        } else {
          expect(_contents(downloads), before);
          expect(service.archiveDownloadInfos[gid], same(info));
          return;
        }
      }
      expect(await appDb.select(appDb.localConfig).get(), isEmpty);
      await verifyRestore();
    });
  }

  test('a new deletion after migration never disposes the downloader at its previous root', () async {
    await start(withWorker: true);
    final old = info.downloadTask!;
    final stale = service.prepareArchiveDeletion(gid);
    final before = _contents(downloads);
    final moved = await changeRoot();
    await stale();
    expect(_contents(moved), before);
    expect(info.downloadTask, isNull);
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(_contents(moved).keys, ['unrelated.txt']);
    expect(_contents(downloads), before);
    expect(old.status, TaskStatus.completed);
    await verifyRestore();
  });

  for (final reopen in [false, true]) {
    test('a verified copy of a failed local ZIP is resumable only under the new root (restart=$reopen)', () async {
      await failLocalUnpack();
      final stale = service.prepareArchiveDeletion(gid);
      final before = _contents(downloads);
      final moved = await changeRoot();
      await stale();
      if (reopen) {
        await restart();
      }
      expect(info.downloadTask, isNull);
      await service.resumeDownloadArchive(gid);
      await reached(gid);
      expect(File(service.computePackingFileDownloadPath(row)).existsSync(), isFalse);
      expect(File(path.join(service.computeArchiveUnpackingPath(row), '1.jpg')).readAsBytesSync(), [7, 8, 9]);
      await service.deleteArchive(gid);
      expect(_contents(moved).keys, ['unrelated.txt']);
      expect(_contents(downloads), before);
      expect(await ArchiveDao.selectArchives(), isEmpty);
    });
  }

  for (final fault in ['missing', 'different', 'late', 'rollback']) {
    test('a $fault copy or settings failure preserves the original root and its retry record', () async {
      await failLocalUnpack();
      final before = _contents(downloads);
      final saved = await appDb.select(appDb.localConfig).get();
      final moving = changeRoot(
        copied: (target) {
          if (fault == 'missing') {
            target.renameSync(path.join(root.path, 'excluded.zip'));
          } else if (fault == 'different') {
            final other = Archive()..addFile(ArchiveFile('1.jpg', 3, [1, 8, 3]));
            target.writeAsBytesSync(ZipEncoder().encode(other)!);
          }
        },
        verified: (target) {
          if (fault == 'late') {
            target.writeAsStringSync('changed after verification');
          }
        },
        rollback: fault == 'rollback',
      );
      await expectLater(moving, throwsA(isA<Exception>()));
      expect(downloadSetting.downloadPath.value, downloads.path);
      expect(await appDb.select(appDb.localConfig).get(), saved);
      expect(_contents(downloads), before);
      await service.resumeDownloadArchive(gid);
      await reached(gid);
      expect(page.readAsBytesSync(), [7, 8, 9]);
    });
  }

  test('moving during extraction waits for the old attempt and only a verified local retry can publish', () async {
    final work = await beginUnpack();
    final moving = changeRoot();
    await Future<void>.delayed(Duration.zero);
    expect(downloadSetting.downloadPath.value, downloads.path);
    work.resume.complete();
    await work.running;
    final moved = await moving;
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(page.readAsBytesSync(), [1, 2, 3]);
    final before = _contents(downloads);
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(_contents(downloads), before);
    expect(_contents(moved)[path.relative(page.path, from: downloads.path)], [7, 8, 9]);
  });

  for (final retry in [false, true]) {
    test('moving during the final ZIP copy retains ownership through restart and another move (retry=$retry)', () async {
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
      final contents = zip.readAsBytesSync();
      zip.renameSync(path.join(root.path, 'original.zip'));
      final worker = _SlowWorker(zip.path);
      info
        ..downloadUrl = temporaryUrl.value
        ..archiveStatus = ArchiveStatus.parsedDownloadUrl
        ..downloadTask = worker;
      final running = service.downloadArchive(row, resume: true);
      await worker.started.future;
      info.speedComputer.downloadedBytes = info.size;
      final moving = changeRoot();
      await Future<void>.delayed(Duration.zero);
      expect(ArchiveDownloadFiles.changingRoot, isTrue);
      expect(worker.pausing.isCompleted, isFalse);
      zip.writeAsBytesSync(contents);
      partial.renameSync(path.join(root.path, 'spent-partial'));
      worker.lateFinish.complete();
      info.downloadCompleter!.complete();
      await running;
      final first = await moving;
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
      expect(await ArchiveUnpackState.load(), contains('$gid'));
      expect(zip.readAsBytesSync(), contents);
      await restart();
      downloads = first;
      final second = await changeRoot();
      final transferred = File(path.join(second.path, path.basename(zip.path)));
      expect(transferred.readAsBytesSync(), contents);
      if (retry) {
        await service.resumeDownloadArchive(gid);
        await reached(gid);
        expect(File(path.join(service.computeArchiveUnpackingPath(row), '1.jpg')).readAsBytesSync(), [7, 8, 9]);
      } else {
        await service.deleteArchive(gid);
        expect(await ArchiveDao.selectArchives(), isEmpty);
      }
      expect(await ArchiveUnpackState.load(), isEmpty);
      expect(transferred.existsSync(), isFalse);
      expect(zip.readAsBytesSync(), contents);
      expect(File(path.join(first.path, path.basename(zip.path))).readAsBytesSync(), contents);
    });
  }

  for (final conflict in ['partial', 'zip', 'album', 'marked album']) {
    test('a new transfer cannot claim or later delete a pre-existing $conflict', () async {
      await start();
      final fresh = row.copyWith(gid: gid + 1, sanitizedTitle: Value(row.title), archiveStatusCode: ArchiveStatus.unlocking.code);
      final name = service.computePackingFileDownloadPath(fresh);
      final other = switch (conflict) {
        'partial' => File('$name.jdtemp'),
        'zip' => File(name),
        _ => File(path.join(service.computeArchiveUnpackingPath(fresh), 'other.jpg')),
      };
      other.createSync(recursive: true);
      other.writeAsStringSync('unrelated');
      if (conflict == 'marked album') {
        final old = fresh.copyWith(archiveStatusCode: ArchiveStatus.completed.code, token: 'previous', insertTime: '1998-01-01 00:00:00');
        File(path.join(other.parent.path, 'ametadata')).writeAsStringSync(jsonEncode(old.toJson()));
      }
      await service.downloadArchive(fresh);
      await service.deleteArchive(fresh.gid);
      expect(other.existsSync(), isTrue);
      expect(other.readAsStringSync(), 'unrelated');
      expect(service.archiveDownloadInfos.containsKey(fresh.gid), isFalse);
      expect(await ArchiveDao.selectArchivesByGid([fresh.gid]), isEmpty);
    });
  }

  test('a new archive cannot unlock or start over an occupied final copy name', () async {
    await start();
    final fresh = row.copyWith(gid: gid + 1, sanitizedTitle: Value(row.title), archiveStatusCode: ArchiveStatus.unlocking.code);
    final copy = File('${service.computePackingFileDownloadPath(fresh)}.jdcopy')..writeAsStringSync('keep');
    await service.downloadArchive(fresh);
    expect(service.archiveDownloadInfos[fresh.gid]!.archiveStatus, ArchiveStatus.paused);
    expect(service.archiveDownloadInfos[fresh.gid]!.downloadTask, isNull);
    expect((await ArchiveDao.selectArchivesByGid([fresh.gid]))[fresh.gid]!.archiveStatusCode, ArchiveStatus.paused.code);
    expect(copy.readAsStringSync(), 'keep');
  });

  test('manual resume of a truncated partial stays paused, restartable and removable', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code, downloadPageUrl: temporaryPage, downloadUrl: temporaryUrl));
    zip.renameSync(path.join(root.path, 'original.zip'));
    partial.writeAsBytesSync([12, 0, 123]);
    await restart();
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(info.downloadTask, isNull);
    await service.resumeDownloadArchive(gid);
    await reached(gid, ArchiveStatus.paused);
    expect(info.speedComputer.isActive(), isFalse);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
    await restart();
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(partial.readAsBytesSync(), [12, 0, 123]);
    await service.deleteArchive(gid);
    expect(service.archiveDownloadInfos, isEmpty);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(partial.existsSync(), isFalse);
  });

  test('a late worker cannot complete, dispose or overwrite a paused transfer after a move', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
    zip.renameSync(path.join(root.path, 'finished.zip'));
    final before = _contents(downloads);
    final worker = _SlowWorker(zip.path);
    info
      ..downloadUrl = temporaryUrl.value
      ..archiveStatus = ArchiveStatus.parsedDownloadUrl
      ..downloadTask = worker;
    final running = service.downloadArchive(row, resume: true);
    await worker.started.future;
    final moving = changeRoot();
    await worker.pausing.future;
    expect(downloadSetting.downloadPath.value, downloads.path);
    await service.resumeDownloadArchive(gid);
    worker.release.complete();
    final moved = await moving;
    worker.lateFinish.complete();
    await running;
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(info.downloadTask, isNull);
    expect(worker.calls, 0);
    expect(_contents(moved), before);
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(_contents(moved).keys, ['unrelated.txt']);
    expect(_contents(downloads), before);
  });

  test('a replaced source or linked destination refuses handoff and leaves the retry usable', () async {
    await failLocalUnpack();
    final original = zip.renameSync(path.join(root.path, 'original.zip'));
    original.copySync(zip.path);
    await expectLater(changeRoot(), throwsA(isA<Exception>()));
    expect(downloadSetting.downloadPath.value, downloads.path);
    zip.renameSync(path.join(root.path, 'replacement.zip'));
    original.renameSync(zip.path);
    await expectLater(changeRoot(copied: (target) {
      target.renameSync(path.join(root.path, 'other.zip'));
      Link(target.path).createSync(zip.path);
    }), throwsA(isA<Exception>()));
    expect(downloadSetting.downloadPath.value, downloads.path);
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
  }, skip: !Platform.isMacOS);

  test('a peer completion during extraction cannot be reverted to paused by the original window', () async {
    final work = await beginUnpack();
    await peer.transaction(() async {
      await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(row);
      await peer.delete(peer.localConfig).go();
    });
    work.resume.complete();
    await work.running;
    expect(await ArchiveDao.selectArchives(), [row]);
    expect(page.readAsBytesSync(), [1, 2, 3]);
    await service.deleteArchive(gid);
    expect(zip.existsSync(), isTrue);
    expect(await ArchiveDao.selectArchives(), [row]);
  });

  test('a failed retry record never authorizes a new unlock or adoption of an unknown ZIP after restart', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
    final downloaded = row.copyWith(archiveStatusCode: ArchiveStatus.downloaded.code);
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(downloaded);
    await appDb.customStatement('CREATE TRIGGER skip BEFORE INSERT ON local_config BEGIN SELECT RAISE(IGNORE); END');
    final before = _contents(downloads);
    info.archiveStatus = ArchiveStatus.downloaded;
    await service.downloadArchive(row, resume: true);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(await ArchiveDao.selectArchives(), [downloaded]);
    await restart();
    await service.resumeDownloadArchive(gid);
    await service.deleteArchive(gid);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(info.downloadTask, isNull);
    expect(_contents(downloads), before);
  });

  test('path repair retires a completed worker without unlinking its old ZIP or partial', () async {
    await start(withWorker: true);
    final old = info.downloadTask!;
    final before = _contents(downloads);
    folder.renameSync(path.join(downloads.path, 'Archive - $gid - Repaired'));
    expect(await service.restoreTasks(), 1);
    expect(service.archives.single.sanitizedTitle, 'Repaired');
    expect(info.downloadTask, isNull);
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(old.status, TaskStatus.completed);
    expect(zip.readAsBytesSync(), before[path.basename(zip.path)]);
    expect(partial.readAsBytesSync(), before[path.basename(partial.path)]);
  });

  for (final retry in [false, true]) {
    test('a group edit can create a directory after failed unpack and then ${retry ? "retry" : "delete"}', () async {
      var attempts = 0;
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code), extract: (source, target) async {
        if (attempts++ == 0) {
          return false;
        }
        return extractZipArchive(source, target);
      });
      folder.renameSync(path.join(root.path, 'original'));
      info.archiveStatus = ArchiveStatus.downloaded;
      await service.downloadArchive(row, resume: true);
      expect(folder.existsSync(), isFalse);
      expect(await service.updateArchiveGroup(gid, 'New'), isTrue);
      final metadata = File(path.join(folder.path, 'ametadata'));
      expect(jsonDecode(metadata.readAsStringSync())['groupName'], 'New');
      await restart();
      if (retry) {
        await service.resumeDownloadArchive(gid);
        await reached(gid);
        expect(page.readAsBytesSync(), [7, 8, 9]);
        expect(jsonDecode(metadata.readAsStringSync())['groupName'], 'New');
      } else {
        await service.deleteArchive(gid);
        expect(await ArchiveDao.selectArchives(), isEmpty);
        expect(folder.existsSync(), isFalse);
      }
    });
  }

  test('an extraction waiting on disk frees its download slots for the next archive', () async {
    final work = await beginUnpack(waiting: true);
    try {
      await reached(gid + 1);
      expect(info.archiveStatus, ArchiveStatus.downloaded);
      expect((await ArchiveDao.selectArchivesByGid([gid + 1]))[gid + 1]!.archiveStatusCode, ArchiveStatus.completed.code);
    } finally {
      work.resume.complete();
      await work.running;
      await reached(gid + 1);
    }
  });

  test('a skipped directory handoff cannot strand a retry after a late ComicInfo write', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code), extract: (_, __) async => false);
    folder.renameSync(path.join(root.path, 'original'));
    info.archiveStatus = ArchiveStatus.downloaded;
    await service.downloadArchive(row, resume: true);
    final pending = (await ArchiveUnpackState.load()).values.single;
    Future<void> write() => ArchiveDownloadFiles(row, interrupted: pending).writeMetadata(() => true, comicInfo: '<ComicInfo/>');
    await appDb.customStatement('CREATE TRIGGER skip BEFORE UPDATE ON local_config BEGIN SELECT RAISE(IGNORE); END');
    await expectLater(write(), throwsA(isA<Exception>()));
    expect(folder.existsSync(), isFalse);
    await appDb.customStatement('DROP TRIGGER skip');
    await write();
    await restart();
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
    expect(File(path.join(folder.path, 'ComicInfo.xml')).readAsStringSync(), '<ComicInfo/>');
  });

  test('losing the staged page after extraction cannot commit an empty archive or consume its ZIP', () async {
    final fault = _DropStagedPage();
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code), extract: (source, target) async {
      final success = await extractZipArchive(source, target);
      fault.interrupt = (name) {
        if (name == folder.path && !zip.existsSync()) {
          File(path.join(target, '1.jpg')).renameSync(path.join(root.path, 'withdrawn.jpg'));
          fault.interrupt = null;
        }
      };
      return success;
    });
    final before = _contents(downloads);
    info.archiveStatus = ArchiveStatus.downloaded;
    await IOOverrides.runWithIOOverrides(() => service.downloadArchive(row, resume: true), fault);
    expect(fault.interrupt, isNull);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(_contents(downloads), before);
  });

  for (final existing in [false, true]) {
    test('a verified multi-page extraction preserves nested files and sidecars (existing album: $existing)', () async {
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
      if (!existing) {
        folder.renameSync(path.join(root.path, 'saved-album'));
      }
      final contents = {
        '1.jpg': [7, 8, 9],
        '2.jpg': [3, 4],
        'extras/notes.txt': [65, 66],
        'extras/別冊/3.png': [8, 9],
        'zero.txt': <int>[],
      };
      final archive = Archive();
      for (final entry in contents.entries) {
        archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
      }
      zip.writeAsBytesSync(ZipEncoder().encode(archive)!);
      info.archiveStatus = ArchiveStatus.downloaded;
      await service.downloadArchive(row, resume: true);
      expect(info.archiveStatus, ArchiveStatus.completed);
      expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.completed.code);
      expect(zip.existsSync(), isFalse);
      for (final entry in contents.entries) {
        expect(File(path.join(folder.path, entry.key)).readAsBytesSync(), entry.value);
      }
      expect(File(path.join(folder.path, 'ametadata')).existsSync(), isTrue);
      expect(File(path.join(downloads.path, 'unrelated.txt')).readAsStringSync(), 'keep');
      await verifyRestore();
    });
  }

  for (final removed in ['2.jpg', 'ametadata']) {
    test('a late missing $removed cannot publish an incomplete extraction or consume the ZIP', () async {
      final fault = _DropStagedPage();
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code), extract: (source, target) async {
        final success = await extractZipArchive(source, target);
        File(path.join(target, '2.jpg')).writeAsBytesSync([3, 4]);
        final marker = File(path.join(target, 'ametadata'));
        fault.interrupt = (name) {
          if (name == folder.path && marker.existsSync() && !zip.existsSync()) {
            fault.interrupt = null;
            File(path.join(target, removed)).renameSync(path.join(root.path, 'withdrawn'));
          }
        };
        return success;
      });
      final before = _contents(downloads);
      info.archiveStatus = ArchiveStatus.downloaded;
      await IOOverrides.runWithIOOverrides(() => service.downloadArchive(row, resume: true), fault);
      expect(fault.interrupt, isNull);
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
      expect(_contents(downloads), before);
      expect(File(path.join(root.path, 'withdrawn')).existsSync(), isTrue);
      await verifyRestore();
    });
  }

  test('a fresh download can use the same names immediately after deletion', () async {
    final work = await beginUnpack();
    final deleting = service.deleteArchive(gid);
    work.resume.complete();
    await Future.wait([work.running, deleting]);
    final replacement = row.copyWith(title: 'Demo', token: 'new', insertTime: '2001-01-01 00:00:00', archiveStatusCode: ArchiveStatus.downloaded.code);
    final archive = Archive()..addFile(ArchiveFile('1.jpg', 1, [42]));
    zip.writeAsBytesSync(ZipEncoder().encode(archive)!);
    await service.downloadArchive(replacement);
    expect(service.archiveDownloadInfos[gid], isNot(same(info)));
    expect(service.archiveDownloadInfos[gid]!.archiveStatus, ArchiveStatus.completed);
    expect((await ArchiveDao.selectArchives()).single.token, 'new');
    expect(page.readAsBytesSync(), [42]);
    expect(jsonDecode(File(path.join(folder.path, 'ametadata')).readAsStringSync())['token'], 'new');
  });

  test('delete waits for an active extraction and a same-gid restore sees no late pages or metadata', () async {
    final work = await beginUnpack();
    var finished = false;
    final deleting = service.deleteArchive(gid).whenComplete(() => finished = true);
    try {
      await service.deleteArchive(gid);
      await service.resumeDownloadArchive(gid);
      expect(finished, isFalse);
      expect(service.isDeletingArchive(gid), isTrue);
      expect(zip.existsSync(), isTrue);
      expect(page.readAsBytesSync(), [1, 2, 3]);
    } finally {
      work.resume.complete();
    }
    await Future.wait([work.running, deleting]);
    expect(downloads.listSync(), hasLength(1));
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(service.archiveDownloadInfos, isEmpty);
    folder.createSync();
    final newer = row.copyWith(token: 'newer');
    final metadata = File(path.join(folder.path, 'ametadata'))..writeAsStringSync(jsonEncode(newer.toJson()));
    page.writeAsBytesSync([42]);
    expect(await service.restoreTasks(), 1);
    await service.downloadArchive(row, resume: true);
    expect(service.archives.single, newer);
    expect(page.readAsBytesSync(), [42]);
    expect(jsonDecode(metadata.readAsStringSync()), newer.toJson());
  });

  test('a tag-only update during extraction is preserved by completion and metadata', () async {
    final work = await beginUnpack();
    final recent = service.archives.single.copyWith(tags: 'other:new', tagRefreshTime: const Value('2001-01-01 00:00:00'));
    final stored = recent.copyWith(downloadPageUrl: temporaryPage, downloadUrl: temporaryUrl);
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(stored);
    service.archives[0] = recent;
    work.resume.complete();
    await work.running;
    final updated = recent.copyWith(archiveStatusCode: ArchiveStatus.completed.code);
    expect(info.archiveStatus, ArchiveStatus.completed);
    expect(await ArchiveDao.selectArchives(), [stored.copyWith(archiveStatusCode: ArchiveStatus.completed.code)]);
    expect(jsonDecode(File(path.join(folder.path, 'ametadata')).readAsStringSync()), updated.toJson());
  });

  test('a delayed extraction cannot publish over a replacement row or remove its ZIP', () async {
    final work = await beginUnpack();
    final replacement = row.copyWith(token: 'replacement');
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(replacement);
    final metadata = File(path.join(folder.path, 'ametadata'))..writeAsStringSync(jsonEncode(replacement.toJson()));
    page.writeAsBytesSync([42]);
    work.resume.complete();
    await work.running;
    expect(zip.existsSync(), isTrue);
    expect(page.readAsBytesSync(), [42]);
    expect(jsonDecode(metadata.readAsStringSync()), replacement.toJson());
    expect(await ArchiveDao.selectArchives(), [replacement]);
    expect(downloads.listSync().where((file) => path.basename(file.path).startsWith('.jhentai-')), isEmpty);
  });

  test('a refused delete during extraction leaves a paused task with the original ZIP', () async {
    final work = await beginUnpack();
    await appDb.customStatement('CREATE TRIGGER skip BEFORE DELETE ON archive_downloaded_v2 BEGIN SELECT RAISE(IGNORE); END');
    final deleting = service.deleteArchive(gid);
    work.resume.complete();
    await Future.wait([work.running, deleting]);
    expect(service.archiveDownloadInfos[gid], same(info));
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
    expect(page.readAsBytesSync(), [1, 2, 3]);
    expect(zip.existsSync(), isTrue);
  });

  test('a missing ZIP stays paused, a replacement is protected, and returning the original permits retry', () async {
    final work = await beginUnpack();
    final original = zip.renameSync(path.join(root.path, 'saved.zip'));
    work.resume.complete();
    await work.running;
    await service.resumeDownloadArchive(gid);
    expect(info.archiveStatus, ArchiveStatus.paused);
    zip.writeAsStringSync('replacement');
    await service.resumeDownloadArchive(gid);
    await service.deleteArchive(gid);
    expect(zip.readAsStringSync(), 'replacement');
    expect(service.archiveDownloadInfos[gid], same(info));
    expect(info.archiveStatus, ArchiveStatus.paused);
    zip.renameSync(path.join(root.path, 'other.zip'));
    original.renameSync(zip.path);
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
  });

  test('a missing ZIP can be explicitly removed from the queue without a second unlock', () async {
    final work = await beginUnpack();
    final original = zip.renameSync(path.join(root.path, 'saved.zip'));
    work.resume.complete();
    await work.running;
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(original.existsSync(), isTrue);
  });

  test('an in-place ZIP rewrite during extraction is never consumed or removed by the old task', () async {
    final work = await beginUnpack();
    zip.writeAsStringSync('changed in place');
    work.resume.complete();
    await work.running;
    await service.resumeDownloadArchive(gid);
    await service.deleteArchive(gid);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(zip.readAsStringSync(), 'changed in place');
    expect(page.readAsBytesSync(), [1, 2, 3]);
    expect(service.archiveDownloadInfos[gid], same(info));
  });

  test('a damaged ZIP pauses on every explicit retry and never falls through to an unlock', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
    zip.writeAsStringSync('damaged ZIP');
    info.archiveStatus = ArchiveStatus.downloaded;
    await service.downloadArchive(row, resume: true);
    expect(info.archiveStatus, ArchiveStatus.paused);
    await service.resumeDownloadArchive(gid);
    await reached(gid, ArchiveStatus.paused);
    expect(zip.readAsStringSync(), 'damaged ZIP');
    expect(page.readAsBytesSync(), [1, 2, 3]);
    await service.deleteArchive(gid);
    expect(service.archives, isEmpty);
  });

  test('a linked destination blocks publication without losing the staged ZIP or following the link', () async {
    final work = await beginUnpack();
    final original = page.renameSync(path.join(root.path, 'other.jpg'));
    final link = Link(page.path)..createSync(original.path);
    work.resume.complete();
    await work.running;
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(link.existsSync(), isTrue);
    expect(original.readAsBytesSync(), [1, 2, 3]);
    expect(zip.existsSync(), isTrue);
    link.deleteSync();
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
    expect(original.readAsBytesSync(), [1, 2, 3]);
  }, skip: Platform.isWindows);

  test('pause waits for unpacking, publishes metadata and awaits optional ZIP cleanup', () async {
    final work = await beginUnpack();
    var paused = false;
    final pause = service.pauseDownloadArchive(gid).whenComplete(() => paused = true);
    await Future<void>.delayed(Duration.zero);
    expect(paused, isFalse);
    work.resume.complete();
    await pause;
    await work.running;
    expect(info.archiveStatus, ArchiveStatus.completed);
    expect(page.readAsBytesSync(), [7, 8, 9]);
    expect(zip.existsSync(), isFalse);
    expect(partial.existsSync(), isTrue);
    expect(jsonDecode(File(path.join(folder.path, 'ametadata')).readAsStringSync()), row.toJson());
    expect(await ArchiveDao.selectArchives(), [row]);
  });

  for (final (existing, keepZip) in [(true, false), (false, false), (true, true), (false, true)]) {
    test('a deferred completion failure restores every original (existing=$existing, keepZip=$keepZip)', () async {
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
      downloadSetting.deleteArchiveFileAfterDownload.value = !keepZip;
      if (!existing) {
        folder.renameSync(path.join(root.path, 'original'));
      } else {
        final old = row.copyWith(tags: 'artist:old');
        File(path.join(folder.path, 'ametadata')).writeAsStringSync(jsonEncode(old.toJson()));
        File(path.join(folder.path, 'nested', '1.jpg'))..createSync(recursive: true)..writeAsStringSync('previous');
      }
      final archive = Archive()
        ..addFile(ArchiveFile('1.jpg', 3, [7, 8, 9]))
        ..addFile(ArchiveFile('2.jpg', 1, [2]))
        ..addFile(ArchiveFile('nested/1.jpg', 1, [3]))
        ..addFile(ArchiveFile('new/1.jpg', 1, [4]));
      zip.writeAsBytesSync(ZipEncoder().encode(archive)!);
      final before = _contents(downloads);
      await appDb.customStatement('PRAGMA foreign_keys = ON');
      await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES archive_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
      await appDb.customStatement('''
        CREATE TRIGGER fail_commit AFTER UPDATE OF archive_status_index ON archive_downloaded_v2
        WHEN NEW.archive_status_index = ${ArchiveStatus.completed.code} BEGIN INSERT INTO hold VALUES(-1); END
      ''');
      info.archiveStatus = ArchiveStatus.downloaded;
      await service.downloadArchive(row, resume: true);
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
      expect(folder.existsSync(), existing);
      expect(_contents(downloads), before);
      expect(downloads.listSync().where((f) => path.basename(f.path).startsWith('.jhentai-')), isEmpty);
      await appDb.customStatement('DROP TRIGGER fail_commit');
      if (keepZip) {
        await service.deleteArchive(gid);
        expect(await ArchiveDao.selectArchives(), isEmpty);
      } else {
        await service.resumeDownloadArchive(gid);
        await reached(gid);
        expect(page.readAsBytesSync(), [7, 8, 9]);
        expect(zip.existsSync(), isFalse);
      }
      await verifyRestore();
    });
  }

  test('a mid-merge error restores overwritten pages, metadata and the original ZIP', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
    final before = _contents(downloads);
    final fault = _FailAfterPage(page);
    info.archiveStatus = ArchiveStatus.downloaded;
    await IOOverrides.runWithIOOverrides(() => service.downloadArchive(row, resume: true), fault);
    expect(fault.fired, isTrue);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(_contents(downloads), before);
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
  });

  test('a ZIP with two names for one page stays recoverable and never replaces the old edition', () async {
    await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
    final archive = Archive()
      ..addFile(ArchiveFile('1.jpg', 2, [7, 8]))
      ..addFile(ArchiveFile('./1.jpg', 2, [6, 9]));
    zip.writeAsBytesSync(ZipEncoder().encode(archive)!);
    final before = _contents(downloads);
    info.archiveStatus = ArchiveStatus.downloaded;
    await service.downloadArchive(row, resume: true);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
    expect(_contents(downloads), before);
    expect(page.readAsBytesSync(), [1, 2, 3]);
    await restart();
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(_contents(downloads), before);
  });

  for (final name in ['', 'note.txt', 'empty.jpg', 'nested/1.png']) {
    test('a ZIP with no readable page ($name) stays paused and intact', () async {
      await start(source: row.copyWith(archiveStatusCode: ArchiveStatus.paused.code));
      final archive = Archive();
      if (name.isNotEmpty) {
        archive.addFile(name == 'empty.jpg' ? ArchiveFile(name, 0, <int>[]) : ArchiveFile(name, 1, [1]));
      }
      zip.writeAsBytesSync(ZipEncoder().encode(archive)!);
      final before = _contents(downloads);
      info.archiveStatus = ArchiveStatus.downloaded;
      await service.downloadArchive(row, resume: true);
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect(_contents(downloads), before);
    });
  }

  test('a failed completion write preserves the ZIP and leaves the task resumable', () async {
    final work = await beginUnpack();
    await appDb.customStatement('''
      CREATE TRIGGER refuse_finish BEFORE UPDATE ON archive_downloaded_v2
      WHEN NEW.archive_status_index = ${ArchiveStatus.completed.code} BEGIN SELECT RAISE(IGNORE); END
    ''');
    work.resume.complete();
    await work.running;
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
    expect(page.readAsBytesSync(), [1, 2, 3]);
    expect(zip.existsSync(), isTrue);
    await appDb.customStatement('DROP TRIGGER refuse_finish');
    await service.resumeDownloadArchive(gid);
    await reached(gid);
    expect(page.readAsBytesSync(), [7, 8, 9]);
    expect(zip.existsSync(), isFalse);
  });
}

Map<String, List<int>> _contents(Directory root) => {
      for (final file in root.listSync(recursive: true, followLinks: false).whereType<File>())
        path.relative(file.path, from: root.path): file.readAsBytesSync(),
    };

void _copyFiles(Directory source, Directory target) {
  for (final file in source.listSync(recursive: true, followLinks: false).whereType<File>()) {
    final output = File(path.join(target.path, path.relative(file.path, from: source.path)));
    output.parent.createSync(recursive: true);
    file.copySync(output.path);
  }
}

class _Worker implements JDownloadTask {
  _Worker(this.savePath, {this.fail = false});

  @override
  final String savePath;
  @override
  String get downloadPath => '$savePath.jdtemp';
  @override
  TaskStatus status = TaskStatus.completed;
  final bool fail;
  int calls = 0;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> dispose() async {
    calls++;
    started.complete();
    await release.future;
    if (fail) {
      throw const FileSystemException('failed to close');
    }
    if (File(downloadPath).existsSync()) {
      throw StateError('partial file was not staged');
    }
    status = TaskStatus.disposed;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowWorker extends _Worker {
  _SlowWorker(super.savePath) {
    status = TaskStatus.none;
  }
  final pausing = Completer<void>();
  final lateFinish = Completer<void>();

  @override
  int get currentBytes => 1;

  @override
  int get isolateCount => 1;

  @override
  Future<void> start() async {
    status = TaskStatus.downloading;
    started.complete();
    await lateFinish.future;
    status = TaskStatus.completed;
  }

  @override
  Future<void> pause() async {
    pausing.complete();
    await release.future;
    status = TaskStatus.paused;
  }
}

final class _DropStagedPage extends IOOverrides {
  final _original = Zone.current;
  void Function(String)? interrupt;

  @override
  FileSystemEntityType fseGetTypeSync(String name, bool followLinks) {
    interrupt?.call(name);
    return _original.run(() => FileSystemEntity.typeSync(name, followLinks: followLinks));
  }
}

final class _FailAfterPage extends IOOverrides {
  _FailAfterPage(this.page);
  final File page;
  final _original = Zone.current;
  bool fired = false;

  @override
  FileSystemEntityType fseGetTypeSync(String name, bool followLinks) {
    if (!fired && page.existsSync() && page.readAsBytesSync().first == 7) {
      fired = true;
      throw const FileSystemException('Interrupted publication');
    }
    return _original.run(() => FileSystemEntity.typeSync(name, followLinks: followLinks));
  }
}

final class _FailSecondMove extends IOOverrides {
  _FailSecondMove(this.folder, this.zip);

  final Directory folder;
  final File zip;
  final _original = Zone.current;
  bool fired = false;

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    if (!fired && path == zip.path && !folder.existsSync()) {
      fired = true;
      throw const FileSystemException('ZIP became unavailable');
    }
    return _original.run(() => FileSystemEntity.typeSync(path, followLinks: followLinks));
  }
}

class _Offline extends EHRequest {
  @override
  ProxyConfig? currentProxyConfig() => null;

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async => throw StateError('No online details in archive tests');

  @override
  Future<T> requestUnlockArchive<T>({required String url, required bool isOriginal, CancelToken? cancelToken, HtmlParser<T>? parser}) async =>
      throw StateError('Retrying a local ZIP must not request a new unlock');
}

class _SilentLog extends LogService {
  @override
  void download(Object msg) {}

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
