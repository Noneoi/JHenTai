import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const timeout = Duration(seconds: 3);
  late Directory root;
  late _OfflineArchives archives;
  late _Reads reads;

  setUp(() async {
    final (db, paths, settings, network) = (appDb, pathService, downloadSetting, networkSetting);
    final (logger, gallery, archive, upscale) = (log, galleryDownloadService, archiveDownloadService, superResolutionService);
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    root = await Directory.systemTemp.createTemp('jh-download-guard-');
    final downloads = Directory(path.join(root.path, 'downloads'))..createSync();
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
    log = _SilentLog();
    reads = _Reads();
    appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(reads));
    galleryDownloadService = GalleryDownloadService();
    archiveDownloadService = archives = _OfflineArchives();
    superResolutionService = SuperResolutionService();
    addTearDown(() async {
      await galleryDownloadService.shutdown();
      await Get.delete<ArchiveDownloadService>(force: true);
      Get.reset();
      await appDb.close();
      appDb = db;
      pathService = paths;
      downloadSetting = settings;
      networkSetting = network;
      log = logger;
      galleryDownloadService = gallery;
      archiveDownloadService = archive;
      superResolutionService = upscale;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      await root.delete(recursive: true);
    });
  });

  test('a broken partial stays paused and removable while healthy neighbors recover before automatic restore', () async {
    final rows = [
      _archive(1, ArchiveStatus.downloading),
      _archive(2, ArchiveStatus.unlocking),
      _archive(3, ArchiveStatus.paused),
      _archive(4, ArchiveStatus.downloading),
      _archive(5, ArchiveStatus.completed),
      _archive(6, ArchiveStatus.waitingIsolate),
      _archive(7, ArchiveStatus.needReUnlock),
    ];
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, rows));
    final partials = <int, File>{};
    for (final row in rows) {
      final savePath = archives.computePackingFileDownloadPath(row);
      // A synthetic JDownloader header, restored from a separate backup before truncation.
      final header = utf8.encode(jsonEncode({
        'url': row.downloadUrl,
        'savePath': savePath,
        'totalBytes': 8,
        'chunks': jsonEncode([
          {'size': 8, 'downloadedBytes': 3}
        ]),
      }));
      final backup = File(path.join(root.path, 'backup-${row.gid}'));
      backup.writeAsBytesSync([header.length & 255, header.length >> 8, ...header, ...List.filled(16384 - header.length - 2, 0), 1, 2, 3]);
      final partial = partials[row.gid] = backup.copySync('$savePath.jdtemp');
      expect(partial.readAsBytesSync(), backup.readAsBytesSync());
    }
    partials[1]!.writeAsBytesSync([12, 0, 123]);
    partials[2]!.writeAsBytesSync([]);
    partials[5]!.writeAsBytesSync([1]);
    partials[7]!.writeAsBytesSync([5, 0]);
    final before = partials.map((gid, file) => MapEntry(gid, file.readAsBytesSync()));
    downloadSetting.restoreTasksAutomatically.value = true;
    final ready = archives.completed;
    await archives.initBean().timeout(timeout);
    expect(await ready.timeout(timeout), isTrue);
    expect(archives.resumed, [4, 6]);
    expect(archives.restoredAfterReady, isTrue);
    final tasks = archives.archiveDownloadInfos;
    for (final gid in [1, 2]) {
      expect(tasks[gid]!.archiveStatus, ArchiveStatus.paused);
      expect(tasks[gid]!.downloadTask, isNull);
      await archives.pauseDownloadArchive(gid);
    }
    expect(tasks[3]!.archiveStatus, ArchiveStatus.paused);
    expect(tasks[4]!.archiveStatus, ArchiveStatus.downloading);
    for (final gid in [3, 4]) {
      expect(tasks[gid]!.downloadTask?.currentBytes, 3);
      expect(tasks[gid]!.speedComputer.downloadedBytes, 3);
    }
    expect(tasks[5]!.archiveStatus, ArchiveStatus.completed);
    expect(tasks[6]!.archiveStatus, ArchiveStatus.waitingIsolate);
    expect(tasks[7]!.archiveStatus, ArchiveStatus.needReUnlock);
    expect(partials.map((gid, file) => MapEntry(gid, file.readAsBytesSync())), before);

    await archives.deleteArchive(1);
    expect(tasks.keys, unorderedEquals([2, 3, 4, 5, 6, 7]));
    expect((await appDb.select(appDb.archiveDownloaded).get()).map((row) => row.gid), unorderedEquals(tasks.keys));
    expect(partials.remove(1)!.existsSync(), isFalse);
    before.remove(1);
    expect(partials.map((gid, file) => MapEntry(gid, file.readAsBytesSync())), before);
  });

  for (final table in ['gallery_group', 'archive_group']) {
    test('a failed $table read signals failure and releases dependent startup', () async {
      reads.failOn = table;
      final galleryReady = galleryDownloadService.completed;
      final archiveReady = archives.completed;
      final dependent = superResolutionService.doInitBean();
      await galleryDownloadService.initBean();
      await archives.initBean();
      expect(await galleryReady.timeout(timeout), table != 'gallery_group');
      expect(await archiveReady.timeout(timeout), table != 'archive_group');
      expect((log as _SilentLog).errors, hasLength(1));
      expect(archives.resumed, isEmpty);
      await dependent.timeout(timeout);
    });
  }
}

ArchiveDownloadedData _archive(int gid, ArchiveStatus status) => ArchiveDownloadedData(
      gid: gid,
      token: 'fixture',
      title: 'Synthetic',
      category: 'Manga',
      pageCount: 1,
      galleryUrl: 'https://example.invalid/gallery/$gid',
      coverUrl: '',
      size: 8,
      publishTime: '2026-01-01 00:00:00',
      archiveStatusCode: status.code,
      archivePageUrl: 'https://example.invalid/archive/$gid',
      downloadUrl: 'https://example.invalid/$gid.zip',
      isOriginal: false,
      insertTime: '2026-01-01 00:00:00',
      sortOrder: gid,
      groupName: 'Saved',
      tags: '',
      parseSource: 0,
      sanitizedTitle: 'Demo',
    );

// Construct real workers from local metadata, but never start the network pipeline.
class _OfflineArchives extends ArchiveDownloadService {
  final resumed = <int>[];
  bool restoredAfterReady = false;

  @override
  Future<void> downloadArchive(ArchiveDownloadedData archive, {bool resume = false, bool reParse = false}) async {
    resumed.add(archive.gid);
  }

  @override
  Future<int> restoreTasks() async {
    restoredAfterReady = await completed;
    return super.restoreTasks();
  }
}

class _Reads extends QueryInterceptor {
  String? failOn;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (failOn != null && statement.contains(failOn!)) {
      throw StateError('Unavailable group table');
    }
    return executor.runSelect(statement, args);
  }
}

class _SilentLog extends LogService {
  final errors = <Object>[];

  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add(msg);
}
