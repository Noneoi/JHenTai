import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOY6Fr2HwAFAwJMGH1EqAAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory downloads;
  late ArchiveDownloadService service;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('jhentai-archive-cover-');
    final originalPathService = pathService;
    final originalDownloadSetting = downloadSetting;
    final originalLog = log;

    downloads = await Directory(join(root.path, 'downloads')).create();
    pathService = PathService()
      ..appSupportDir = root
      ..appDocDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()..downloadPath = downloads.path.obs;
    final database = appDb = AppDb();
    log = _SilentLog();
    service = ArchiveDownloadService();

    addTearDown(() async {
      await database.close();
      pathService = originalPathService;
      downloadSetting = originalDownloadSetting;
      log = originalLog;
      await root.delete(recursive: true);
    });
  });

  Future<void> init(List<ArchiveDownloadedData> tasks) async {
    for (final task in tasks) {
      await appDb.into(appDb.archiveDownloaded).insert(task);
    }
    await service.doInitBean();
    addTearDown(() => Get.delete<ArchiveDownloadService>(force: true));
  }

  test('uses the same first page as the offline reader for original and resized archives', () async {
    final original = _task(1, sanitizedTitle: 'original', isOriginal: true, status: ArchiveStatus.paused);
    final resized = _task(2, sanitizedTitle: 'resized', status: ArchiveStatus.paused);
    await init([original, resized]);

    for (final task in [original, resized]) {
      final zip = Archive();
      for (final name in ['10.PNG', '2.png', '1.txt', '2.webp', '00.jpg/nested.png']) {
        zip.addFile(ArchiveFile(name, _png.length, _png));
      }
      final zipPath = service.computePackingFileDownloadPath(task);
      await File(zipPath).writeAsBytes(ZipEncoder().encode(zip)!);
      service.archiveDownloadInfos[task.gid]!.archiveStatus = ArchiveStatus.downloaded;
      expect(service.getLocalArchiveCover(task.gid), isNull);

      await HttpOverrides.runZoned(() async {
        await service.downloadArchive(task, resume: true);
        expect(service.archiveDownloadInfos[task.gid]!.archiveStatus, ArchiveStatus.completed);

        final lookup = service.getLocalArchiveCover(task.gid)!;
        expect(service.getLocalArchiveCover(task.gid), same(lookup));
        final cover = (await lookup)!;
        expect(isAbsolute(cover.path), isTrue);
        expect(await cover.readAsBytes(), _png);
        expect(service.getLocalArchiveCover(task.gid), same(lookup));

        final expected = await _legacyReaderPageNames(Directory(service.computeArchiveUnpackingPath(task)));
        expect(expected, unorderedEquals(['2.png', '2.webp', '10.PNG']));
        expect(expected.last, '10.PNG');
        final readerPages = await service.getUnpackedImages(task.gid);
        expect(readerPages.map((page) => basename(page.path!)), expected);
        expect(join(pathService.getVisibleDir().path, readerPages.first.path), cover.path);
      }, createHttpClient: (_) => throw StateError('Offline archive lookup opened an HTTP client'));
    }
  });

  test('preserves existing page indices and the first image for archives with tied filenames', () async {
    final task = _task(1, sanitizedTitle: 'mixed extensions');
    await init([task]);
    final directory = await Directory(service.computeArchiveUnpackingPath(task)).create();
    for (int page = 1; page <= 20; page++) {
      for (final extension in ['webp', 'png', 'jpg']) {
        await File(join(directory.path, '$page.$extension')).writeAsBytes(_png);
      }
    }

    final expected = await _legacyReaderPageNames(directory);
    final cover = await service.getLocalArchiveCover(task.gid);
    final readerPages = await service.getUnpackedImages(task.gid);
    expect(readerPages.map((page) => basename(page.path!)), expected);
    expect(cover?.path, join(pathService.getVisibleDir().path, readerPages.first.path));
  });

  test('falls back for unfinished tasks, missing images, and a reported local read failure', () async {
    final paused = _task(1, sanitizedTitle: 'partial', status: ArchiveStatus.paused);
    final missing = _task(2, sanitizedTitle: 'missing');
    final empty = _task(3, sanitizedTitle: 'empty');
    final unreadable = _task(4, sanitizedTitle: 'unreadable');
    await init([paused, missing, empty, unreadable]);

    await _writeImage(service.computeArchiveUnpackingPath(paused), '1.png');
    await Directory(service.computeArchiveUnpackingPath(empty)).create();
    final file = await _writeImage(service.computeArchiveUnpackingPath(unreadable), '1.png');

    expect(service.getLocalArchiveCover(99), isNull);
    expect(service.getLocalArchiveCover(paused.gid), isNull);
    expect(await service.getLocalArchiveCover(missing.gid), isNull);
    expect(await service.getLocalArchiveCover(empty.gid), isNull);

    final lookup = service.getLocalArchiveCover(unreadable.gid)!;
    expect((await lookup)?.path, file.path);
    await file.delete();
    await expectLater(file.readAsBytes(), throwsA(isA<FileSystemException>()));
    service.reportLocalArchiveCoverFailure(unreadable.gid, lookup);
    final failed = service.getLocalArchiveCover(unreadable.gid);
    expect(await failed, isNull);
    expect(service.getLocalArchiveCover(unreadable.gid), same(failed));
  });

  test('looks under the changed download root and drops stale lookup results and errors', () async {
    final task = _task(1, sanitizedTitle: 'book');
    await init([task]);
    final String archiveName = basename(service.computeArchiveUnpackingPath(task));
    await _writeImage(join(downloads.path, archiveName), '10.png');

    final movedRoot = await Directory(join(downloads.parent.path, 'moved')).create();
    final newCover = await _writeImage(join(movedRoot.path, archiveName), '2.png');
    final oldLookup = service.getLocalArchiveCover(task.gid)!;
    downloadSetting.downloadPath.value = movedRoot.path;

    final newLookup = service.getLocalArchiveCover(task.gid);
    expect(await oldLookup, isNull);
    expect((await newLookup)?.path, newCover.path);
    service.reportLocalArchiveCoverFailure(task.gid, oldLookup);
    expect(service.getLocalArchiveCover(task.gid), same(newLookup));
  });

  test('rechecks restored legacy paths and drops the old cover when the task is deleted and restored', () async {
    final title = List.filled(50, '示例').join();
    final task = _task(1, title: title, sanitizedTitle: 'stale-name');
    await init([task]);
    expect(await service.getLocalArchiveCover(task.gid), isNull);

    final legacyTitle = DownloadPathResolver.computeLegacyArchiveTitle(title);
    final directory = join(downloads.path, 'Archive - ${task.gid} - $legacyTitle');
    final metadata = task.toJson()..remove('sanitizedTitle');
    final firstCover = await _writeImage(directory, '10.png');
    await File(join(directory, ArchiveDownloadService.metadataFileName)).writeAsString(jsonEncode(metadata));
    expect(await service.restoreTasks(), 1);
    final oldLookup = service.getLocalArchiveCover(task.gid)!;
    expect((await oldLookup)?.path, firstCover.path);

    final deletion = service.deleteArchive(task.gid);
    expect(service.getLocalArchiveCover(task.gid), isNull);
    await deletion;
    expect(await firstCover.exists(), isFalse);

    final updatedCover = await _writeImage(directory, '2.png');
    await File(join(directory, ArchiveDownloadService.metadataFileName)).writeAsString(jsonEncode(metadata));
    expect(await service.restoreTasks(), 1);
    final newLookup = service.getLocalArchiveCover(task.gid);
    service.reportLocalArchiveCoverFailure(task.gid, oldLookup);
    expect((await newLookup)?.path, updatedCover.path);
    expect(service.getLocalArchiveCover(task.gid), same(newLookup));
  });
}

Future<List<String>> _legacyReaderPageNames(Directory directory) async {
  final entries = await directory.list().toList();
  final images = entries.whereType<File>().where((file) => FileUtil.isImageExtension(file.path)).toList()..sort(FileUtil.naturalCompareFile);
  return images.map((file) => basename(file.path)).toList();
}

Future<File> _writeImage(String directory, String name) async {
  await Directory(directory).create(recursive: true);
  return File(join(directory, name)).writeAsBytes(_png);
}

ArchiveDownloadedData _task(int gid,
    {String title = 'Synthetic archive', required String sanitizedTitle, bool isOriginal = false, ArchiveStatus status = ArchiveStatus.completed}) {
  return ArchiveDownloadedData(
    gid: gid,
    token: 'token',
    title: title,
    category: 'Manga',
    pageCount: 3,
    galleryUrl: 'https://example.invalid/gallery',
    coverUrl: 'https://example.invalid/cover.png',
    size: 100,
    publishTime: '2026-11-28 08:00:00',
    archiveStatusCode: status.code,
    archivePageUrl: 'https://example.invalid/archive',
    isOriginal: isOriginal,
    insertTime: '2026-11-28 08:00:00',
    sortOrder: 0,
    groupName: 'default',
    tags: '',
    parseSource: 0,
    sanitizedTitle: sanitizedTitle,
  );
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}
}
