import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/drift.dart' show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_download_batch_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late Directory root;
  late Directory downloads;
  late File database;
  late _PageWrites writes;
  late GalleryDownloadService service;

  setUp(() async {
    final previousDb = appDb;
    final previousPath = pathService;
    final previousSettings = downloadSetting;
    final previousLog = log;
    root = await Directory.systemTemp.createTemp('jhentai-restore-');
    downloads = await Directory(path.join(root.path, 'downloads')).create();
    database = File(path.join(root.path, 'sample.sqlite'));
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    log = _SilentLog();
    writes = _PageWrites();
    appDb = AppDb.forTesting(NativeDatabase(database).interceptWith(writes));
    service = GalleryDownloadService();
    addTearDown(() async {
      await service.shutdown();
      Get.reset();
      await appDb.close();
      appDb = previousDb;
      pathService = previousPath;
      downloadSetting = previousSettings;
      log = previousLog;
      await root.delete(recursive: true);
    });
  });

  File writeBook(String folder, Map<String, dynamic> gallery, List<Object?> images) {
    final file = File(path.join(downloads.path, folder, GalleryDownloadService.metadataFileName));
    file.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'gallery': gallery, 'images': jsonEncode(images)}));
    return file;
  }

  Future<File> staleBook(int gid) async {
    final row = _gallery(gid);
    await GalleryDao.insertGalleryIfAbsent(row);
    final images = [_page(0), _page(1)];
    for (final (serial, image) in images.indexed) {
      await GalleryImageDao.insertImage(ImageData(
        gid: gid,
        serialNo: serial,
        url: image.url,
        path: path.join('downloads', '$gid - Stale', '$serial.jpg'),
        imageHash: 'old-$serial',
        downloadStatusIndex: DownloadStatus.downloaded.index,
      ));
    }
    final metadata = writeBook('$gid - Moved', row.copyWith(groupName: 'Backup', tags: 'backup').toJson(), images.map((i) => i.toJson()).toList());
    for (final serial in [0, 1]) {
      File(path.join(metadata.parent.path, '$serial.jpg')).writeAsBytesSync([gid, serial]);
    }
    return metadata;
  }

  test('a failed path repair keeps the old task, pages, pending batch and files until a single successful retry', () async {
    const gid = 41;
    final metadata = await staleBook(gid);
    final sentinel = File(path.join(downloads.path, '$gid - Stale', 'keep.txt'))..createSync(recursive: true);
    sentinel.writeAsStringSync('unrelated');
    await service.doInitBean();
    final original = service.galleries.single;
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    await peer.customStatement("UPDATE gallery_downloaded_v2 SET priority = 2, sort_order = 3, tags = 'peer', tag_refresh_time = NULL");
    final before = (await GalleryDao.selectQueueEntries(peer)).single;
    final pages = await GalleryImageDao.selectImagesByGalleryId(gid);
    final run = (taskId: before.taskId, attempt: before.attempt);
    const sibling = (taskId: 'other', attempt: 1);
    await GalleryDownloadBatchDao.addMembers(appDb, 'restore', [run, sibling]);
    await GalleryDownloadBatchDao.settleMembers(appDb, [sibling], GalleryDownloadBatchOutcome.completed);
    final summaries = <GalleryDownloadNotificationSummary>[];
    final changes = <String?>[];
    addTearDown(service.notificationSummaries.listen(summaries.add).cancel);
    addTearDown(service.completedGalleryChanges.listen((id) => changes.add(service.galleryDownloadInfos[id]?.taskId)).cancel);
    final files = _contents(downloads);
    final confirmation = Platform.isMacOS ? await service.checkGalleryRepair(original) : null;

    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('''
      CREATE TABLE deferred_failure (gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)
    ''');
    const secondPage = 'INSERT ON image WHEN NEW.serialNo = 1';
    for (final (target, failure) in [
      if (Platform.isMacOS) ('UPDATE ON gallery_download_batch_member', "SELECT RAISE(ABORT, 'reject settlement')"),
      ('INSERT ON gallery_downloaded_v2', 'SELECT RAISE(IGNORE)'),
      ('INSERT ON gallery_group', "SELECT RAISE(ABORT, 'reject group')"),
      (secondPage, "SELECT RAISE(ABORT, 'fail second page')"),
      (secondPage, 'SELECT RAISE(IGNORE)'),
      (secondPage, 'INSERT INTO deferred_failure VALUES (-1)'),
      ('INSERT ON gallery_group', 'SELECT RAISE(IGNORE)'),
    ]) {
      await appDb.customStatement('''
        CREATE TRIGGER fail_restore BEFORE $target
        BEGIN $failure; END
      ''');
      expect(await service.restoreTasks(), 0, reason: '$target / $failure');
      expect(await GalleryDao.selectQueueEntries(peer), [before]);
      expect(await peer.select(peer.galleryGroup).get(), isEmpty);
      expect(await GalleryImageDao.selectImagesByGalleryId(gid), pages);
      expect(service.galleries.single, same(original));
      expect(original.cancelToken.isCancelled, isFalse);
      expect(changes, isEmpty);
      expect(summaries, isEmpty);
      final members = await peer.customSelect('SELECT outcome FROM gallery_download_batch_member ORDER BY outcome').get();
      expect(members.map((row) => row.data['outcome']), [null, GalleryDownloadBatchOutcome.completed.index]);
      expect(_contents(downloads), files);
      await appDb.customStatement('DROP TRIGGER fail_restore');
    }

    if (confirmation != null) {
      expect(confirmation.issues, hasLength(2));
      final result = await service.repairGalleryPages(confirmation, cancelToken: CancelToken()..cancel());
      expect(result.status, GalleryRepairResultStatus.cancelled);
    }
    expect(await Future.wait([service.restoreTasks(), service.restoreTasks()]), [1, 1]);
    final repaired = service.galleries.single;
    expect(repaired.taskId, isNot(before.taskId));
    expect(original.cancelToken.isCancelled, isTrue);
    expect(changes, [repaired.taskId]);
    expect(repaired.toGalleryDownloadedData(), before.gallery.copyWith(sanitizedTitle: const Value('Moved')));
    expect((await GalleryDao.selectQueueEntries(peer)).single.gallery, repaired.toGalleryDownloadedData());
    expect((jsonDecode(metadata.readAsStringSync()) as Map)['gallery'], repaired.toGalleryDownloadedData().toJson());
    final rows = await GalleryImageDao.selectImagesByGalleryId(gid);
    expect(rows.map((row) => row.serialNo), [0, 1]);
    for (final row in rows) {
      expect(row.path, path.join('downloads', '$gid - Moved', '${row.serialNo}.jpg'));
      expect(File(path.join(root.path, row.path)).readAsBytesSync(), [gid, row.serialNo]);
    }
    expect(sentinel.readAsStringSync(), 'unrelated');
    expect(await service.restoreTasks(), 0);
    if (Platform.isMacOS) {
      expect(summaries, [(id: 'batch-restore', completed: 1, failed: 0)]);
      expect(await peer.customSelect('SELECT * FROM gallery_download_batch_member').get(), isEmpty);
    }
  });

  test('a replaced task and a group changed back by another connection cannot be repaired by an old window', () async {
    await staleBook(42);
    await staleBook(43);
    await service.doInitBean();
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    await peer.customStatement('DELETE FROM image WHERE gid = 42');
    await peer.customStatement('DELETE FROM gallery_downloaded_v2 WHERE gid = 42');
    await peer.into(peer.galleryDownloaded).insert(_gallery(42));
    await peer.customStatement("UPDATE gallery_downloaded_v2 SET group_name = 'another' WHERE gid = 43");
    await peer.customStatement("UPDATE gallery_downloaded_v2 SET group_name = 'Saved' WHERE gid = 43");
    final entries = await GalleryDao.selectQueueEntries(peer);
    final pages = await appDb.select(appDb.image).get();
    final files = _contents(downloads);
    expect(await service.restoreTasks(), 0);
    expect(await GalleryDao.selectQueueEntries(peer), entries);
    expect(await appDb.select(appDb.image).get(), pages);
    expect(_contents(downloads), files);
  });

  test('a damaged or unrelated snapshot cannot displace an existing task', () async {
    final broken = await staleBook(44);
    final foreign = await staleBook(45);
    final sparse = await staleBook(46);
    writeBook(path.basename(broken.parent.path), _gallery(44).toJson(), [_page(0).toJson(), {'url': 123}]);
    writeBook(path.basename(foreign.parent.path), _gallery(45).copyWith(token: 'other').toJson(), [_page(0).toJson(), _page(1).toJson()]);
    writeBook(path.basename(sparse.parent.path), _gallery(46).toJson(), [_page(0).toJson(), null]);
    await service.doInitBean();
    final entries = await GalleryDao.selectQueueEntries(appDb);
    final pages = await appDb.select(appDb.image).get();
    final files = _contents(downloads);
    expect(await service.restoreTasks(), 0);
    expect(await GalleryDao.selectQueueEntries(appDb), entries);
    expect(await appDb.select(appDb.image).get(), pages);
    expect(_contents(downloads), files);
  });

  test('restore waits for keep-files deletion and reads the snapshot that survived it', () async {
    final row = _gallery(47);
    await GalleryDao.insertGalleryIfAbsent(row);
    final metadata = writeBook('47 - Stale', row.copyWith(tags: 'obsolete').toJson(), [null, null]);
    final image = File(path.join(metadata.parent.path, '0.jpg'))..writeAsBytesSync([47]);
    final page = ImageData(
      gid: 47,
      serialNo: 0,
      url: _page(0).url,
      path: path.relative(image.path, from: root.path),
      imageHash: 'current',
      downloadStatusIndex: DownloadStatus.downloaded.index,
    );
    await GalleryImageDao.insertImage(page);
    await service.doInitBean();
    final original = service.galleries.single;
    final deleting = service.deleteGallery(original, deleteImages: false);
    final restoring = service.restoreTasks();
    await deleting;
    expect(await restoring, 1);
    expect(service.galleries.single.taskId, isNot(original.taskId));
    expect(service.galleries.single.tags, row.tags);
    expect(await GalleryImageDao.selectImage(47, 0), page);
    expect(image.readAsBytesSync(), [47]);
  });

  test('a moved root or a replaced metadata file rolls back the in-flight repair', () async {
    final metadata = await staleBook(48);
    final moved = Directory(path.join(root.path, 'new'))..createSync();
    final other = File(path.join(moved.path, '48 - Moved', 'metadata'))..createSync(recursive: true);
    other.writeAsStringSync('unrelated');
    final originalFiles = _contents(downloads);
    final otherFiles = _contents(moved);
    await service.doInitBean();
    final original = service.galleries.single;
    final before = await GalleryDao.selectQueueEntries(appDb);
    final pages = await GalleryImageDao.selectImagesByGalleryId(48);
    Future<void> expectRollback() async {
      expect(await service.restoreTasks(), 0);
      expect(await GalleryDao.selectQueueEntries(appDb), before);
      expect(await GalleryImageDao.selectImagesByGalleryId(48), pages);
      expect(service.galleries.single, same(original));
      expect(_contents(moved), otherFiles);
    }

    writes.afterBatch = () => downloadSetting.downloadPath.value = moved.path;
    await expectRollback();
    expect(downloadSetting.downloadPath.value, moved.path);
    expect(_contents(downloads), originalFiles);
    downloadSetting.downloadPath.value = downloads.path;

    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    final config = LocalConfigService(peer);
    await config.write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': moved.path}));
    await expectRollback();
    expect(_contents(downloads), originalFiles);
    await config.write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': downloads.path}));

    final bytes = metadata.readAsBytesSync();
    writes.afterBatch = () {
      final replacement = File('${metadata.path}.new')..writeAsStringSync('externally replaced');
      replacement.renameSync(metadata.path);
    };
    await expectRollback();
    expect(metadata.readAsStringSync(), 'externally replaced');
    metadata.writeAsBytesSync(bytes);
    expect(await service.restoreTasks(), 1);
    expect(service.galleries.single.sanitizedTitle, 'Moved');
    expect(_contents(moved), otherFiles);
  });

  test('nested tags and explicit null survive disk round trips, missing legacy fields receive defaults', () async {
    await service.doInitBean();
    final current = _gallery(51);
    final nullable = _gallery(52).copyWith(tagRefreshTime: const Value(null));
    final legacy = _gallery(53).toJson()
      ..remove('tags')
      ..remove('tagRefreshTime')
      ..remove('sanitizedTitle')
      ..remove('sortOrder')
      ..remove('priority')
      ..remove('groupName')
      ..remove('downloadOriginalImage');
    final pages = [_page(0).toJson(), _page(1).toJson()];
    final files = [
      writeBook('51 - Stale', current.toJson(), pages),
      writeBook('52 - Stale', nullable.toJson(), pages),
      writeBook('53 - Legacy', legacy, pages),
    ];
    expect(await service.restoreTasks(), 3);
    for (final row in [current, nullable]) {
      expect(await GalleryDao.selectGallery(row.gid), row);
      expect(service.galleryDownloadInfos[row.gid]!.tags, row.tags);
      expect((jsonDecode(files[row.gid - 51].readAsStringSync()) as Map)['gallery'], row.toJson());
    }
    final old = (await GalleryDao.selectGallery(53))!;
    expect((old.tags, old.sanitizedTitle, old.groupName, old.priority), ('', 'Legacy', 'default', GalleryDownloadService.defaultDownloadGalleryPriority));
    expect(DateTime.tryParse(old.tagRefreshTime!), isNotNull);
    expect((jsonDecode(files.last.readAsStringSync()) as Map)['gallery'], old.toJson());
  });

  test('bad files and image slots cannot redirect restore, overwrite damaged metadata or renumber valid pages', () async {
    await service.doInitBean();
    final good = _page(0).toJson();
    final row = _gallery(61).copyWith(pageCount: 4);
    final damaged = writeBook('61 - Partial', row.toJson(), [
      good,
      {...good, 'downloadStatus': -1},
      _page(2).toJson(),
      {...good, 'url': 'https://example.invalid/page/unsafe'},
    ]);
    writeBook('62 - Malformed', _gallery(62).toJson(), []).writeAsStringSync('{');
    writeBook('63 - Wrong gid', _gallery(64).toJson(), [good]);
    writeBook('unrelated', _gallery(65).toJson(), [good]);
    writeBook('66 - Invalid', _gallery(66).copyWith(downloadStatusIndex: 999).toJson(), [good]);
    writeBook('67 - Oversize', _gallery(67).copyWith(pageCount: 1000000000).toJson(), [good]);
    final external = Directory(path.join(root.path, 'external'))..createSync();
    final linked = writeBook('68 - Link', _gallery(68).toJson(), [good]).renameSync(path.join(external.path, 'metadata'));
    Link(path.join(downloads.path, '68 - Link', 'metadata')).createSync(linked.path);
    Link(path.join(downloads.path, '68 - External')).createSync(external.path);
    final before = _contents(downloads);
    final linkedBytes = linked.readAsBytesSync();
    writeBook('69 - Waiting', _gallery(69).copyWith(downloadStatusIndex: DownloadStatus.downloading.index).toJson(), [good, null]);

    expect(await service.restoreTasks(), 2);
    expect(service.galleryDownloadInfos.keys, unorderedEquals([61, 69]));
    expect(service.galleryDownloadActivity(69), GalleryDownloadActivity.paused);
    expect(service.galleryDownloadActivity(61), GalleryDownloadActivity.paused);
    expect(service.galleryDownloadInfos[61]!.downloadProgress.hasDownloaded, [true, false, true, false]);
    final rows = await GalleryImageDao.selectImagesByGalleryId(61);
    expect(rows.map((r) => r.serialNo), [0, 2]);
    expect(rows.last.path, path.join('downloads', '61 - Partial', '2.jpg'));
    expect(damaged.readAsBytesSync(), before[path.relative(damaged.path, from: downloads.path)]);
    expect(linked.readAsBytesSync(), linkedBytes);
    expect(_contents(downloads)..removeWhere((name, _) => name.startsWith('69 - ')), before);
  });

  Future<ArchiveDownloadService> startArchives([List<ArchiveDownloadedData> rows = const []]) async {
    for (final row in rows) {
      await appDb.into(appDb.archiveDownloaded).insert(row);
    }
    final archives = ArchiveDownloadService();
    await archives.doInitBean();
    addTearDown(() => Get.delete<ArchiveDownloadService>(force: true));
    return archives;
  }

  File writeArchive(String folder, Map<String, dynamic> metadata) {
    final file = File(path.join(downloads.path, folder, ArchiveDownloadService.metadataFileName));
    file.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(metadata));
    File(path.join(file.parent.path, '1.jpg')).writeAsBytesSync([1, 2, 3]);
    return file;
  }

  test('archive path repair leaves the old path and cover alone on failure and retains current settings on retry', () async {
    final row = _archive(71);
    final archives = await startArchives([row]);
    final original = archives.archiveDownloadInfos[row.gid]!;
    final oldCover = archives.getLocalArchiveCover(row.gid)!;
    expect(await oldCover, isNull);
    final metadata = writeArchive('Archive - 71 - Moved', row.copyWith(groupName: 'Backup', tags: 'backup').toJson());
    final files = _contents(downloads);
    await appDb.customStatement('''
      CREATE TRIGGER reject_repair BEFORE UPDATE OF sanitized_title ON archive_downloaded_v2
      BEGIN SELECT RAISE(ABORT, 'reject archive repair'); END
    ''');
    expect(await archives.restoreTasks(), 0);
    expect(archives.archives.single, row);
    expect(await ArchiveDao.selectArchives(), [row]);
    expect(archives.getLocalArchiveCover(row.gid), same(oldCover));
    expect(_contents(downloads), files);
    await appDb.customStatement('DROP TRIGGER reject_repair');

    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    final withUrls = row.copyWith(
      downloadPageUrl: const Value('https://example.invalid/session'),
      downloadUrl: const Value('https://example.invalid/temporary.zip'),
    );
    await peer.into(peer.archiveDownloaded).insertOnConflictUpdate(withUrls);
    await peer.customStatement("UPDATE archive_downloaded_v2 SET group_name = 'New group', sort_order = 7, tags = 'peer', tag_refresh_time = NULL");
    expect(await archives.restoreTasks(), 1);
    final saved = withUrls.copyWith(
      groupName: 'New group',
      sortOrder: 7,
      tags: 'peer',
      tagRefreshTime: const Value(null),
      sanitizedTitle: const Value('Moved'),
    );
    expect((original.group, original.sortOrder), ('New group', 7));
    expect(archives.allGroups, contains('New group'));
    expect(archives.archives.single, saved);
    expect(archives.archiveDownloadInfos[row.gid], same(original));
    expect(await ArchiveDao.selectArchives(), [saved]);
    expect(jsonDecode(metadata.readAsStringSync()), saved.copyWith(downloadPageUrl: const Value(null), downloadUrl: const Value(null)).toJson());
    final cover = (await archives.getLocalArchiveCover(row.gid))!;
    expect(cover.path, path.join(metadata.parent.path, '1.jpg'));
    expect(cover.readAsBytesSync(), [1, 2, 3]);
  });

  test('archive restore isolates bad metadata, linked paths and failed inserts without removing a peer task', () async {
    final archives = await startArchives();
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    final other = _archive(72);
    await peer.into(peer.archiveDownloaded).insert(other);
    writeArchive('Archive - 70 - No group', _archive(70).copyWith(groupName: 'Absent').toJson());
    await appDb.customStatement('''
      CREATE TRIGGER reject_archive_group BEFORE INSERT ON archive_group WHEN NEW.groupName = 'Absent'
      BEGIN SELECT RAISE(IGNORE); END
    ''');
    writeArchive('Archive - 72 - Other', other.copyWith(groupName: 'Duplicate').toJson());
    writeArchive('Archive - 73 - Blocked', _archive(73).copyWith(groupName: 'Blocked').toJson());
    await appDb.customStatement('''
      CREATE TRIGGER reject_archive BEFORE INSERT ON archive_downloaded_v2 WHEN NEW.gid = 73
      BEGIN SELECT RAISE(ABORT, 'reject archive insertion'); END
    ''');
    writeArchive('Archive - 74 - Invalid', _archive(74).toJson()).writeAsStringSync('broken');
    writeArchive('Archive - 75 - Bad time', _archive(75).copyWith(insertTime: 'invalid').toJson());
    writeArchive('Archive - 76 - Wrong gid', _archive(77).toJson());
    writeArchive('unrelated', _archive(78).toJson());
    final external = Directory(path.join(root.path, 'external'))..createSync();
    final linked = writeArchive('Archive - 79 - Link', _archive(79).toJson()).renameSync(path.join(external.path, 'ametadata'));
    Link(path.join(downloads.path, 'Archive - 79 - Link', 'ametadata')).createSync(linked.path);
    Link(path.join(downloads.path, 'Archive - 79 - External')).createSync(external.path);
    final before = _contents(downloads);
    final linkedBytes = linked.readAsBytesSync();

    final legacy = _archive(80).toJson()
      ..remove('archiveStatusCode')
      ..remove('sanitizedTitle')
      ..remove('parseSource')
      ..remove('tags')
      ..remove('tagRefreshTime');
    final metadata = writeArchive('Archive - 80 - Legacy', legacy);
    final current = _archive(81).copyWith(tagRefreshTime: const Value(null));
    writeArchive('Archive - 81 - Stale', {...current.toJson(), 'downloadUrl': 'https://example.invalid/expired'});

    expect(await Future.wait([archives.restoreTasks(), archives.restoreTasks()]), [2, 2]);
    expect(archives.archiveDownloadInfos.keys, unorderedEquals([80, 81]));
    expect(archives.archiveDownloadInfos[81]!.downloadTask, isNull);
    final stored = await ArchiveDao.selectArchivesByGid([70, 72, 73, 80, 81]);
    expect(stored[70], isNull);
    expect(stored[72], other);
    expect(stored[73], isNull);
    expect(stored[81], current);
    final old = stored[80]!;
    expect((old.sanitizedTitle, old.archiveStatusCode, old.tags, old.parseSource), ('Legacy', ArchiveStatus.completed.code, '', 0));
    expect(DateTime.tryParse(old.tagRefreshTime!), isNotNull);
    expect(jsonDecode(metadata.readAsStringSync()), old.toJson());
    expect((await appDb.select(appDb.archiveGroup).get()).map((row) => row.groupName), ['Saved']);
    expect(_contents(downloads)..removeWhere((name, _) => name.startsWith('Archive - 8')), before);
    expect(linked.readAsBytesSync(), linkedBytes);
    await appDb.customStatement('DROP TRIGGER reject_archive');
    await appDb.customStatement('DROP TRIGGER reject_archive_group');
    expect(await archives.restoreTasks(), 2);
    expect(archives.archiveDownloadInfos.keys, unorderedEquals([70, 73, 80, 81]));
  });
}

GalleryDownloadedData _gallery(int gid) => GalleryDownloadedData(
      gid: gid,
      token: 'test-$gid',
      title: 'Synthetic $gid',
      category: 'Manga',
      pageCount: 2,
      galleryUrl: 'https://example.invalid/gallery/$gid',
      publishTime: '2026-01-01 00:00:00',
      downloadStatusIndex: DownloadStatus.downloaded.index,
      insertTime: '2026-01-02 00:00:00',
      downloadOriginalImage: false,
      priority: 1,
      sortOrder: 4,
      groupName: 'Saved',
      tags: 'other:webtoon',
      tagRefreshTime: '2026-01-03 00:00:00',
      sanitizedTitle: 'Stale',
    );

ArchiveDownloadedData _archive(int gid) => ArchiveDownloadedData(
      gid: gid,
      token: 'test-$gid',
      title: 'Synthetic archive $gid',
      category: 'Manga',
      pageCount: 1,
      galleryUrl: 'https://example.invalid/gallery/$gid',
      coverUrl: 'https://example.invalid/cover.jpg',
      size: 3,
      publishTime: '2026-01-01 00:00:00',
      archiveStatusCode: ArchiveStatus.completed.code,
      archivePageUrl: 'https://example.invalid/archive/$gid',
      isOriginal: false,
      insertTime: '2026-01-02 00:00:00',
      sortOrder: 0,
      groupName: 'Saved',
      tags: 'other:webtoon',
      tagRefreshTime: '2026-01-03 00:00:00',
      parseSource: ArchiveParseSource.official.code,
      sanitizedTitle: 'Stale',
    );

GalleryImage _page(int serial) => GalleryImage(
      url: 'https://example.invalid/$serial.jpg',
      downloadStatus: DownloadStatus.downloaded,
    );

Map<String, Object> _contents(Directory directory) => {
      for (final entry in directory.listSync(recursive: true, followLinks: false))
        path.relative(entry.path, from: directory.path): switch (entry) {
          File() => entry.readAsBytesSync(),
          Link() => entry.targetSync(),
          _ => 'directory',
        },
    };

class _PageWrites extends QueryInterceptor {
  void Function()? afterBatch;

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) async {
    await executor.runBatched(statements);
    final callback = afterBatch;
    afterBatch = null;
    callback?.call();
  }
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
