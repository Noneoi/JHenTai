import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, BooleanExpressionOperators, QueryExecutor, QueryInterceptor, TransactionExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:path/path.dart' as path;

import 'fixtures/gallery_selection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const gid = 51;
  const gallery = SuperResolutionType.gallery;
  const archive = SuperResolutionType.archive;
  const paused = SuperResolutionStatus.paused;
  const running = SuperResolutionStatus.running;
  const success = SuperResolutionStatus.success;
  final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGOY/B8AAigBk9fAOzkAAAAASUVORK5CYII=');
  late GallerySelectionFixture fixture;
  late GalleryDownloadInfo book;
  late _OfflineService service;
  late _Writes writes;
  late Directory downloads;
  late Directory album;
  late Directory unpacked;
  late File database;
  Directory output(Directory parent) => Directory(path.join(parent.path, SuperResolutionService.imageDirName));
  File page(Directory dir, String name) => File(path.join(dir.path, name));

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final oldGallery = galleryDownloadService;
    final oldArchive = archiveDownloadService;
    final oldService = superResolutionService;
    final oldSettings = superResolutionSetting;
    galleryDownloadService = fixture.service;
    archiveDownloadService = ArchiveDownloadService();
    service = _OfflineService();
    superResolutionService = service;
    superResolutionSetting = SuperResolutionSetting()..modelDirectoryPath.value = fixture.root.path;
    writes = _Writes();
    addTearDown(() async {
      writes.release();
      service.finish();
      await service.executor.join(withWaiting: true);
      await service.executor.close();
      galleryDownloadService = oldGallery;
      archiveDownloadService = oldArchive;
      superResolutionService = oldService;
      superResolutionSetting = oldSettings;
    });
    await appDb.close();
    database = page(fixture.root, 'upscale.sqlite');
    appDb = AppDb.forTesting(NativeDatabase(database).interceptWith(writes));
    await fixture.enqueue([selectionGallery(gid, pages: 2)]);
    book = fixture.service.galleryDownloadInfos[gid]!;
    downloads = Directory(downloadSetting.downloadPath.value);
    album = Directory(DownloadPathResolver.computeGalleryDownloadAbsolutePath(book.toGalleryDownloadedData()))..createSync(recursive: true);
    for (var i = 0; i < 2; i++) {
      final file = page(album, i == 0 ? '0.jpg' : '1.gif')..writeAsBytesSync([i, 1]);
      await appDb.into(appDb.image).insert(
            ImageData(
              gid: gid,
              serialNo: i,
              url: 'https://example.invalid/$i',
              imageHash: '',
              path: path.relative(file.path, from: fixture.root.path),
              downloadStatusIndex: DownloadStatus.downloaded.index,
            ),
          );
    }
    await appDb.customStatement('UPDATE gallery_downloaded_v2 SET download_status_index = ?', [DownloadStatus.downloaded.index]);
    await book.prepareForReader();
    book.evictImages();

    final row = ArchiveDownloadedData(
      gid: gid,
      token: 'fixture',
      title: 'Archive',
      category: 'Manga',
      pageCount: 2,
      galleryUrl: 'https://example.invalid/gallery',
      coverUrl: '',
      size: 2,
      publishTime: '2000-01-01 00:00:00',
      archiveStatusCode: ArchiveStatus.completed.code,
      archivePageUrl: 'https://example.invalid/archive',
      isOriginal: false,
      insertTime: '2000-01-01 00:00:00',
      sortOrder: 0,
      groupName: 'Saved',
      tags: '',
      parseSource: 0,
      sanitizedTitle: 'Archive',
    );
    await appDb.into(appDb.archiveDownloaded).insert(row);
    await archiveDownloadService.doInitBean();
    unpacked = Directory(archiveDownloadService.computeArchiveUnpackingPath(row))..createSync();
    page(unpacked, '0.gif').writeAsBytesSync([8]);
    page(unpacked, '1.gif').writeAsBytesSync([9]);
  });

  Future<SuperResolutionInfo> seed(SuperResolutionType type, List<SuperResolutionStatus> pages, {SuperResolutionStatus status = paused}) async {
    final info = SuperResolutionInfo(type, status, pages);
    service.superResolutionInfoTable.put(gid, type, info);
    await appDb
        .into(appDb.superResolutionInfo)
        .insert(SuperResolutionInfoData(gid: gid, type: type.index, status: status.index, imageStatuses: pages.map((s) => s.index).join(',')));
    return info;
  }

  Future<SuperResolutionInfoData?> stored(SuperResolutionType type) =>
      (appDb.select(appDb.superResolutionInfo)..where((row) => row.gid.equals(gid) & row.type.equals(type.index))).getSingleOrNull();

  Future<void> idle() async {
    await service.executor.join(withWaiting: true);
    expect(book.imagesRetained, isFalse);
  }

  test('invalid enum rows do not interrupt startup or authorize deletion, and empty progress stays empty', () async {
    await seed(gallery, [success, paused]);
    const invalid = [
      SuperResolutionInfoData(gid: gid, type: -1, status: 1, imageStatuses: '1'),
      SuperResolutionInfoData(gid: gid, type: 22, status: 1, imageStatuses: '2'),
      SuperResolutionInfoData(gid: 55, type: 0, status: 99, imageStatuses: '1'),
    ];
    for (final row in invalid) {
      await appDb.into(appDb.superResolutionInfo).insert(row);
    }
    await seed(archive, []);
    service.superResolutionInfoTable.remove(gid, gallery);
    service.superResolutionInfoTable.remove(gid, archive);
    await appDb.into(appDb.superResolutionInfo).insert(const SuperResolutionInfoData(gid: 99, type: 0, status: 1, imageStatuses: '1'));
    await service.doInitBean();
    await idle();
    expect(service.get(gid, gallery)!.imageStatuses, [success, paused]);
    expect(service.get(gid, archive)!.imageStatuses, isEmpty);
    final rows = await appDb.select(appDb.superResolutionInfo).get();
    expect(rows, containsAll(invalid));
    expect(rows.any((row) => row.gid == 99), isFalse);
    expect(service.calls, 0);
  });

  test('pausing a new job while queued releases the initial gallery read', () async {
    final blocker = Completer<void>();
    service.executor.scheduleTask<void>(0, () => blocker.future);
    try {
      expect(await service.superResolve(gid, gallery), isTrue);
      expect(await service.pauseSuperResolve(gid, gallery), isTrue);
    } finally {
      blocker.complete();
    }
    await idle();
    expect(book.images, isNull);
    expect(service.calls, 0);
  });

  test('ignored creation cannot leave a phantom running job', () async {
    await appDb.customStatement('CREATE TRIGGER skip BEFORE INSERT ON super_resolution_info_v2 BEGIN SELECT RAISE(IGNORE); END');
    expect(await service.superResolve(gid, archive), isFalse);
    await idle();
    expect(service.get(gid, archive), isNull);
    expect(await stored(archive), isNull);
    await appDb.customStatement('DROP TRIGGER skip');
    expect(await service.superResolve(gid, archive), isTrue);
    await idle();
    expect((await stored(archive))!.status, success.index);
  });

  test('pause a restored job in the queue, then retry only the unfinished image', () async {
    final blocker = Completer<void>();
    service.executor.scheduleTask<void>(0, () => blocker.future);
    await seed(gallery, [success, running], status: running);
    try {
      await service.doInitBean();
      expect(await service.pauseSuperResolve(gid, gallery), isTrue);
    } finally {
      blocker.complete();
    }
    await idle();
    expect((await stored(gallery))!.imageStatuses, '2,0');
    expect(service.get(gid, gallery)!.status, paused);
    expect(output(album).existsSync(), isFalse);
    expect(await service.superResolve(gid, gallery), isTrue);
    await idle();
    expect((await stored(gallery))!.status, success.index);
    expect(page(output(album), '1.gif').readAsBytesSync(), [1, 1]);
    expect(service.calls, 0);
  });

  for (final operation in ['insert', 'update']) {
    test('pause during a pending $operation wins over the old callback', () async {
      if (operation == 'update') {
        await seed(gallery, [paused, success]);
      }
      writes.hold = operation;
      final starting = service.superResolve(gid, gallery);
      await writes.entered.future;
      final pausing = service.pauseSuperResolve(gid, gallery);
      writes.release();
      await starting;
      expect(await pausing, isTrue);
      await idle();
      final saved = (await stored(gallery))!;
      expect(saved.status, paused.index);
      expect(saved.imageStatuses, operation == 'insert' ? '0,0' : '0,2');
      expect(service.calls, 0);
    });
  }

  for (final starting in [true, false]) {
    test('late successful process exit cannot undo pause (starting: $starting)', () async {
      final info = await seed(gallery, [paused, success]);
      await service.superResolve(gid, gallery);
      await service.requested.future;
      if (!starting) {
        service.launch.complete(service.process);
        await service.process.waiting.future;
      }
      expect(await service.pauseSuperResolve(gid, gallery), isTrue);
      if (starting) {
        service.launch.complete(service.process);
      }
      await idle();
      expect(service.process.kills, 1);
      expect(service.process.drained, isTrue);
      expect(info.currentProcess, isNull);
      expect(info.status, paused);
      expect((await stored(gallery))!.imageStatuses, '0,2');
    });
  }

  test('resume extends a short status list and preserves completed pages', () async {
    final info = await seed(gallery, [success]);
    expect(await service.superResolve(gid, gallery), isTrue);
    await idle();
    expect(info.status, success);
    expect(info.imageStatuses, [success, success]);
    expect((await stored(gallery))!.imageStatuses, '2,2');
    expect(service.calls, 0);
    expect(page(output(album), '1.gif').existsSync(), isTrue);
  });

  test('a shorter archive can finish without an obsolete pending page', () async {
    final info = await seed(archive, [success, paused, running]);
    await service.superResolve(gid, archive);
    await idle();
    expect(info.status, success);
    expect((await stored(archive))!.imageStatuses, '2,2');
    expect(page(output(unpacked), '0.gif').existsSync(), isFalse);
    expect(page(output(unpacked), '1.gif').readAsBytesSync(), [9]);
  });

  test('empty archives and sparse galleries pause without shifting successful pages', () async {
    final info = await seed(gallery, [running, success]);
    await appDb.customStatement('DELETE FROM image WHERE serialNo = 0');
    await service.superResolve(gid, gallery);
    await idle();
    expect(info.status, paused);
    expect((await stored(gallery))!.imageStatuses, '0,2');
    final other = await seed(archive, [running, paused]);
    unpacked.renameSync(path.join(fixture.root.path, 'saved'));
    unpacked.createSync();
    await service.superResolve(gid, archive);
    await idle();
    expect(other.status, paused);
    expect((await stored(archive))!.status, paused.index);
  });

  test('model unavailable and an ignored progress update both leave a retryable job', () async {
    final info = await seed(archive, [success, paused]);
    superResolutionSetting.modelDirectoryPath.value = null;
    await service.superResolve(gid, archive);
    await idle();
    expect(info.status, paused);
    superResolutionSetting.modelDirectoryPath.value = fixture.root.path;
    await appDb.customStatement('CREATE TRIGGER skip BEFORE UPDATE ON super_resolution_info_v2 BEGIN SELECT RAISE(IGNORE); END');
    await service.superResolve(gid, archive);
    await idle();
    expect(info.status, paused);
    expect(output(unpacked).existsSync(), isFalse);
    await appDb.customStatement('DROP TRIGGER skip');
    await service.superResolve(gid, archive);
    await idle();
    expect(info.status, success);
  });

  group('protected super-resolution files', () {
    late SuperResolutionInfo original;
    late File first;
    late File second;
    late File other;
    late Future<void> Function() verifyBackup;

    setUp(() async {
      original = await seed(gallery, [success, paused]);
      await seed(archive, [success, success], status: success);
      first = page(output(album)..createSync(), '0.png')..writeAsBytesSync([3]);
      second = page(output(unpacked)..createSync(), '0.gif')..writeAsBytesSync([4]);
      other = page(Directory(path.join(downloads.path, '52 - Other'))..createSync(), 'keep.png')..writeAsBytesSync([5]);

      final backup = fixture.root.createTempSync('backup-');
      final database = page(backup, 'copy.sqlite');
      await appDb.customStatement('VACUUM INTO ?', [database.path]);
      final files = {
        for (final file in [first, second, other, page(album, '0.jpg'), page(unpacked, '0.gif')])
          path.relative(file.path, from: downloads.path): file.readAsBytesSync(),
      };
      for (final name in files.keys) {
        final copy = page(backup, name)..parent.createSync(recursive: true);
        page(downloads, name).copySync(copy.path);
      }
      verifyBackup = () async {
        final restored = fixture.root.createTempSync('restore-');
        final db = AppDb.forTesting(NativeDatabase(database.copySync(path.join(restored.path, 'restored.sqlite'))));
        try {
          expect((await db.customSelect('PRAGMA integrity_check').getSingle()).data.values.single, 'ok');
          expect(await db.select(db.superResolutionInfo).get(), hasLength(2));
          expect(await db.select(db.galleryDownloaded).get(), hasLength(1));
          expect(await db.select(db.archiveDownloaded).get(), hasLength(1));
          for (final entry in files.entries) {
            final copy = page(restored, entry.key)..parent.createSync(recursive: true);
            expect(page(backup, entry.key).copySync(copy.path).readAsBytesSync(), entry.value);
          }
        } finally {
          await db.close();
        }
      };
      await verifyBackup();
    });

    Future<void> unchanged() async {
      expect(service.get(gid, gallery), same(original));
      expect((await stored(gallery))!.imageStatuses, '2,0');
      expect(first.readAsBytesSync(), [3]);
      expect(second.readAsBytesSync(), [4]);
      expect(other.readAsBytesSync(), [5]);
    }

    Future<File> startModel({bool waitForHandle = true, SuperResolutionType type = gallery}) async {
      service.get(gid, type)!
        ..status = paused
        ..imageStatuses = [paused, success];
      await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 0, image_statuses = '0,2' WHERE type = ?", [type.index]);
      expect(await service.superResolve(gid, type), isTrue);
      await service.requested.future.timeout(const Duration(seconds: 5));
      final temp = File(service.temporaryOutput);
      expect(path.isWithin(fixture.root.path, temp.path), isTrue);
      expect(path.isWithin(downloads.path, temp.path), isFalse);
      if (waitForHandle) {
        service.launch.complete(service.process);
        await service.process.waiting.future;
      }
      return temp;
    }

    for (final type in SuperResolutionType.values) {
      for (final raw in ['2,99', '2,,2']) {
        test('a malformed $type row ($raw) can be deleted using its original value', () async {
          await appDb.customStatement('UPDATE super_resolution_info_v2 SET status = 2, image_statuses = ? WHERE type = ?', [raw, type.index]);
          await service.doInitBean();
          expect(service.get(gid, type)!.status, paused);
          expect(service.get(gid, type)!.imageStatuses[1], paused);
          expect((await stored(type))!.imageStatuses, raw);
          expect(await service.deleteSuperResolve(gid, type), isTrue);
          expect(await stored(type), isNull);
          expect(first.existsSync(), type != gallery);
          expect(second.existsSync(), type != archive);
          expect(other.readAsBytesSync(), [5]);
        });
      }

      test('a peer edit identical to repaired $type display progress is still a different row', () async {
        await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 2, image_statuses = '2,99' WHERE type = ?", [type.index]);
        await service.doInitBean();
        await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 0, image_statuses = '2,0' WHERE type = ?", [type.index]);
        expect(await service.deleteSuperResolve(gid, type), isFalse);
        await service.superResolve(gid, type);
        await idle();
        expect((await stored(type))!.imageStatuses, '2,0');
        expect(service.get(gid, type)!.status, paused);
        expect(first.readAsBytesSync(), [3]);
        expect(second.readAsBytesSync(), [4]);
      });

      test('retry repairs $type progress and updates the snapshot used by delete', () async {
        await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 2, image_statuses = '2,,2' WHERE type = ?", [type.index]);
        await service.doInitBean();
        await service.superResolve(gid, type);
        await idle();
        expect((await stored(type))!.imageStatuses, '2,2');
        expect(service.get(gid, type)!.status, success);
        expect(service.calls, 0);
        expect(await service.deleteSuperResolve(gid, type), isTrue);
      });

      test('unexpected PNG, GIF, wrong extension and Finder files keep the $type directory intact', () async {
        final dir = type == gallery ? output(album) : output(unpacked);
        for (final name in ['cover.png', 'keep.gif', type == gallery ? '0.gif' : '0.png', '.DS_Store']) {
          final extra = page(dir, name)..writeAsBytesSync([77]);
          expect(await service.deleteSuperResolve(gid, type), isFalse, reason: name);
          expect(extra.readAsBytesSync(), [77]);
          await unchanged();
          extra.renameSync(path.join(fixture.root.path, name));
        }
        expect(await service.deleteSuperResolve(gid, type), isTrue);
      });
    }

    test('commit failure restores archive files even if tag refresh replaced the displayed row', () async {
      await appDb.customStatement('PRAGMA foreign_keys = ON');
      await appDb.customStatement(
          'CREATE TABLE hold(gid INTEGER, type INTEGER, FOREIGN KEY(gid,type) REFERENCES super_resolution_info_v2(gid,type) DEFERRABLE INITIALLY DEFERRED)');
      await appDb.customStatement('CREATE TRIGGER deferred AFTER DELETE ON super_resolution_info_v2 BEGIN INSERT INTO hold VALUES (OLD.gid, OLD.type); END');
      var moved = false;
      writes.beforeCommit = () {
        moved = !second.existsSync();
        archiveDownloadService.applyRefreshedTags(0, 'artist:updated', 'now');
      };
      expect(await service.deleteSuperResolve(gid, archive), isFalse);
      expect(moved, isTrue);
      await unchanged();
      expect(downloads.listSync().where((entry) => path.basename(entry.path).startsWith('.jhentai-delete-')), isEmpty);
      await appDb.customStatement('DROP TRIGGER deferred');
      expect(await service.deleteSuperResolve(gid, archive), isTrue);
    });

    test('a decodable result replaces only the current page, regardless of later writes to the process handle', () async {
      final temp = await startModel();
      final handle = temp.openSync(mode: FileMode.write);
      addTearDown(handle.closeSync);
      handle.writeFromSync(png);
      expect(first.readAsBytesSync(), [3]);
      service.finish();
      await idle();
      expect(first.readAsBytesSync(), png);
      handle.writeByteSync(42);
      expect(first.readAsBytesSync(), png);
      expect(temp.existsSync(), isFalse);
      expect((await stored(gallery))!.status, success.index);
      expect(second.readAsBytesSync(), [4]);
    }, skip: Platform.isWindows);

    for (final failure in ['empty', 'corrupt', 'replaced', 'different input', 'different output', 'root change']) {
      test('a successful process exit cannot publish after $failure', () async {
        final temp = await startModel();
        switch (failure) {
          case 'corrupt':
            temp.writeAsBytesSync([1, 2, 3]);
          case 'replaced':
            temp.renameSync(path.join(fixture.root.path, 'detached'));
            temp.writeAsBytesSync(png);
          case 'different input':
            page(album, '0.jpg').writeAsBytesSync([7, 8, 9]);
            temp.writeAsBytesSync(png);
          case 'different output':
            first.writeAsBytesSync([7, 8, 9]);
            temp.writeAsBytesSync(png);
          case 'root change':
            downloadSetting.downloadPath.value = fixture.root.createTempSync('other-').path;
            temp.writeAsBytesSync(png);
        }
        service.finish();
        await idle();
        expect(original.status, paused);
        expect(original.imageStatuses, [paused, success]);
        expect(first.readAsBytesSync(), failure == 'different output' ? [7, 8, 9] : [3]);
        if (failure == 'replaced') {
          expect(temp.readAsBytesSync(), png);
        }
      }, skip: failure == 'replaced' && !Platform.isMacOS);
    }

    test('a validated page replaced during the progress update cannot be published', () async {
      final temp = await startModel();
      writes.hold = 'update';
      temp.writeAsBytesSync(png);
      service.finish();
      await writes.entered.future.timeout(const Duration(seconds: 5));
      final staged = output(album).listSync().whereType<File>().singleWhere((file) => file.path.endsWith('.part'));
      staged.writeAsBytesSync([6, 7]);
      writes.release();
      await idle();
      expect(first.readAsBytesSync(), [3]);
      expect((await stored(gallery))!.imageStatuses, '0,2');
    }, skip: !Platform.isMacOS);

    for (final replace in [true, false]) {
      test('a rejected page commit rolls back publication and can retry (replace: $replace)', () async {
        if (!replace) {
          first.renameSync(path.join(fixture.root.path, 'old.png'));
        }
        final temp = await startModel();
        await appDb.customStatement('PRAGMA foreign_keys = ON');
        await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
        await appDb.customStatement(
            "CREATE TRIGGER fail_page AFTER UPDATE ON super_resolution_info_v2 WHEN NEW.image_statuses = '2,2' BEGIN INSERT INTO hold VALUES (-1); END");
        List<int>? published;
        writes.beforeCommit = () => published = first.readAsBytesSync();
        temp.writeAsBytesSync(png);
        service.finish();
        await idle();
        expect(published, png);
        expect(first.existsSync(), replace);
        if (replace) {
          expect(first.readAsBytesSync(), [3]);
        }
        expect(original.status, paused);
        expect((await stored(gallery))!.imageStatuses, '0,2');
        await appDb.customStatement('DROP TRIGGER fail_page');
        service.onProcessRequested = (file) => file.writeAsBytesSync(png);
        expect(await service.superResolve(gid, gallery), isTrue);
        await idle();
        expect(original.status, success);
        expect(first.readAsBytesSync(), png);
        expect(service.temporaryOutput, isNot(temp.path));
      });
    }

    for (final waiting in [false, true]) {
      test('whole-book deletion and same-id recreation cannot receive a late write (waiting for handle: $waiting)', () async {
        service.process.stopOnKill = false;
        final temp = await startModel(waitForHandle: !waiting);
        await fixture.service.deleteGallery(book);
        expect(service.get(gid, gallery), isNull);
        expect(await stored(gallery), isNull);
        await fixture.enqueue([selectionGallery(gid, pages: 2)]);
        expect(fixture.service.galleryDownloadInfos[gid]!.taskId, isNot(book.taskId));
        final replacement = await seed(gallery, [paused, paused]);
        first.parent.createSync(recursive: true);
        first.writeAsBytesSync([99]);
        temp.writeAsBytesSync(png);
        service.finish();
        await idle();
        expect(service.process.kills, 1);
        expect(first.readAsBytesSync(), [99]);
        expect(service.get(gid, gallery), same(replacement));
        expect((await stored(gallery))!.imageStatuses, '0,0');
        expect(second.readAsBytesSync(), [4]);
      });
    }

    for (final change in ['owner', 'progress', 'source page', 'metadata']) {
      test('another window can replace the $change while the old process runs', () async {
        final temp = await startModel();
        final peer = AppDb.forTesting(NativeDatabase(database));
        addTearDown(peer.close);
        if (change == 'owner') {
          final current = await peer.select(peer.galleryDownloaded).getSingle();
          await peer.delete(peer.galleryDownloaded).go();
          await peer.into(peer.galleryDownloaded).insert(current);
          expect((await peer.customSelect('SELECT task_id FROM gallery_queue_identity').getSingle()).read<String>('task_id'), isNot(book.taskId));
        } else if (change == 'source page') {
          await peer.customStatement("UPDATE image SET source_revision = 42 WHERE serialNo = 0");
        } else if (change == 'metadata') {
          page(album, GalleryDownloadService.metadataFileName).writeAsStringSync('{"gallery":{"gid":51,"token":"different"}}');
        } else {
          await peer.customStatement("UPDATE super_resolution_info_v2 SET status = 0, image_statuses = '0,0' WHERE type = 0");
        }
        final before = await stored(gallery);
        temp.writeAsBytesSync(png);
        service.finish();
        await idle();
        expect(first.readAsBytesSync(), [3]);
        if (change == 'owner' || change == 'progress') {
          expect(await stored(gallery), before);
        } else {
          expect((await stored(gallery))!.imageStatuses, isNot('2,2'));
        }
        expect(original.status, paused);
      });
    }

    test('a worker ignoring termination cannot publish into an immediate retry', () async {
      service.process.stopOnKill = false;
      final temp = await startModel();
      expect(await service.pauseSuperResolve(gid, gallery), isFalse);
      expect(original.status, paused);
      expect((await stored(gallery))!.status, paused.index);
      expect(await service.superResolve(gid, gallery), isTrue);
      temp.writeAsBytesSync(png);
      service.finish();
      await idle();
      expect(service.calls, 2);
      expect(service.temporaryOutput, isNot(temp.path));
      expect(first.readAsBytesSync(), [3]);
      expect((await stored(gallery))!.status, paused.index);
    });

    test('upgrading a gallery stages the enhanced image inside the download writer transaction', () async {
      await fixture.enqueue([selectionGallery(52, pages: 2)]);
      final next = fixture.service.galleryDownloadInfos[52]!;
      final destination = Directory(DownloadPathResolver.computeGalleryDownloadAbsolutePath(next.toGalleryDownloadedData()))..createSync(recursive: true);
      final raw = page(destination, '0.jpg')..writeAsBytesSync([0, 1]);
      final row = ImageData(
        gid: next.gid,
        serialNo: 0,
        url: 'https://example.invalid/0',
        path: path.relative(raw.path, from: fixture.root.path),
        imageHash: '',
        downloadStatusIndex: DownloadStatus.downloaded.index,
      );
      await appDb.into(appDb.image).insert(row);
      next.upsertImage(0, GalleryImage.fromImageData(row));
      await book.ensureImagesLoaded();
      await appDb.transaction(() => service.copyImageInfo(book.toGalleryDownloadedData(), next.toGalleryDownloadedData(), 0, 0));
      expect(page(output(destination), '0.png').readAsBytesSync(), first.readAsBytesSync());
      expect(service.get(52, gallery)!.imageStatuses, [success, paused]);
      expect(other.readAsBytesSync(), [5]);
    });

    test('closing and restarting the service isolates an old process that ignores termination', () async {
      service.process.stopOnKill = false;
      final temp = await startModel();
      service.onDelete();
      expect(service.process.kills, 1);
      final restarted = _OfflineService()..onProcessRequested = (file) => file.writeAsBytesSync(png);
      superResolutionService = restarted;
      restarted.finish();
      await restarted.doInitBean();
      await restarted.executor.join(withWaiting: true);
      await restarted.executor.close();
      expect(restarted.get(gid, gallery)!.status, success);
      temp.writeAsBytesSync([33]);
      service.finish();
      await idle();
      expect(first.readAsBytesSync(), png);
      expect((await stored(gallery))!.status, success.index);
    });

    test('a late archive process cannot publish to a replacement row with the same paths', () async {
      page(unpacked, '0.gif').renameSync(path.join(unpacked.path, '0.jpg'));
      final target = page(output(unpacked), '0.png')..writeAsBytesSync([7]);
      final temp = await startModel(type: archive);
      final peer = AppDb.forTesting(NativeDatabase(database));
      addTearDown(peer.close);
      await peer.customStatement("UPDATE archive_downloaded_v2 SET token = 'replacement'");
      final before = await stored(archive);
      temp.writeAsBytesSync(png);
      service.finish();
      await idle();
      expect(target.readAsBytesSync(), [7]);
      expect(await stored(archive), before);
      expect(service.get(gid, archive)!.status, paused);
    });

    test('a replacement file wins over a failed commit and the displaced original remains recoverable', () async {
      final temp = await startModel();
      await appDb.customStatement('PRAGMA foreign_keys = ON');
      await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES gallery_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
      await appDb.customStatement(
          "CREATE TRIGGER fail_page AFTER UPDATE ON super_resolution_info_v2 WHEN NEW.image_statuses = '2,2' BEGIN INSERT INTO hold VALUES (-1); END");
      writes.beforeCommit = () {
        first.renameSync(path.join(fixture.root.path, 'displaced.png'));
        first.writeAsBytesSync([99]);
      };
      temp.writeAsBytesSync(png);
      service.finish();
      await idle();
      expect(first.readAsBytesSync(), [99]);
      final saved = output(album).listSync().whereType<File>().singleWhere((file) => file.path.endsWith('.part'));
      expect(saved.readAsBytesSync(), [3]);
      expect((await stored(gallery))!.imageStatuses, '0,2');
    }, skip: !Platform.isMacOS);

    Directory moveAlbum() {
      final moved = album.renameSync(path.join(downloads.path, '$gid - Moved'));
      final images = [
        for (final name in ['0.jpg', '1.gif'])
          GalleryImage(url: 'https://example.invalid/$name', path: name, downloadStatus: DownloadStatus.downloaded).toJson(),
      ];
      page(moved, GalleryDownloadService.metadataFileName).writeAsStringSync(jsonEncode({
        'gallery': book.toGalleryDownloadedData().toJson(),
        'images': jsonEncode(images),
      }));
      return moved;
    }

    test('a skipped progress reset cannot commit a path repair with the previous running row', () async {
      await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 1, image_statuses = '2,1' WHERE type = 0");
      await appDb.customStatement('CREATE TRIGGER skip BEFORE UPDATE ON super_resolution_info_v2 BEGIN SELECT RAISE(IGNORE); END');
      moveAlbum();
      expect(await fixture.service.restoreTasks(), 0);
      expect(fixture.service.galleryDownloadInfos[gid], same(book));
      expect((await stored(gallery))!.status, running.index);
      await appDb.customStatement('DROP TRIGGER skip');
      expect(await fixture.service.restoreTasks(), 1);
      expect((await stored(gallery))!.status, paused.index);
    });

    test('a queued job cannot follow a replacement directory at the same path', () async {
      final blocker = Completer<void>();
      service.executor.scheduleTask<void>(0, () => blocker.future);
      try {
        expect(await service.superResolve(gid, gallery), isTrue);
        album.renameSync(path.join(fixture.root.path, 'original'));
        album.createSync();
        page(album, '1.gif').writeAsBytesSync([88]);
      } finally {
        blocker.complete();
      }
      await idle();
      expect(output(album).existsSync(), isFalse);
      expect(original.status, paused);
    }, skip: !Platform.isMacOS);

    test('a queued job cannot overwrite a replacement output directory in the same album', () async {
      final blocker = Completer<void>();
      service.executor.scheduleTask<void>(0, () => blocker.future);
      final keep = page(output(album), '1.gif');
      try {
        expect(await service.superResolve(gid, gallery), isTrue);
        output(album).renameSync(path.join(fixture.root.path, 'old'));
        output(album).createSync();
        keep.writeAsBytesSync([99]);
      } finally {
        blocker.complete();
      }
      await idle();
      expect(keep.readAsBytesSync(), [99]);
      expect(original.status, paused);
    }, skip: !Platform.isMacOS);

    for (final retained in [true, false]) {
      test('path repair retires a queued task and rechecks completed outputs (present: $retained)', () async {
        await appDb.customStatement("UPDATE super_resolution_info_v2 SET status = 1, image_statuses = '2,1' WHERE type = 0");
        final blocker = Completer<void>();
        service.executor.scheduleTask<void>(0, () => blocker.future);
        final moved = moveAlbum();
        final enhanced = page(output(moved), '0.png');
        if (!retained) {
          enhanced.renameSync(path.join(fixture.root.path, 'old.png'));
        }
        try {
          await service.doInitBean();
          expect(service.get(gid, gallery)!.status, running);
          expect(await fixture.service.restoreTasks(), 1);
          expect(fixture.service.galleryDownloadInfos[gid]!.taskId, isNot(book.taskId));
        } finally {
          blocker.complete();
        }
        await idle();
        expect(service.get(gid, gallery)!.status, paused);
        final row = (await stored(gallery))!;
        expect(row.status, paused.index);
        expect(row.imageStatuses, retained ? '2,0' : '0,0');
        expect(service.calls, 0);
        service.onProcessRequested = (file) => file.writeAsBytesSync(png);
        service.finish();
        expect(await service.superResolve(gid, gallery), isTrue);
        await idle();
        expect((await stored(gallery))!.status, success.index);
        expect(enhanced.readAsBytesSync(), retained ? [3] : png);
        expect(page(output(moved), '1.gif').readAsBytesSync(), [1, 1]);
      });
    }

    test('same gid has separate gallery and archive results, with recoverable originals', () async {
      expect(await service.deleteSuperResolve(gid, archive), isTrue);
      expect(await stored(archive), isNull);
      expect(service.get(gid, archive), isNull);
      expect(output(unpacked).existsSync(), isFalse);
      expect(first.readAsBytesSync(), [3]);
      expect(await service.deleteSuperResolve(gid, gallery), isTrue);
      expect(await stored(gallery), isNull);
      expect(output(album).existsSync(), isFalse);
      expect(page(album, '0.jpg').readAsBytesSync(), [0, 1]);
      expect(page(unpacked, '0.gif').readAsBytesSync(), [8]);
      expect(other.readAsBytesSync(), [5]);
      await verifyBackup();
      expect(await service.superResolve(gid, archive), isTrue);
      await idle();
      expect(second.readAsBytesSync(), [8]);
    });

    test('ignored, aborted and failed commits keep the files, memory and database for retry', () async {
      await appDb.customStatement('PRAGMA foreign_keys = ON');
      await appDb.customStatement(
        'CREATE TABLE hold(gid INTEGER, type INTEGER, FOREIGN KEY(gid, type) REFERENCES super_resolution_info_v2(gid, type) DEFERRABLE INITIALLY DEFERRED)',
      );
      for (final clause in [
        'BEFORE DELETE ON super_resolution_info_v2 BEGIN SELECT RAISE(IGNORE); END',
        "BEFORE DELETE ON super_resolution_info_v2 BEGIN SELECT RAISE(ABORT, 'blocked'); END",
        'AFTER DELETE ON super_resolution_info_v2 BEGIN INSERT INTO hold VALUES (OLD.gid, OLD.type); END',
      ]) {
        await appDb.customStatement('CREATE TRIGGER fail_delete $clause');
        expect(await service.deleteSuperResolve(gid, gallery), isFalse);
        await unchanged();
        await appDb.customStatement('DROP TRIGGER fail_delete');
      }
      expect(await service.deleteSuperResolve(gid, gallery), isTrue);
    });

    test('a replacement user task cannot inherit an in-flight deletion', () async {
      writes.hold = 'delete';
      final deleting = service.deleteSuperResolve(gid, gallery);
      await writes.entered.future;
      expect(await service.superResolve(gid, gallery), isFalse);
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      final replacement = SuperResolutionInfo(gallery, paused, [paused, paused]);
      service.superResolutionInfoTable.put(gid, gallery, replacement);
      writes.release();
      expect(await deleting, isFalse);
      expect(service.get(gid, gallery), same(replacement));
      expect(first.readAsBytesSync(), [3]);
      expect(await stored(gallery), isNotNull);
    });

    test('a committed delete never revisits the original name or clears the new job', () async {
      final replacement = SuperResolutionInfo(gallery, paused, [paused, paused]);
      writes.afterCommit = () {
        output(album).createSync();
        first.writeAsBytesSync([77]);
        service.superResolutionInfoTable.put(gid, gallery, replacement);
      };
      expect(await service.deleteSuperResolve(gid, gallery), isTrue);
      expect(service.get(gid, gallery), same(replacement));
      expect(first.readAsBytesSync(), [77]);
      expect(second.readAsBytesSync(), [4]);
    });

    for (final target in ['root', 'album', 'output']) {
      test('a replacement $target at the same path survives the SQLite wait', () async {
        writes.hold = 'delete';
        final deleting = service.deleteSuperResolve(gid, archive);
        await writes.entered.future;
        final dir = target == 'root'
            ? downloads
            : target == 'album'
                ? unpacked
                : output(unpacked);
        final relative = path.relative(second.path, from: dir.path);
        final renamed = dir.renameSync(path.join(fixture.root.path, 'moved'));
        second.parent.createSync(recursive: true);
        second.writeAsBytesSync([77]);
        writes.release();
        expect(await deleting, isFalse);
        expect(second.readAsBytesSync(), [77]);
        expect(page(renamed, relative).readAsBytesSync(), [4]);
        expect(await stored(archive), isNotNull);
      }, skip: !Platform.isMacOS);
    }

    test('a different gallery or archive in SQLite no longer owns this deletion', () async {
      await appDb.customStatement("UPDATE gallery_queue_identity SET task_id = 'other'");
      await appDb.customStatement("UPDATE archive_downloaded_v2 SET token = 'other'");
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(await service.deleteSuperResolve(gid, archive), isFalse);
      await unchanged();
    });

    test('metadata belonging to a different work blocks both deletions', () async {
      page(album, GalleryDownloadService.metadataFileName).writeAsStringSync('{"gallery":{"gid":51,"token":"other"}}');
      page(unpacked, ArchiveDownloadService.metadataFileName).writeAsStringSync('{"gid":51,"token":"other"}');
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(await service.deleteSuperResolve(gid, archive), isFalse);
      await unchanged();
    });

    test('progress replaced in another window cannot be deleted by a stale menu', () async {
      await appDb.customStatement("UPDATE super_resolution_info_v2 SET image_statuses = '0,2' WHERE type = 0");
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(service.get(gid, gallery), same(original));
      expect((await stored(gallery))!.imageStatuses, '0,2');
      expect(first.readAsBytesSync(), [3]);
    });

    test('new nested directories and symlinks cannot become cleanup targets', () async {
      writes.hold = 'delete';
      final deleting = service.deleteSuperResolve(gid, gallery);
      await writes.entered.future;
      final nested = page(output(album), 'nested/keep.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync([6]);
      writes.release();
      expect(await deleting, isFalse);
      expect(nested.readAsBytesSync(), [6]);
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      await unchanged();
      final saved = output(album).renameSync(path.join(fixture.root.path, 'saved'));
      Link(output(album).path).createSync(output(unpacked).path);
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(page(saved, '0.png').readAsBytesSync(), [3]);
      expect(second.readAsBytesSync(), [4]);
    }, skip: Platform.isWindows);

    test('an in-place edit after commit survives even when the file identity is unchanged', () async {
      late File edited;
      writes.afterCommit = () {
        final temporary = downloads.listSync().whereType<Directory>().singleWhere((dir) => path.basename(dir.path).startsWith('.jhentai-delete-'));
        edited = page(output(temporary), '0.png')..writeAsBytesSync([88, 89, 90]);
      };
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(edited.readAsBytesSync(), [88, 89, 90]);
      expect(page(album, '0.jpg').readAsBytesSync(), [0, 1]);
      expect(second.readAsBytesSync(), [4]);
      expect(await stored(gallery), isNull);
    });

    test('only a source in the correct album with the correct page number authorizes cleanup', () async {
      Future<void> usePath(String name) => appDb.customStatement('UPDATE image SET path = ? WHERE serialNo = 0', [name]);
      for (final invalid in [
        path.join(album.path, 'extra', '0.jpg'),
        path.relative(path.join(album.path, 'extra', '0.jpg'), from: fixture.root.path),
        path.join(album.path, '1.jpg'),
        path.join(album.path, '0.old.jpg'),
      ]) {
        await usePath(invalid);
        expect(await service.deleteSuperResolve(gid, gallery), isFalse, reason: invalid);
        expect(first.readAsBytesSync(), [3]);
        expect(await stored(gallery), isNotNull);
      }
      await usePath(path.join(album.path, '0.jpg'));
      page(output(album), '1.gif').writeAsBytesSync([44]);
      expect(await service.deleteSuperResolve(gid, gallery), isTrue);
      expect(output(album).existsSync(), isFalse);
      expect(page(album, '1.gif').readAsBytesSync(), [1, 1]);
      expect(second.readAsBytesSync(), [4]);
    });

    test('a nested work added after commit is never recursively cleaned', () async {
      late File newcomer;
      writes.afterCommit = () {
        final temporary = downloads.listSync().whereType<Directory>().singleWhere((dir) => path.basename(dir.path).startsWith('.jhentai-delete-'));
        newcomer = page(output(temporary), 'other/keep.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync([99]);
      };
      expect(await service.deleteSuperResolve(gid, gallery), isFalse);
      expect(newcomer.readAsBytesSync(), [99]);
      expect(second.readAsBytesSync(), [4]);
    });

    test('changing the configured root during deletion keeps both roots', () async {
      writes.hold = 'delete';
      final deleting = service.deleteSuperResolve(gid, gallery);
      await writes.entered.future;
      final target = fixture.root.createTempSync('other-');
      final keep = page(target, path.relative(first.path, from: downloads.path))
        ..createSync(recursive: true)
        ..writeAsBytesSync([99]);
      downloadSetting.downloadPath.value = target.path;
      writes.release();
      expect(await deleting, isFalse);
      await unchanged();
      expect(keep.readAsBytesSync(), [99]);
    });
  });
}

class _Writes extends QueryInterceptor {
  String? hold;
  final entered = Completer<void>();
  final _release = Completer<void>();
  void Function()? afterCommit;
  void Function()? beforeCommit;
  QueryExecutor? _deletion;
  QueryExecutor? _progress;

  void release() {
    if (!_release.isCompleted) {
      _release.complete();
    }
  }

  Future<void> _wait(String name, String statement) async {
    if (hold == name && statement.contains('super_resolution_info_v2')) {
      hold = null;
      entered.complete();
      await _release.future;
    }
  }

  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) async {
    await _wait('update', statement);
    if (statement.contains('super_resolution_info_v2')) {
      _progress = executor;
    }
    return executor.runUpdate(statement, args);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.startsWith('INSERT')) {
      await _wait('insert', statement);
    }
    return executor.runSelect(statement, args);
  }

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) async {
    final count = await executor.runDelete(statement, args);
    if (statement.contains('super_resolution_info_v2')) {
      _deletion = executor;
      await _wait('delete', statement);
    }
    return count;
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    if (identical(inner, _progress) || identical(inner, _deletion)) {
      beforeCommit?.call();
      beforeCommit = null;
    }
    await inner.send();
    if (identical(inner, _deletion)) {
      afterCommit?.call();
      afterCommit = null;
    }
  }
}

class _OfflineService extends SuperResolutionService {
  final requested = Completer<void>();
  final launch = Completer<Process>();
  final process = _Process();
  int calls = 0;

  late String temporaryOutput;
  void Function(File)? onProcessRequested;

  @override
  Future<Process> startProcess(GalleryImage rawImage, String output) {
    temporaryOutput = output;
    calls++;
    onProcessRequested?.call(File(output));
    if (!requested.isCompleted) {
      requested.complete();
    }
    return launch.future;
  }

  void finish() {
    if (!launch.isCompleted) {
      launch.complete(process);
    }
    if (!process.done.isCompleted) {
      process.done.complete(0);
    }
  }
}

class _Process extends Fake implements Process {
  final waiting = Completer<void>();
  final done = Completer<int>();
  int kills = 0;
  bool drained = false;
  bool stopOnKill = true;

  @override
  Stream<List<int>> get stdout async* {
    drained = true;
    yield [1];
  }

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  Future<int> get exitCode {
    if (!waiting.isCompleted) {
      waiting.complete();
    }
    return done.future;
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    if (!stopOnKill) {
      return false;
    }
    if (!done.isCompleted) {
      done.complete(0);
    }
    return true;
  }
}
