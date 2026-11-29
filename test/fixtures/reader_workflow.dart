import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'pump_io.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');

class ReaderWorkflowFixture {
  ReaderWorkflowFixture(this.gid, this.pageCount);

  final int gid;
  final int pageCount;
  late List<GalleryImage> images;
  bool _databaseClosed = false;

  Future<void> install() async {
    _databaseClosed = false;
    final root = Directory.systemTemp.createTempSync('jhentai-bookmark-reader-');
    final previousPath = pathService;
    final previousDb = appDb;
    final previousProgress = readProgressService;
    final previousDownloads = galleryDownloadService;
    final previousSettings = readSetting;
    final previousLog = log;
    final previousWake = wakelockPlusPlatformInstance;
    final previousPaths = PathProviderPlatform.instance;
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    appDb = AppDb();
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    PathProviderPlatform.instance = _TestPaths(root.path);
    wakelockPlusPlatformInstance = _Wake();
    log = _QuietLog();
    readSetting = ReadSetting();
    readProgressService = ReadProgressService();
    readSetting.displayFirstPageAlone.value = false;
    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    galleryDownloadService = GalleryDownloadService();
    addTearDown(() async {
      if (!_databaseClosed) {
        await galleryDownloadService.shutdown();
        await appDb.close();
      }
      Get.reset();
      appDb = previousDb;
      pathService = previousPath;
      log = previousLog;
      readSetting = previousSettings;
      readProgressService = previousProgress;
      galleryDownloadService = previousDownloads;
      wakelockPlusPlatformInstance = previousWake;
      PathProviderPlatform.instance = previousPaths;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      root.deleteSync(recursive: true);
    });

    await localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
    await readProgressService.updateReadProgress('$gid', 2);
    await appDb.into(appDb.galleryDownloaded).insert(GalleryDownloadedData(
          gid: gid,
          token: '0123456789',
          title: 'Reader fixture',
          category: 'Manga',
          galleryUrl: 'https://example.invalid/book',
          pageCount: pageCount,
          publishTime: '2026-01-01 00:00',
          downloadStatusIndex: 4,
          insertTime: '2026-01-01 00:00:00',
          downloadOriginalImage: false,
          priority: 4,
          sortOrder: 0,
          groupName: 'Folio',
          tags: '',
        ));
    images = [];
    final cache = Directory(p.join(root.path, cacheImageFolderName))..createSync();
    for (int index = 0; index < pageCount; index++) {
      final url = 'https://example.invalid/page-$index.png';
      final name = '$index.png';
      File(p.join(root.path, name)).writeAsBytesSync(_png);
      File(p.join(cache.path, keyToMd5(url))).writeAsBytesSync(_png);
      final row = ImageData(gid: gid, serialNo: index, url: url, path: name, imageHash: '', downloadStatusIndex: DownloadStatus.downloaded.index);
      await appDb.into(appDb.image).insert(row);
      images.add(GalleryImage.fromImageData(row));
    }
    await galleryDownloadService.doInitBean();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    Get.delete<ReadPageLogic>(force: true);
    await tester.pump();
    await pumpOperation(tester, galleryDownloadService.shutdown());
    await pumpOperation(tester, appDb.close());
    _databaseClosed = true;
  }
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Wake extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
}
