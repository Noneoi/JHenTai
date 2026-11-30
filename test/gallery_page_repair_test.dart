import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as path;
// The path provider package delegates to this interface.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'fixtures/linked_gallery_pages.dart';

const _gid = 5521;
const _healthy = [1, 10, 100];
final _newImage = base64Decode(
  '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYzLjI0LjEwMAD/2wBDAAgEBAQEBAUFBQUFBQY'
  'GBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABLAA'
  'EBAAAAAAAAAAAAAAAAAAAABwEBAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAABEBA'
  'AAAAAAAAAAAAAAAAAAAAP/AABEIAAIAAgMBIgACEQADEQD/2gAMAwEAAhEDEQA/AL+AD//Z',
);
final _cachedImage = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8X8AAAAASUVORK5CYII=');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory downloads;
  late GalleryDownloadService service;
  late _LoopbackImages network;

  setUpAll(() {
    // The default database remains unopened while each test uses its own path.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jhentai-repair-test-');
    downloads = await Directory(path.join(root.path, 'download')).create();
    final previousDb = appDb;
    final previousPath = pathService;
    final previousSettings = downloadSetting;
    final previousRequest = ehRequest;
    final previousLog = log;
    final previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(root.path);
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    log = _TestLog();
    network = await _LoopbackImages.start();
    ehRequest = network;
    service = GalleryDownloadService();
    addTearDown(() async {
      await service.shutdown();
      await network.close();
      Get.reset();
      await appDb.close();
      appDb = previousDb;
      pathService = previousPath;
      downloadSetting = previousSettings;
      ehRequest = previousRequest;
      log = previousLog;
      PathProviderPlatform.instance = previousPathProvider;
      await root.delete(recursive: true);
    });
  });

  Future<GalleryDownloadedData> insertGallery({int pages = 6, String? oldTitle}) async {
    network.pages = pages;
    final row = GalleryDownloadedData(
      gid: _gid,
      token: '0123456789',
      title: oldTitle ?? 'Synthetic test gallery',
      category: 'Manga',
      galleryUrl: '${network.origin}/gallery',
      pageCount: pages,
      publishTime: '2026-01-01 00:00:00',
      downloadStatusIndex: DownloadStatus.downloaded.index,
      insertTime: '2026-01-02 00:00:00',
      downloadOriginalImage: true,
      priority: 4,
      sortOrder: 2,
      groupName: 'Test group',
      tags: '',
      sanitizedTitle: oldTitle == null ? 'Synthetic test gallery' : null,
    );
    await GalleryDao.insertGalleryIfAbsent(row);
    return row;
  }

  Future<Directory> createDirectory(GalleryDownloadedData row) {
    final title = row.sanitizedTitle ?? DownloadPathResolver.computeLegacySanitizedGalleryTitle(row.title);
    return Directory(path.join(downloads.path, '$_gid - $title')).create();
  }

  Future<ImageData> addRow(Directory directory, int serial) async {
    final data = ImageData(
      gid: _gid,
      serialNo: serial,
      path: path.relative(path.join(directory.path, '$serial.jpg'), from: root.path),
      url: '${network.origin}/regular/$serial.jpg',
      originalImageUrl: '${network.origin}/fullimg.php?page=$serial',
      imageHash: 'test-hash',
      downloadStatusIndex: DownloadStatus.downloaded.index,
    );
    await GalleryImageDao.insertImage(data);
    return data;
  }

  File page(Directory directory, int serial, [String extension = 'jpg']) => File(path.join(directory.path, '$serial.$extension'));

  test('a repaired missing image row survives keep-files deletion and a restarted reader', () async {
    final row = await insertGallery(pages: 4, oldTitle: 'a' * 120);
    final directory = await createDirectory(row);
    final cover = await addRow(directory, 0);
    final metadataOnly = await addRow(directory, 2);
    await GalleryImageDao.deleteImage(_gid, 2);
    final databaseOnly = await addRow(directory, 3);
    for (final serial in [0, 2, 3]) {
      await page(directory, serial).writeAsBytes([..._healthy, serial]);
    }
    final healthyHashes = {
      for (final serial in [0, 2, 3]) serial: await _fileHash(page(directory, serial))
    };
    final metadata = File(path.join(directory.path, 'metadata'));
    final oldCover = GalleryImage.fromImageData(cover).copyWith(originalImageUrl: '${network.origin}/outdated.png');
    await metadata.writeAsString(jsonEncode({
      'gallery': row.copyWith(downloadOriginalImage: false).toJson(),
      'images': jsonEncode([oldCover.toJson(), null, GalleryImage.fromImageData(metadataOnly).toJson(), null]),
    }));
    final metadataHash = await _fileHash(metadata);
    // Valid 2 x 2 JPEG, served by the original-image URL.
    network.imageBytes = base64Decode(
      '/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYzLjI0LjEwMAD/2wBDAAgEBAQEBAUFBQUFBQY'
      'GBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABLAA'
      'EBAAAAAAAAAAAAAAAAAAAABwEBAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAABEBA'
      'AAAAAAAAAAAAAAAAAAAAP/AABEIAAIAAgMBIgACEQADEQD/2gAMAwEAAhEDEQA/AL+AD//Z',
    );

    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    expect(check.issues.map((issue) => issue.pageNumber), [2]);
    expect(await _fileHash(metadata), metadataHash);
    expect(network.requests, isEmpty);
    final repair = await service.repairGalleryPages(check);
    expect(repair.status, GalleryRepairResultStatus.completed);
    expect(repair.restoredPageNumbers, [2]);
    expect(repair.verification?.issues, isEmpty);
    expect(network.requests, ['/gallery?p=0', imagePagePath(2, gid: _gid), '/fullimg.php?page=1']);
    final repairedHash = sha256.convert(network.imageBytes);
    expect(await _fileHash(page(directory, 1)), repairedHash);

    await service.deleteGallery(gallery, deleteImages: false);
    await Get.delete<GalleryDownloadService>(force: true);
    await service.shutdown();
    await appDb.close();
    appDb = AppDb();
    service = GalleryDownloadService();
    await service.doInitBean();
    expect(service.galleries, isEmpty);
    expect(await service.restoreTasks(), 1);
    final restored = service.galleries.single;
    expect(restored.downloadOriginalImage, isTrue);
    expect(restored.sanitizedTitle, DownloadPathResolver.computeLegacySanitizedGalleryTitle(row.title));
    final restoredRows = await GalleryImageDao.selectImagesByGalleryId(_gid);
    expect(restoredRows.map((row) => row.serialNo), [0, 1, 2, 3]);
    expect(restoredRows[0], cover);
    expect(restoredRows[2], metadataOnly);
    expect(restoredRows[3], databaseOnly);

    final previousService = galleryDownloadService;
    galleryDownloadService = service;
    addTearDown(() => galleryDownloadService = previousService);
    final image = await restored.imageAt(1);
    expect(image?.originalImageUrl, '${network.origin}/fullimg.php?page=1');
    final reader = ReadPageState(ReadPageInfo(
      mode: ReadMode.downloaded,
      downloadGallery: restored,
      gid: _gid,
      galleryTitle: row.title,
      initialIndex: 1,
      pageCount: row.pageCount,
      readProgressRecordStorageKey: 'synthetic-reader',
      useSuperResolution: false,
    ));
    addTearDown(reader.dispose);
    expect(reader.images[1], same(image));
    final readerFile = File(DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(reader.images[1]!.path!));
    expect(readerFile.path, page(directory, 1).path);
    expect(await _fileHash(readerFile), repairedHash);
    final codec = await ui.instantiateImageCodec(await readerFile.readAsBytes());
    addTearDown(codec.dispose);
    final frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect((frame.image.width, frame.image.height), (2, 2));
    for (final entry in healthyHashes.entries) {
      expect(await _fileHash(page(directory, entry.key)), entry.value);
    }
  }, skip: !Platform.isMacOS);

  test('exFAT resumes an interrupted first byte after remount and retries a failed SQLite commit', () async {
    final volume = await _TestExfatVolume.create(root, 'resume');
    downloads = volume.mount;
    downloadSetting.downloadPath.value = downloads.path;
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    final cover = await addRow(directory, 0);
    final healthy = await page(directory, 0).writeAsBytes(_healthy);
    final metadata = await File(path.join(directory.path, 'metadata')).writeAsString(jsonEncode({
      'gallery': row.toJson(),
      'images': jsonEncode([GalleryImage.fromImageData(cover).toJson(), null]),
    }));
    final payload = await File('test/fixtures/single_image_save/still.avif').readAsBytes();
    final digest = sha256.convert(payload);
    final image = GalleryImage(url: '${network.origin}/regular/1.jpg', originalImageUrl: '${network.origin}/fullimg.php?page=1');
    final target = page(directory, 1);
    final pending = await _installInterruptedCopy(volume, row, target, 1, image, payload, firstByte: true);
    final previous = await File(path.join(pending.path, 'previous')).create();
    final prefix = await target.readAsBytes();
    expect(prefix, payload.take(1).toList());
    final originalMetadata = await _fileHash(metadata);
    final journal = File(path.join(pending.path, 'journal'));
    final originalJournal = await _fileHash(journal);

    final uuid = volume.uuid;
    await volume.detach();
    // Take another disk number before reattaching the original volume.
    await _TestExfatVolume.create(root, 'other');
    await volume.attach();
    expect(volume.uuid, uuid);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    expect(check.status, GalleryRepairCheckStatus.checked);
    expect(check.issues.map((issue) => (issue.pageNumber, issue.kind)), [(2, GalleryRepairIssueKind.interrupted)]);
    expect(await target.readAsBytes(), prefix);
    expect(await _fileHash(journal), originalJournal);
    expect(await _fileHash(metadata), originalMetadata);
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [cover]);

    final otherProcess = await Process.start('/usr/bin/perl', [
      '-MFcntl=:flock',
      '-e',
      r'$|=1; open my $dir,"<",$ARGV[0] or die $!; flock $dir,LOCK_EX or die $!; print "locked\n"; <STDIN>;',
      directory.path,
    ]);
    try {
      expect(await otherProcess.stdout.transform(utf8.decoder).transform(const LineSplitter()).first, 'locked');
      expect((await service.repairGalleryPages(check)).status, GalleryRepairResultStatus.busy);
      expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.busy);
      expect(await target.readAsBytes(), prefix);
      expect(await _fileHash(journal), originalJournal);
    } finally {
      await otherProcess.stdin.close();
      expect(await otherProcess.exitCode, 0);
    }

    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('CREATE TABLE repair_parent (id INTEGER PRIMARY KEY)');
    await appDb.customStatement('CREATE TABLE repair_child (id INTEGER REFERENCES repair_parent(id) DEFERRABLE INITIALLY DEFERRED)');
    await appDb.customStatement('CREATE TRIGGER repair_guard AFTER INSERT ON image BEGIN INSERT INTO repair_child VALUES (NEW.gid); END');
    final failed = await service.repairGalleryPages(await service.checkGalleryRepair(gallery));
    expect(failed.status, GalleryRepairResultStatus.ioError);
    expect(failed.failedPageNumbers, [2]);
    expect(failed.verification?.issues.single.kind, GalleryRepairIssueKind.interrupted);
    expect(await _fileHash(target), digest);
    expect(await _fileHash(metadata), originalMetadata);
    expect(await _fileHash(journal), originalJournal);
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [cover]);
    await appDb.customStatement('DROP TRIGGER repair_guard');

    final result = await service.repairGalleryPages(await service.checkGalleryRepair(gallery));
    expect(result.status, GalleryRepairResultStatus.completed);
    expect(result.restoredPageNumbers, [2]);
    expect(result.verification?.issues, isEmpty);
    expect(await target.length(), payload.length);
    expect(await _fileHash(target), digest);
    expect(await pending.exists(), isFalse);
    expect(await previous.exists(), isFalse);
    expect(await healthy.readAsBytes(), _healthy);
    expect(network.requests, isEmpty);
    final repaired = (await GalleryImageDao.selectImagesByGalleryId(_gid)).last;
    expect(repaired.serialNo, 1);
    expect(repaired.originalImageUrl, image.originalImageUrl);

    await service.deleteGallery(gallery, deleteImages: false);
    await Get.delete<GalleryDownloadService>(force: true);
    await service.shutdown();
    await appDb.close();
    appDb = AppDb();
    service = GalleryDownloadService();
    await service.doInitBean();
    expect(await service.restoreTasks(), 1);
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [cover, repaired]);
    final restored = await service.galleries.single.imageAt(1);
    final restoredPath = DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(restored!.path!);
    expect(await _fileHash(File(path.normalize(restoredPath))), digest);
  }, skip: !Platform.isMacOS);

  test('exFAT preserves an unknown replacement and accepts an exact manually supplied page without rewriting it', () async {
    final volume = await _TestExfatVolume.create(root, 'manual');
    downloads = volume.mount;
    downloadSetting.downloadPath.value = downloads.path;
    final row = await insertGallery(pages: 1);
    final directory = await createDirectory(row);
    final target = page(directory, 0);
    final payload = await File('test/fixtures/single_image_save/still.avif').readAsBytes();
    final image = GalleryImage(url: '${network.origin}/regular/0.jpg', originalImageUrl: '${network.origin}/fullimg.php?page=0');
    final pending = await _installInterruptedCopy(volume, row, target, 0, image, payload);
    final journal = File(path.join(pending.path, 'journal'));
    final trustedJournal = await journal.readAsString();
    await service.doInitBean();
    final gallery = service.galleries.single;
    final confirmation = await service.checkGalleryRepair(gallery);
    expect(confirmation.issues.single.kind, GalleryRepairIssueKind.interrupted);

    // A new inode must stay untouched even when its bytes form the same prefix.
    final originalTag = (await _command('/usr/bin/xattr', ['-p', 'com.jhentai.repair-copy', target.path])).trim();
    final replacement = await File(path.join(directory.path, 'replacement')).writeAsBytes(await target.readAsBytes());
    await target.delete();
    await replacement.rename(target.path);
    final unknown = await _fileHash(target);
    expect((await service.repairGalleryPages(confirmation)).status, GalleryRepairResultStatus.ioError);
    expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.ioError);
    expect(await _fileHash(target), unknown);
    expect(await journal.readAsString(), trustedJournal);
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), isEmpty);

    await _command('/usr/bin/xattr', ['-w', 'com.jhentai.repair-copy', originalTag, target.path]);
    expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.ioError);
    expect(await _fileHash(target), unknown);

    await target.writeAsBytes(payload);
    // A journal from a different volume leaves both the page and records alone.
    await journal.writeAsString(trustedJournal.replaceFirst(volume.uuid, '11111111111111111111111111111111'));
    expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.ioError);
    expect(await _fileHash(target), sha256.convert(payload));

    final unknownMarker = await journal.rename(path.join(pending.path, 'unknown-journal'));
    expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.ioError);
    expect(await unknownMarker.exists(), isTrue);
    expect(await _fileHash(target), sha256.convert(payload));

    await journal.writeAsString(trustedJournal);
    final before = await _command('/usr/bin/stat', ['-f', '%i %Fm', target.path]);
    final exact = await service.checkGalleryRepair(gallery);
    expect(exact.issues.single.kind, GalleryRepairIssueKind.interrupted);
    final result = await service.repairGalleryPages(exact);
    expect(result.restoredPageNumbers, [1]);
    expect(result.verification?.issues, isEmpty);
    expect(await _fileHash(target), sha256.convert(payload));
    expect(await _command('/usr/bin/stat', ['-f', '%i %Fm', target.path]), before);
    expect(await pending.exists(), isFalse);
    expect(network.requests, isEmpty);
  }, skip: !Platform.isMacOS);

  test('exFAT repairs missing and zero-byte pages at their regular names', () async {
    final volume = await _TestExfatVolume.create(root, 'fresh');
    downloads = volume.mount;
    downloadSetting.downloadPath.value = downloads.path;
    final row = await insertGallery(pages: 3);
    final directory = await createDirectory(row);
    await page(directory, 0).writeAsBytes(_healthy);
    await page(directory, 2).create();
    network.imageBytes = await File('test/fixtures/single_image_save/still.avif').readAsBytes();
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    expect(check.issues.map((issue) => issue.kind), [GalleryRepairIssueKind.missing, GalleryRepairIssueKind.empty]);
    final result = await service.repairGalleryPages(check);
    expect(result.status, GalleryRepairResultStatus.completed);
    expect(result.restoredPageNumbers, [2, 3]);
    expect(result.verification?.issues, isEmpty);
    expect(await page(directory, 0).readAsBytes(), _healthy);
    expect(await page(directory, 1).readAsBytes(), network.imageBytes);
    expect(await page(directory, 2).readAsBytes(), network.imageBytes);
    expect(directory.listSync().any((entry) => path.basename(entry.path).startsWith('.jhentai-repair-pending-')), isFalse);
  }, skip: !Platform.isMacOS);

  test('failure to publish restore metadata rolls back the page and allows retry', () async {
    final row = await insertGallery(pages: 1);
    final directory = await createDirectory(row);
    final oldImage = await addRow(directory, 0);
    final emptyPage = await page(directory, 0).create();
    final metadata = File(path.join(directory.path, 'metadata'));
    await metadata.writeAsString(jsonEncode({'gallery': row.toJson(), 'images': '[null]'}));
    final oldHash = await _fileHash(metadata);
    await service.doInitBean();
    final gallery = service.galleries.single;
    await _chflags(metadata, 'uchg');
    try {
      final check = await service.checkGalleryRepair(gallery);
      final failure = await service.repairGalleryPages(check);
      expect(failure.status, GalleryRepairResultStatus.ioError);
      expect(failure.restoredPageNumbers, isEmpty);
      expect(failure.failedPageNumbers, [1]);
      expect(await emptyPage.length(), 0);
      expect(await _fileHash(metadata), oldHash);
      expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [oldImage]);
      expect(directory.listSync().map((entity) => path.basename(entity.path)), unorderedEquals(['0.jpg', 'metadata']));
    } finally {
      await _chflags(metadata, 'nouchg');
    }
    final retry = await service.checkGalleryRepair(gallery);
    expect((await service.repairGalleryPages(retry)).restoredPageNumbers, [1]);
    expect(await _fileHash(emptyPage), sha256.convert(_newImage));
    expect(await _fileHash(metadata), isNot(oldHash));
  }, skip: !Platform.isMacOS);

  for (final changeRows in [true, false]) {
    test('rereads ${changeRows ? 'image rows' : 'metadata'} between page commits', () async {
      final row = await insertGallery(pages: 3);
      final directory = await createDirectory(row);
      final images = [for (int serial = 0; serial < 3; serial++) await addRow(directory, serial)];
      final changed = images[2].copyWith(imageHash: 'updated-between-pages');
      await page(directory, 2).writeAsBytes(_healthy);
      final metadata = File(path.join(directory.path, 'metadata'));
      await service.doInitBean();
      final gallery = service.galleries.single;
      final check = await service.checkGalleryRepair(gallery);
      expect(check.issues.map((issue) => issue.pageNumber), [1, 2]);

      final pending = network.hold('/fullimg.php?page=1');
      final repairing = service.repairGalleryPages(check);
      await pending.arrived.future;
      String? foreign;
      try {
        if (changeRows) {
          await GalleryImageDao.upsertImage(changed);
        } else {
          final current = await metadata.readAsString();
          foreign = current.replaceFirst('"token":"${row.token}"', '"token":"9876543210"');
          expect(foreign, isNot(current));
          await metadata.writeAsString(foreign);
        }
      } finally {
        pending.release.complete();
      }

      final result = await repairing;
      expect(await page(directory, 0).readAsBytes(), _newImage);
      if (changeRows) {
        expect(result.status, GalleryRepairResultStatus.completed);
        expect(result.restoredPageNumbers, [1, 2]);
        expect(await page(directory, 1).readAsBytes(), _newImage);
        final saved = jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
        final savedImages = jsonDecode(saved['images'] as String) as List;
        expect(savedImages[2], GalleryImage.fromImageData(changed).toJson());
      } else {
        expect(result.status, GalleryRepairResultStatus.ioError);
        expect(result.restoredPageNumbers, [1]);
        expect(result.failedPageNumbers, [2]);
        expect(await page(directory, 1).exists(), isFalse);
        expect(await metadata.readAsString(), foreign);
      }
    }, skip: !Platform.isMacOS);
  }

  test('checks sparse records and repairs only the confirmed missing or empty pages', () async {
    final originalRow = await insertGallery();
    final directory = await createDirectory(originalRow);
    final healthyRecord = await addRow(directory, 0);
    await addRow(directory, 1);
    await page(directory, 0).writeAsBytes(_healthy);
    final healthyMtime = DateTime.utc(2026, 1, 1);
    await page(directory, 0).setLastModified(healthyMtime);
    await page(directory, 1).create();
    await page(directory, 2, 'PnG').writeAsBytes(_healthy);
    await page(directory, 5).writeAsBytes(_healthy);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    expect(check.status, GalleryRepairCheckStatus.checked);
    expect(check.issues.map((issue) => (issue.pageNumber, issue.kind)),
        [(2, GalleryRepairIssueKind.empty), (4, GalleryRepairIssueKind.missing), (5, GalleryRepairIssueKind.missing)]);
    expect(network.requests, isEmpty);
    expect(await page(directory, 1).length(), 0);

    // This page is restored elsewhere after confirmation was prepared.
    await page(directory, 4).writeAsBytes(_healthy);
    final progress = <(int, int?, int)>[];
    final result = await service.repairGalleryPages(check, onProgress: (event) {
      progress.add((event.processedPages, event.pageNumber, event.totalPages));
    });
    expect(result.status, GalleryRepairResultStatus.completed);
    expect(result.restoredPageNumbers, [2, 4]);
    expect(result.alreadyPresentPageNumbers, [5]);
    expect(result.failedPageNumbers, isEmpty);
    expect(result.verification?.issues, isEmpty);
    expect(progress, [(0, null, 3), (1, 2, 3), (2, 4, 3), (3, 5, 3)]);
    expect(network.requests, ['/fullimg.php?page=1', '/gallery?p=0', imagePagePath(4, gid: _gid), '/fullimg.php?page=3']);

    for (final serial in [1, 3]) {
      expect(await page(directory, serial).readAsBytes(), _newImage);
    }
    expect(await page(directory, 0).readAsBytes(), _healthy);
    expect((await page(directory, 0).lastModified()).millisecondsSinceEpoch, healthyMtime.millisecondsSinceEpoch);
    expect(await page(directory, 2, 'PnG').readAsBytes(), _healthy);
    expect(await page(directory, 4).readAsBytes(), _healthy);
    expect(await page(directory, 5).readAsBytes(), _healthy);
    expect(await GalleryDao.selectGallery(_gid), originalRow);
    final rows = await GalleryImageDao.selectImagesByGalleryId(_gid);
    expect(rows.map((row) => row.serialNo), [0, 1, 3]);
    expect(rows.first, healthyRecord);
    expect(rows.last.originalImageUrl, '${network.origin}/fullimg.php?page=3');
    expect(gallery.downloadProgress.downloadStatus, DownloadStatus.downloaded);
    expect(gallery.images, isNull);
    expect(service.galleryDownloadActivity(gallery.gid), GalleryDownloadActivity.completed);
    expect(service.executor.scheduledCount, 0);
    expect((await service.repairGalleryPages(check)).status, GalleryRepairResultStatus.alreadyUsed);
    expect(directory.listSync().where((entry) => path.basename(entry.path).startsWith('.jhentai-repair-')), isEmpty);
  }, skip: !Platform.isMacOS);

  test('repair selects only requested originals from a sparse thumbnail group', () async {
    final row = await insertGallery(pages: 12);
    final directory = await createDirectory(row);
    network.visiblePages = {1, 2, 9, 12};
    for (var serial = 0; serial < row.pageCount; serial++) {
      if (serial != 2 && serial != 8) {
        await addRow(directory, serial);
        await page(directory, serial).writeAsBytes(_healthy);
      }
    }
    await service.doInitBean();
    final gallery = service.galleries.single;
    final result = await service.repairGalleryPages(await service.checkGalleryRepair(gallery));
    expect(result.restoredPageNumbers, [9]);
    expect(result.failedPageNumbers, [3]);
    expect(network.requests, ['/gallery?p=0', '/gallery?p=0', imagePagePath(9, gid: _gid), '/fullimg.php?page=8']);
    expect(await page(directory, 2).exists(), isFalse);
    expect(await page(directory, 8).readAsBytes(), _newImage);
    final rows = await GalleryImageDao.selectImagesByGalleryId(_gid);
    expect(rows.any((entry) => entry.serialNo == 2), isFalse);
    expect(rows.singleWhere((entry) => entry.serialNo == 8).imageHash, imageHash(9));
  }, skip: !Platform.isMacOS);

  test('uses genuine cached image bytes and refetches empty and error entries', () async {
    final row = await insertGallery(pages: 3);
    final directory = await createDirectory(row);
    final cachedRow = await addRow(directory, 0);
    final emptyCacheRow = await addRow(directory, 1);
    final errorCacheRow = await addRow(directory, 2);
    final cache = await Directory(path.join(root.path, cacheImageFolderName)).create();
    final cached = File(path.join(cache.path, keyToMd5(cachedRow.originalImageUrl!)));
    await cached.writeAsBytes(_cachedImage);
    await File(path.join(cache.path, keyToMd5(emptyCacheRow.originalImageUrl!))).create();
    final cachedError = File(path.join(cache.path, keyToMd5(errorCacheRow.originalImageUrl!)));
    await cachedError.writeAsString('Invalid token');

    await service.doInitBean();
    final check = await service.checkGalleryRepair(service.galleries.single);
    final result = await service.repairGalleryPages(check);
    expect(result.restoredPageNumbers, [1, 2, 3]);
    expect(result.failedPageNumbers, isEmpty);
    expect(network.requests, ['/fullimg.php?page=1', '/fullimg.php?page=2']);
    expect(await page(directory, 0).readAsBytes(), _cachedImage);
    expect(await page(directory, 1).readAsBytes(), _newImage);
    expect(await page(directory, 2).readAsBytes(), _newImage);
    expect(await cachedError.readAsString(), 'Invalid token');
  }, skip: !Platform.isMacOS);

  test('rejects text and partial responses and keeps damaged pages retryable', () async {
    final row = await insertGallery(pages: 4);
    final directory = await createDirectory(row);
    final rows = [for (var serial = 0; serial < row.pageCount; serial++) await addRow(directory, serial)];
    await page(directory, 0).writeAsBytes(_healthy);
    final emptyPage = await page(directory, 2).create();
    final metadata = File(path.join(directory.path, GalleryDownloadService.metadataFileName));
    final snapshot = jsonEncode({'gallery': row.toJson(), 'images': '[null,null,null,null]'});
    await metadata.writeAsString(snapshot);
    network.respondWith('/fullimg.php?page=1', utf8.encode('Invalid token'), contentType: ContentType.text);
    network.respondWith(
      '/fullimg.php?page=2',
      utf8.encode('You have reached the image limit, and do not have sufficient GP to buy a download quota.'),
      contentType: ContentType('image', 'jpeg'),
    );
    network.respondWith('/fullimg.php?page=3', _newImage.sublist(0, 48), status: HttpStatus.partialContent);

    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final failed = await service.repairGalleryPages(check);
    expect(failed.restoredPageNumbers, isEmpty);
    expect(failed.failedPageNumbers, [2, 3, 4]);
    expect(failed.verification?.issues.map((issue) => (issue.pageNumber, issue.kind)), [
      (2, GalleryRepairIssueKind.missing),
      (3, GalleryRepairIssueKind.empty),
      (4, GalleryRepairIssueKind.missing),
    ]);
    expect(network.requests.where((request) => request == '/fullimg.php?page=1'), hasLength(2));
    expect(network.requests, contains(imagePagePath(2, gid: _gid)));
    expect(network.requests.where((request) => request == '/fullimg.php?page=2'), hasLength(1));
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), rows);
    expect(await metadata.readAsString(), snapshot);
    expect(await page(directory, 0).readAsBytes(), _healthy);
    expect(await emptyPage.length(), 0);
    expect(directory.listSync().map((entry) => path.basename(entry.path)), unorderedEquals(['0.jpg', '2.jpg', 'metadata']));

    network.respondWith('/fullimg.php?page=1', _newImage);
    network.respondWith('/fullimg.php?page=2', _newImage, contentType: ContentType.binary);
    final tga = await File('test/fixtures/single_image_save/still.tga').readAsBytes();
    network.respondWith('/fullimg.php?page=3', tga, contentType: ContentType.binary);
    final retry = await service.checkGalleryRepair(gallery);
    final repaired = await service.repairGalleryPages(retry);
    expect(repaired.restoredPageNumbers, [2, 3, 4]);
    expect(repaired.verification?.issues, isEmpty);
    expect(await page(directory, 1).readAsBytes(), _newImage);
    expect(await page(directory, 2).readAsBytes(), _newImage);
    expect(await page(directory, 3).readAsBytes(), tga);
    expect(await page(directory, 0).readAsBytes(), _healthy);
  }, skip: !Platform.isMacOS);

  test('a failed image-row write leaves the original zero-byte file ready for retry', () async {
    final row = await insertGallery(pages: 1);
    final directory = await createDirectory(row);
    final originalImage = await addRow(directory, 0);
    await page(directory, 0).create();
    await appDb.customStatement('''
CREATE TRIGGER fail_repair BEFORE INSERT ON image
BEGIN
  SELECT RAISE(ABORT, 'synthetic repair DB failure');
END
''');
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final result = await service.repairGalleryPages(check);
    expect(result.status, GalleryRepairResultStatus.ioError);
    expect(result.failedPageNumbers, [1]);
    expect(result.verification?.issues.single.kind, GalleryRepairIssueKind.empty);
    expect(await page(directory, 0).length(), 0);
    expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [originalImage]);
    expect(directory.listSync().map((entry) => path.basename(entry.path)), ['0.jpg']);
    await appDb.customStatement('DROP TRIGGER fail_repair');
    final retry = await service.checkGalleryRepair(gallery);
    expect((await service.repairGalleryPages(retry)).restoredPageNumbers, [1]);
  }, skip: !Platform.isMacOS);

  test('uses the old folder naming when the persisted title was absent and invalidates older checks', () async {
    final row = await insertGallery(pages: 2, oldTitle: List.filled(120, 'a').join());
    final directory = await createDirectory(row);
    await page(directory, 0).writeAsBytes(_healthy);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final stale = await service.checkGalleryRepair(gallery);
    final latest = await service.checkGalleryRepair(gallery);
    expect(latest.status, GalleryRepairCheckStatus.checked);
    expect(latest.issues.map((issue) => issue.pageNumber), [2]);
    expect((await service.repairGalleryPages(stale)).status, GalleryRepairResultStatus.taskChanged);
    expect((await service.repairGalleryPages(latest)).restoredPageNumbers, [2]);
    expect(await page(directory, 1).readAsBytes(), _newImage);
    expect(await Directory(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row)).exists(), isFalse);
  }, skip: !Platform.isMacOS);

  test('distinguishes a missing directory and unreadable page or directory', () async {
    final row = await insertGallery(pages: 2);
    await service.doInitBean();
    final gallery = service.galleries.single;
    var result = await service.checkGalleryRepair(gallery);
    expect(result.status, GalleryRepairCheckStatus.directoryUnavailable);
    expect(result.issues, isEmpty);
    final directory = await createDirectory(row);
    final firstPage = await page(directory, 0).writeAsBytes(_healthy);
    await _chmod(firstPage, '000');
    try {
      result = await service.checkGalleryRepair(gallery);
      expect(result.status, GalleryRepairCheckStatus.ioError);
      expect(result.issues, isEmpty);
    } finally {
      await _chmod(firstPage, '600');
    }
    await _chmod(directory, '000');
    try {
      result = await service.checkGalleryRepair(gallery);
      expect(result.status, GalleryRepairCheckStatus.ioError);
      expect(result.issues, isEmpty);
    } finally {
      await _chmod(directory, '700');
    }
    expect(network.requests, isEmpty);
  }, skip: !Platform.isMacOS);

  test('a replacement directory at the checked path stays untouched', () async {
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    expect(check.issues.map((issue) => issue.pageNumber), [1, 2]);
    final renamed = await directory.rename('${directory.path}.moved');
    await directory.create();
    final result = await service.repairGalleryPages(check);
    expect(result.status, GalleryRepairResultStatus.directoryUnavailable);
    expect(result.failedPageNumbers, isEmpty);
    expect(network.requests, isEmpty);
    expect(directory.listSync(), isEmpty);
    expect(renamed.listSync(), isEmpty);
  }, skip: !Platform.isMacOS);

  test('does not publish an old in-flight response when the download path changes', () async {
    final row = await insertGallery(pages: 1);
    final directory = await createDirectory(row);
    await addRow(directory, 0);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final pending = network.hold('/fullimg.php?page=0');
    final repairing = service.repairGalleryPages(check);
    try {
      await pending.arrived.future;
      final newRoot = await Directory(path.join(root.path, 'new-download')).create();
      await service.runWithGalleryDownloadPathChange(() async {
        downloadSetting.downloadPath.value = newRoot.path;
        expect((await service.checkGalleryRepair(gallery)).status, GalleryRepairCheckStatus.busy);
      });
      expect((await repairing).status, GalleryRepairResultStatus.taskChanged);
      expect(directory.listSync(), isEmpty);
      expect(newRoot.listSync(), isEmpty);
      expect((await GalleryImageDao.selectImagesByGalleryId(_gid)).length, 1);
    } finally {
      pending.release.complete();
    }
  }, skip: !Platform.isMacOS);

  test('cancels an old request when the task is removed and replaced', () async {
    final row = await insertGallery(pages: 1);
    final directory = await createDirectory(row);
    final oldImage = await addRow(directory, 0);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final pending = network.hold('/fullimg.php?page=0');
    final repairing = service.repairGalleryPages(check);
    try {
      await pending.arrived.future;
      final metadata = File(path.join(directory.path, GalleryDownloadService.metadataFileName));
      expect(await metadata.exists(), isFalse);
      await service.deleteGallery(gallery, deleteImages: false);
      expect(directory.listSync().map((entry) => entry.path), [metadata.path]);
      final savedBytes = await metadata.readAsBytes();
      final snapshot = jsonDecode(utf8.decode(savedBytes)) as Map<String, dynamic>;
      expect(snapshot['gallery'], row.toJson());
      expect(jsonDecode(snapshot['images'] as String), [GalleryImage.fromImageData(oldImage).toJson()]);
      final modified = await metadata.lastModified();

      // Register a new task without enqueueing unrelated network work.
      final replacement = row.copyWith(insertTime: '2026-01-03 00:00:00');
      expect(await GalleryDao.insertGalleryIfAbsent(replacement), isTrue);
      final newIdentity = (await GalleryDao.selectQueueEntries(appDb, gids: [_gid])).single;
      expect(newIdentity.taskId, isNot(gallery.taskId));
      pending.release.complete();
      await pending.responded.future;
      expect((await repairing).status, GalleryRepairResultStatus.taskChanged);
      expect((await GalleryDao.selectGallery(_gid)), replacement);
      expect(await GalleryImageDao.selectImagesByGalleryId(_gid), isEmpty);
      expect(directory.listSync().map((entry) => entry.path), [metadata.path]);
      expect(await metadata.readAsBytes(), savedBytes);
      expect(await metadata.lastModified(), modified);
    } finally {
      if (!pending.release.isCompleted) {
        pending.release.complete();
      }
    }
  }, skip: !Platform.isMacOS);

  test('a repair response from a finished attempt cannot modify the same task after another run', () async {
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    final healthy = await addRow(directory, 1);
    await page(directory, 1).writeAsBytes(_healthy);
    await service.doInitBean();
    final check = await service.checkGalleryRepair(service.galleries.single);
    expect(check.issues.map((issue) => issue.pageNumber), [1]);

    final pending = network.hold('/fullimg.php?page=0');
    final repairing = service.repairGalleryPages(check);
    final other = AppDb();
    try {
      await pending.arrived.future;
      final before = (await GalleryDao.selectQueueEntries(other, gids: [_gid])).single;
      await other.transaction(() async {
        for (final status in [DownloadStatus.downloading, DownloadStatus.downloaded]) {
          await other.customStatement('UPDATE gallery_downloaded_v2 SET download_status_index = ? WHERE gid = ?', [status.index, _gid]);
        }
      });
      final after = (await GalleryDao.selectQueueEntries(other, gids: [_gid])).single;
      expect(after.taskId, before.taskId);
      expect(after.attempt, before.attempt + 1);

      pending.release.complete();
      expect((await repairing).status, GalleryRepairResultStatus.taskChanged);
      expect(await GalleryImageDao.selectImagesByGalleryId(_gid), [healthy]);
      expect(page(directory, 0).existsSync(), isFalse);
      expect(await page(directory, 1).readAsBytes(), _healthy);
    } finally {
      if (!pending.release.isCompleted) {
        pending.release.complete();
      }
      await other.close();
    }
  }, skip: !Platform.isMacOS);

  test('skips a page restored during transfer and reports pages that still failed', () async {
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    await addRow(directory, 0);
    await addRow(directory, 1);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final pending = network.hold('/fullimg.php?page=0');
    network.invalid['/fullimg.php?page=1'] = null;
    final repairing = service.repairGalleryPages(check);
    await pending.arrived.future;
    try {
      expect((await service.repairGalleryPages(check)).status, GalleryRepairResultStatus.alreadyUsed);
      await page(directory, 0, 'preview.HEIC').writeAsBytes(_healthy);
    } finally {
      pending.release.complete();
    }

    final result = await repairing;
    expect(result.status, GalleryRepairResultStatus.completed);
    expect(result.restoredPageNumbers, isEmpty);
    expect(result.alreadyPresentPageNumbers, [1]);
    expect(result.failedPageNumbers, [2]);
    expect(result.verification?.issues.single.kind, GalleryRepairIssueKind.missing);
    expect(await page(directory, 0, 'preview.HEIC').readAsBytes(), _healthy);
    expect(await page(directory, 0).exists(), isFalse);
    expect(await page(directory, 1).exists(), isFalse);
    expect(network.requests.where((request) => request.startsWith('/fullimg.php?page=1')).length, 2);

    network.invalid.clear();
    final retry = await service.checkGalleryRepair(gallery);
    expect(retry.issues.map((issue) => issue.pageNumber), [2]);
    expect((await service.repairGalleryPages(retry)).restoredPageNumbers, [2]);
  }, skip: !Platform.isMacOS);

  test('rejects an unknown copy marker for another page before fetching the next image', () async {
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    await addRow(directory, 0);
    await addRow(directory, 1);
    await service.doInitBean();
    final check = await service.checkGalleryRepair(service.galleries.single);
    expect(check.issues.map((issue) => issue.pageNumber), [1, 2]);
    final unknown = Directory(path.join(directory.path, '.JHENTAI-REPAIR-PENDING-0'));
    final result = await service.repairGalleryPages(check, onProgress: (progress) {
      if (progress.pageNumber == 1) {
        unknown.createSync();
      }
    });
    expect(result.status, GalleryRepairResultStatus.ioError);
    expect(network.requests, ['/fullimg.php?page=0']);
    expect(await page(directory, 0).readAsBytes(), _newImage);
    expect(await page(directory, 1).exists(), isFalse);
    expect(await unknown.exists(), isTrue);
  }, skip: !Platform.isMacOS);

  test('a cancellation reports only pages verified on disk', () async {
    final row = await insertGallery(pages: 2);
    final directory = await createDirectory(row);
    await addRow(directory, 0);
    await addRow(directory, 1);
    await service.doInitBean();
    final gallery = service.galleries.single;
    final check = await service.checkGalleryRepair(gallery);
    final cancel = CancelToken();
    final result = await service.repairGalleryPages(check, cancelToken: cancel, onProgress: (progress) {
      if (progress.pageNumber == 1) {
        cancel.cancel();
      }
    });
    expect(result.status, GalleryRepairResultStatus.cancelled);
    expect(result.restoredPageNumbers, [1]);
    expect(result.failedPageNumbers, [2]);
    expect(network.requests, ['/fullimg.php?page=0']);
    expect(await page(directory, 0).readAsBytes(), _newImage);
    expect(await page(directory, 1).exists(), isFalse);
  }, skip: !Platform.isMacOS);
}

Future<void> _chmod(FileSystemEntity entity, String mode) async {
  final result = await Process.run('/bin/chmod', [mode, entity.path]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

Future<void> _chflags(File file, String flags) async {
  final result = await Process.run('/usr/bin/chflags', [flags, file.path]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

Future<Digest> _fileHash(File file) async => sha256.convert(await file.readAsBytes());

Future<String> _command(String executable, List<String> args) async {
  final result = await Process.run(executable, args);
  expect(result.exitCode, 0, reason: '$executable $args\n${result.stdout}\n${result.stderr}');
  return result.stdout as String;
}

class _TestExfatVolume {
  final Directory mount;
  final String image;
  String? _device;
  late String uuid;

  _TestExfatVolume(this.mount, this.image);

  static Future<_TestExfatVolume> create(Directory root, String name) async {
    final mount = await Directory(path.join(root.path, name)).create();
    final volume = _TestExfatVolume(mount, path.join(root.path, '$name.sparseimage'));
    await _command('/usr/bin/hdiutil',
        ['create', '-size', '96m', '-layout', 'MBRSPUD', '-fs', 'ExFAT', '-volname', 'JHREPAIR', '-type', 'SPARSE', volume.image]);
    addTearDown(volume.detach);
    await volume.attach();
    return volume;
  }

  Future<void> attach() async {
    final result = await _command('/usr/bin/hdiutil', ['attach', '-nobrowse', '-noautoopen', '-mountpoint', mount.path, '-plist', image]);
    _device = RegExp(r'<string>(/dev/disk\d+)</string>').firstMatch(result)!.group(1)!;
    final info = await _command('/usr/sbin/diskutil', ['info', '-plist', mount.path]);
    uuid = RegExp(r'<key>VolumeUUID</key>\s*<string>([0-9A-Fa-f-]+)</string>').firstMatch(info)!.group(1)!.toLowerCase().replaceAll('-', '');
  }

  Future<void> detach() async {
    if (_device case final device?) {
      await _command('/usr/bin/hdiutil', ['detach', device]);
      _device = null;
    }
  }
}

Future<Directory> _installInterruptedCopy(
  _TestExfatVolume volume,
  GalleryDownloadedData row,
  File target,
  int serial,
  GalleryImage image,
  List<int> payload, {
  bool firstByte = false,
}) async {
  const nonce = '79dc6240-bee9-4725-88d3-9c136893edf4';
  final directory = target.parent;
  final pending = await Directory(path.join(directory.path, '.jhentai-repair-pending-$serial')).create();
  await File(path.join(pending.path, 'source')).writeAsBytes(payload, flush: true);
  final (directoryStamp, directoryNanoseconds) = await _creationStamp(directory, '%i:%FB');
  await File(path.join(pending.path, 'journal')).writeAsString(
      jsonEncode({
        'version': 1,
        'book': jsonEncode([row.gid, row.token, row.pageCount, row.insertTime, row.downloadOriginalImage]),
        'volume': volume.uuid,
        'directory': '$directoryStamp:$directoryNanoseconds',
        'nonce': nonce,
        'destination': path.basename(target.path),
        'length': payload.length,
        'sha256': sha256.convert(payload).toString(),
        'image': image.toJson(),
      }),
      flush: true);
  await target.writeAsBytes(payload.take(firstByte ? 1 : 32).toList(), flush: true);
  final (stamp, createdNanoseconds) = await _creationStamp(target, '%i:%FB');
  final (inode, createdSeconds) = (stamp.split(':')[0], stamp.split(':')[1]);
  final owner = '$nonce:$createdSeconds:$createdNanoseconds:${firstByte ? 'empty' : inode}';
  await _command('/usr/bin/xattr', ['-w', 'com.jhentai.repair-copy', owner, target.path]);
  return pending;
}

Future<(String, int)> _creationStamp(FileSystemEntity entity, String format) async {
  final fields = (await _command('/usr/bin/stat', ['-f', format, entity.path])).trim().split('.');
  return (fields[0], int.parse(fields[1]));
}

class _TestLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}

  @override
  void download(Object msg) {}
}

class _RealHttp extends HttpOverrides {}

class _TestPaths extends PathProviderPlatform {
  final String temporaryPath;

  _TestPaths(this.temporaryPath);

  @override
  Future<String?> getTemporaryPath() async => temporaryPath;
}

class _HeldImage {
  final arrived = Completer<void>();
  final release = Completer<void>();
  final responded = Completer<void>();
}

class _LoopbackImages extends EHRequest {
  final HttpServer _server;
  final Dio _dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 3), receiveTimeout: const Duration(seconds: 3)));
  final List<String> requests = [];
  final Map<String, void Function(HttpResponse)> _imageResponses = {};
  final Map<String, String?> invalid = {};
  final Map<String, _HeldImage> _held = {};
  int pages = 0;
  Set<int>? visiblePages;
  List<int> imageBytes = _newImage;

  static Future<_LoopbackImages> start() async => _LoopbackImages(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  _LoopbackImages(this._server) {
    _dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => _RealHttp().createHttpClient(null)..findProxy = (_) => 'DIRECT');
    _server.listen(_respond);
  }

  String get origin => 'http://127.0.0.1:${_server.port}';

  void respondWith(String request, List<int> bytes, {ContentType? contentType, int status = HttpStatus.ok}) {
    _imageResponses[request] = (response) {
      response.statusCode = status;
      response.headers.contentType = contentType;
      response.add(bytes);
    };
  }

  _HeldImage hold(String request) {
    final held = _HeldImage();
    _held[request] = held;
    return held;
  }

  Future<void> close() async {
    _dio.close(force: true);
    await _server.close(force: true);
  }

  Future<void> _respond(HttpRequest request) async {
    final target = request.uri.toString();
    requests.add(target);
    final hold = _held.remove(target);
    if (hold != null) {
      hold.arrived.complete();
      await hold.release.future;
    }
    final response = request.response;
    if (request.uri.path == '/gallery') {
      response.headers.contentType = ContentType.html;
      response.write('''
<div class="gtb"><div class="gpc">Showing 1 - $pages of $pages images</div></div>
<table class="ptt"><tbody><tr><td>prev</td><td class="ptds"><a>1</a></td><td>next</td></tr></tbody></table>
<div id="gdt">
  ${[
        for (var page = 1; page <= pages; page++)
          if (visiblePages?.contains(page) ?? true) '<div class="gdtm"><div><a href="${imageLink(page, gid: _gid).url}"></a></div></div>',
      ].join()}
</div>
''');
    } else if (request.uri.path.startsWith('/s/')) {
      final original = int.parse(request.uri.pathSegments.last.split('-').last);
      final serial = original - 1;
      response.headers.contentType = ContentType.html;
      response.write('''
<img id="img" src="$origin/regular/$serial.jpg" style="height:10px;width:10px">
<div id="i6"><div><a href="?f_shash=${imageHash(original)}" id="first"></a></div>
<div><a href="$origin/fullimg.php?page=$serial">10 x 10</a></div></div>
<a id="loadfail" onclick="return nl('synthetic-key')"></a>
''');
    } else if (_imageResponses[target] case final respond?) {
      respond(response);
    } else if (invalid.containsKey(target)) {
      final body = invalid[target];
      if (body != null) {
        response.headers.contentType = ContentType.html;
        response.write(body);
      }
    } else {
      response.headers.contentType = ContentType('image', 'jpeg');
      response.add(imageBytes);
    }
    await response.close().whenComplete(() => hold?.responded.complete());
  }

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    final response = await _dio.get<String>(galleryUrl, queryParameters: {'p': thumbnailsPageIndex}, cancelToken: cancelToken);
    return parser(response.headers, response.data);
  }

  @override
  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    final response = await _dio.get<String>('$origin${Uri.parse(href).path}',
        queryParameters: {if (reloadKey != null) 'nl': reloadKey}, cancelToken: cancelToken);
    return parser(response.headers, response.data);
  }

  @override
  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    final response = await _dio.download(url, path, cancelToken: cancelToken, deleteOnError: deleteOnError);
    return parser == null ? response as T : parser(response.headers, response.data);
  }
}
