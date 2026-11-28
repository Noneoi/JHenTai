import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/archive_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/pages/download/grid/archive/archive_grid_download_page.dart';
import 'package:jhentai/src/pages/download/list/archive/archive_list_download_page.dart';
import 'package:jhentai/src/pages/download_search/download_search_page.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:jhentai/src/widget/eh_archive_cover.dart';
import 'package:path/path.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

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

  testWidgets('archive list, grid and download search paint the reader’s first page before consulting the network', (tester) async {
    final green = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');
    final red = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN4qKD4HwAFKgIiUg8IMQAAAABJRU5ErkJggg==');
    final blue = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQ8r34HwAENQJI6uOmaAAAAABJRU5ErkJggg==');
    final previousService = archiveDownloadService;
    final previousConfig = localConfigService;
    final previousPaths = PathProviderPlatform.instance;
    final previousClient = debugNetworkImageHttpClientProvider;
    final requests = <String>[];
    final server = (await tester.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    final client = _SocketAccess().createHttpClient(null)..findProxy = (_) => 'DIRECT';
    debugNetworkImageHttpClientProvider = () => client;
    PathProviderPlatform.instance = _TemporaryPathProvider(downloads.path);
    archiveDownloadService = service;
    localConfigService = _DefaultArchiveSettings();
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    final task = _task(57, sanitizedTitle: 'fixture').copyWith(coverUrl: 'http://127.0.0.1:${server.port}/original.png');
    final directory = Directory(service.computeArchiveUnpackingPath(task));
    await tester.runAsync(() async {
      server.listen((request) {
        requests.add(request.uri.path);
        request.response.persistentConnection = false;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(blue);
        request.response.close();
      });
      await ArchiveGroupDao.insertArchiveGroup(const ArchiveGroupData(groupName: 'default', sortOrder: 0));
      await init([task]);
      await directory.create(recursive: true);
      await File(join(directory.path, '10.png')).writeAsBytes(red);
      await File(join(directory.path, '2.png')).writeAsBytes(green);
      await File(join(directory.path, '1.txt')).writeAsString('metadata');
      final pages = await service.getUnpackedImages(task.gid);
      expect(basename(pages.first.path!), '2.png');
    });
    addTearDown(() async {
      archiveDownloadService = previousService;
      localConfigService = previousConfig;
      debugNetworkImageHttpClientProvider = previousClient;
      PathProviderPlatform.instance = previousPaths;
      client.close(force: true);
      await server.close(force: true);
      Get.reset();
    });

    Future<void> display(Widget Function() build) async {
      await tester.pumpWidget(GetMaterialApp(home: Builder(builder: (_) => build())));
      await tester.pump();
    }

    Future<void> expectLocal() async {
      expect(await _paintedPixel(tester, local: true), [31, 180, 69, 255]);
      expect(requests, isEmpty);
    }

    await display(ArchiveListDownloadPage.new);
    await expectLocal();
    final cachedLookup = service.getLocalArchiveCover(task.gid);
    await display(ArchiveGridDownloadPage.new);
    await expectLocal();
    expect(find.byType(ArchiveGridDownloadPage), findsOneWidget);
    await tester.tap(find.text('default(1)'));
    await expectLocal();
    await display(DownloadSearchPage.new);
    await tester.enterText(find.byType(TextField), 'Synthetic');
    await tester.pump(const Duration(milliseconds: 350));
    await expectLocal();
    expect(service.getLocalArchiveCover(task.gid), same(cachedLookup));

    // A new root with a corrupt first page must use this archive's original thumbnail.
    final moved = Directory(join(downloads.parent.path, 'moved'));
    await tester.runAsync(() async {
      final folder = Directory(join(moved.path, basename(directory.path)));
      await folder.create(recursive: true);
      await File(join(folder.path, '1.png')).writeAsString('corrupt');
    });
    downloadSetting.downloadPath.value = moved.path;
    expect(await _paintedPixel(tester, local: false), [42, 77, 209, 255]);
    expect(requests, ['/original.png']);
    expect(await service.getLocalArchiveCover(task.gid), isNull);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    debugNetworkImageHttpClientProvider = previousClient;
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
    final names = [
      for (var page = 1; page <= 20; page++)
        for (final extension in ['webp', 'png', 'jpg']) '$page.$extension',
      '002.png',
      '9223372036854775807.webp',
      '9223372036854775808.jpg',
      '99999999999999999999999.png',
      '1.extra.jpg',
      '本編+２!.png',
      '本編+10!.jpg',
    ];
    for (final name in names) {
      await File(join(directory.path, name)).writeAsBytes(_png);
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

// File decoding and loopback IO run on the real event loop while widget frames use the test clock.
Future<List<int>> _paintedPixel(WidgetTester tester, {required bool local}) async {
  final cover = find.byType(EHArchiveCover, skipOffstage: false);
  final frames = find.descendant(of: cover, matching: local ? find.byType(RawImage) : find.byType(ExtendedRawImage));
  for (var attempt = 0; attempt < 120; attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    ui.Image? image;
    if (frames.evaluate().isNotEmpty) {
      final widget = tester.widget(frames.first);
      image = widget is RawImage ? widget.image : (widget as ExtendedRawImage).image;
    }
    if (image != null) {
      final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.rawRgba));
      return bytes!.buffer.asUint8List(bytes.offsetInBytes, 4);
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Timed out waiting for the ${local ? "local" : "remote"} cover to paint');
}

class _SocketAccess extends HttpOverrides {}

class _DefaultArchiveSettings extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => null;
}

class _TemporaryPathProvider extends PathProviderPlatform {
  _TemporaryPathProvider(this.directory);
  final String directory;

  @override
  Future<String?> getTemporaryPath() async => directory;
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}
}
