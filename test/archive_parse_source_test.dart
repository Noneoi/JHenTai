import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:dio/dio.dart' show CancelToken, Dio, DioException, DioExceptionType, Headers, InterceptorsWrapper, Options, RequestOptions, Response;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response, Value;
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/archive_bot_response/archive_bot_response.dart';
import 'package:jhentai/src/model/archive_unlock_result.dart';
import 'package:jhentai/src/network/archive_bot_request.dart';
import 'package:jhentai/src/network/eh_cookie_manager.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/download/grid/archive/archive_grid_download_page_logic.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as path;

import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const gid = 17;
  final paused = ArchiveDownloadedData(
    gid: gid,
    token: 'fixture',
    title: 'Synthetic',
    category: 'Manga',
    pageCount: 1,
    galleryUrl: 'fixture:gallery',
    coverUrl: '',
    size: 8,
    publishTime: '2000-01-01 00:00:00',
    archiveStatusCode: ArchiveStatus.paused.code,
    archivePageUrl: 'fixture:archive',
    downloadPageUrl: 'fixture:page',
    downloadUrl: 'fixture:transfer',
    isOriginal: false,
    insertTime: '2000-01-01 00:00:00',
    sortOrder: 3,
    groupName: 'Saved',
    tags: 'other:sample',
    parseSource: ArchiveParseSource.official.code,
    sanitizedTitle: 'Demo',
  );
  late Directory root;
  late File database;
  late _OfflineArchives service;
  late ArchiveDownloadInfo info;
  late bool closed;
  late _CancelRequests requests;
  final locked = paused.copyWith(archiveStatusCode: ArchiveStatus.needReUnlock.code);

  Future<void> start([ArchiveDownloadedData? row]) async {
    if (row != null) {
      await appDb.into(appDb.archiveDownloaded).insert(row);
    }
    service = _OfflineArchives();
    await service.doInitBean();
    info = service.archiveDownloadInfos[gid]!;
  }

  setUp(() async {
    final (db, downloadsBefore, network, logger) = (appDb, downloadSetting, networkSetting, log);
    final originalRequests = ehRequest;
    ehRequest = requests = _CancelRequests();
    final warnings = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    root = await Directory.systemTemp.createTemp('archive-source-');
    final downloads = Directory(path.join(root.path, 'downloads'))..createSync();
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    networkSetting = NetworkSetting()..proxyType.value = JProxyType.direct;
    log = _SilentLog();
    database = File(path.join(root.path, 'sample.sqlite'));
    appDb = AppDb.forTesting(NativeDatabase(database));
    closed = false;
    addTearDown(() async {
      await Get.delete<ArchiveDownloadService>(force: true);
      if (!closed) {
        await appDb.close();
      }
      appDb = db;
      ehRequest = originalRequests;
      downloadSetting = downloadsBefore;
      networkSetting = network;
      log = logger;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = warnings;
      await root.delete(recursive: true);
    });
  });

  for (final source in ArchiveParseSource.values) {
    test('changing to ${source.name} clears both temporary URLs and retires the old worker across restart', () async {
      final other = ArchiveParseSource.values.singleWhere((value) => value != source);
      await start(paused.copyWith(parseSource: other.code));
      expect(info.downloadTask?.url, paused.downloadUrl);
      expect(await service.changeParseSource(gid, source), isTrue);
      final saved = paused.copyWith(parseSource: source.code, downloadPageUrl: const Value(null), downloadUrl: const Value(null));
      expect(await ArchiveDao.selectArchives(), [saved]);
      expect(service.archives.single, saved);
      expect((info.parseSource, info.downloadPageUrl, info.downloadUrl, info.downloadTask), (source.code, null, null, null));
      await Get.delete<ArchiveDownloadService>(force: true);
      await appDb.close();
      appDb = AppDb.forTesting(NativeDatabase(database));
      await start();
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect((info.parseSource, info.downloadPageUrl, info.downloadUrl, info.downloadTask), (source.code, null, null, null));
    });
  }

  Future<void> expectRefusal(ArchiveDownloadedData expected) async {
    final original = service.archives.single;
    final before = (info.parseSource, info.downloadPageUrl, info.downloadUrl, info.downloadTask, info.archiveStatus);
    expect(await service.changeParseSource(gid, ArchiveParseSource.bot), isFalse);
    expect(await ArchiveDao.selectArchives(), [expected]);
    expect(service.archives.single, same(original));
    expect((info.parseSource, info.downloadPageUrl, info.downloadUrl, info.downloadTask, info.archiveStatus), before);
  }

  test('preserves an existing ZIP, transfer, final copy or dangling link without retiring the worker', () async {
    await start(paused);
    final zip = info.downloadTask!.savePath;
    for (final name in [zip, '$zip.jdtemp', '$zip.jdcopy']) {
      final file = File(name)..writeAsBytesSync([1, 2, 3]);
      await expectRefusal(paused);
      expect(file.readAsBytesSync(), [1, 2, 3]);
      file.renameSync(path.join(root.path, path.basename(name)));
    }
    final link = Link('$zip.jdtemp')..createSync(path.join(root.path, 'missing'));
    await expectRefusal(paused);
    expect(link.existsSync(), isTrue);
  }, skip: Platform.isWindows);

  (File, List<int>) createPartial({int received = 3}) {
    final zip = path.join(downloadSetting.downloadPath.value, 'ArchiveV2 - $gid - Demo.zip');
    final header = utf8.encode(jsonEncode({
      'url': paused.downloadUrl,
      'savePath': zip,
      'totalBytes': 8,
      'chunks': jsonEncode([
        {'size': 8, 'downloadedBytes': received}
      ]),
    }));
    final bytes = [
      header.length & 255, header.length >> 8, ...header, ...List.filled(16384 - header.length - 2, 0),
      for (var i = 1; i <= received; i++) i,
    ];
    final file = File('$zip.jdtemp')..writeAsBytesSync(bytes);
    return (file, bytes);
  }

  for (final existing in [false, true]) {
    test('an idle downloader cannot take over a replaced partial (existing=$existing)', () async {
      if (existing) {
        createPartial();
      }
      await start(paused);
      final file = File(info.downloadTask!.downloadPath);
      if (existing) {
        file.renameSync(path.join(root.path, 'original'));
      }
      final (_, replacement) = createPartial();
      service.expectResume = true;
      await service.resumeDownloadArchive(gid);
      expect(service.resumed, isEmpty);
      await service.deleteArchive(gid);
      expect(file.readAsBytesSync(), replacement);
      expect(await ArchiveDao.selectArchives(), [paused]);
    }, skip: !Platform.isMacOS && existing);
  }

  for (final fault in ['wrong album', 'overrun', 'truncated', 'bad total', 'empty']) {
    test('a partial with invalid metadata stays idle ($fault)', () async {
      final (file, bytes) = createPartial();
      final meta = jsonDecode(utf8.decode(bytes.sublist(2, 2 + bytes[0] + 256 * bytes[1])));
      switch (fault) {
        case 'wrong album':
          meta['savePath'] = path.join(root.path, 'another.zip');
        case 'overrun':
          meta['chunks'] = '[{"size":8,"downloadedBytes":9}]';
        case 'truncated':
          meta['chunks'] = '[{"size":8,"downloadedBytes":4}]';
        case 'bad total':
          meta['totalBytes'] = 3;
        case 'empty':
          meta['chunks'] = '[]';
      }
      final data = utf8.encode(jsonEncode(meta));
      bytes.setRange(0, 2 + data.length, [data.length & 255, data.length >> 8, ...data]);
      file.writeAsBytesSync(bytes);
      await start(paused);
      expect(info.downloadTask, isNull);
      service.expectResume = true;
      await service.resumeDownloadArchive(gid);
      expect(service.resumed, isEmpty);
      expect(file.readAsBytesSync(), bytes);
      expect(await ArchiveDao.selectArchives(), [paused]);
    });
  }

  test('an unreadable but removable partial is not passed to the destructive recovery constructor', () async {
    final (file, bytes) = createPartial();
    expect((await Process.run('chmod', ['000', file.path])).exitCode, 0);
    try {
      expect(file.readAsBytesSync, throwsA(isA<FileSystemException>()));
      await start(paused);
      expect(info.downloadTask, isNull);
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect(file.existsSync(), isTrue);
    } finally {
      if (file.existsSync()) {
        await Process.run('chmod', ['600', file.path]);
      }
    }
    expect(file.readAsBytesSync(), bytes);
  }, skip: Platform.isWindows);

  test('migrating the root keeps readable partials with their original archive name', () async {
    final (file, bytes) = createPartial();
    final next = root.createTempSync('moved-');
    final migrated = file.copySync(path.join(next.path, path.basename(file.path)));
    downloadSetting.downloadPath.value = next.path;
    await start(paused);
    expect(info.downloadTask?.currentBytes, 3);
    expect(info.downloadTask?.downloadPath, migrated.path);
    expect(file.readAsBytesSync(), bytes);
    expect(migrated.readAsBytesSync(), bytes);
  });

  test('a resumable partial keeps its old source, progress and bytes even after restart', () async {
    final (file, bytes) = createPartial();
    await start(paused);
    expect(info.downloadTask?.currentBytes, 3);
    await expectRefusal(paused);
    await Get.delete<ArchiveDownloadService>(force: true);
    await start();
    expect(info.downloadTask?.currentBytes, 3);
    expect(info.parseSource, paused.parseSource);
    expect(file.readAsBytesSync(), bytes);
  });

  test('active, completed and unpacking tasks keep their status, worker and URLs', () async {
    await start(paused);
    for (final status in ArchiveStatus.values.where((s) => s.code > ArchiveStatus.paused.code)) {
      final active = paused.copyWith(archiveStatusCode: status.code);
      await appDb.into(appDb.archiveDownloaded).insertOnConflictUpdate(active);
      info.archiveStatus = status;
      await expectRefusal(active);
    }
  });

  test('an interrupted local extraction shown as paused cannot be redirected to a downloader', () async {
    final unpacking = paused.copyWith(archiveStatusCode: ArchiveStatus.unpacking.code);
    await start(unpacking);
    expect(info.archiveStatus, ArchiveStatus.paused);
    await expectRefusal(unpacking);
  });

  test('peer replacements, changes in status or temporary URLs and an absent row cannot be overwritten', () async {
    await start(paused);
    for (final replacement in [
      paused.copyWith(token: 'other'),
      paused.copyWith(archiveStatusCode: ArchiveStatus.downloading.code),
      paused.copyWith(downloadPageUrl: const Value('fixture:new-page')),
      paused.copyWith(downloadUrl: const Value('fixture:new-transfer')),
      paused.copyWith(parseSource: ArchiveParseSource.bot.code),
    ]) {
      await appDb.into(appDb.archiveDownloaded).insertOnConflictUpdate(replacement);
      await expectRefusal(replacement);
    }
    await appDb.delete(appDb.archiveDownloaded).go();
    expect(await service.changeParseSource(gid, ArchiveParseSource.bot), isFalse);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(info.downloadTask?.url, paused.downloadUrl);
  });

  test('silent skips, aborts and deferred commit failures leave the original worker reusable', () async {
    await start(paused);
    await appDb.customStatement('PRAGMA foreign_keys = ON');
    await appDb.customStatement('CREATE TABLE hold(gid INTEGER REFERENCES archive_downloaded_v2(gid) DEFERRABLE INITIALLY DEFERRED)');
    for (final rule in [
      'BEFORE UPDATE ON archive_downloaded_v2 BEGIN SELECT RAISE(IGNORE); END',
      "BEFORE UPDATE ON archive_downloaded_v2 BEGIN SELECT RAISE(ABORT, 'refused'); END",
      'AFTER UPDATE ON archive_downloaded_v2 BEGIN INSERT INTO hold VALUES (-1); END',
    ]) {
      await appDb.customStatement('CREATE TRIGGER refuse $rule');
      await expectRefusal(paused);
      await appDb.customStatement('DROP TRIGGER refuse');
    }
    expect(await service.changeParseSource(gid, ArchiveParseSource.bot), isTrue);
  });

  test('moving the root, switching it in a peer or adding a partial during the write cancels the edit', () async {
    await start(paused);
    await galleryDownloadService.runWithGalleryDownloadPathChange(() => expectRefusal(paused));
    final original = downloadSetting.downloadPath.value;
    final moving = service.changeParseSource(gid, ArchiveParseSource.bot);
    downloadSetting.downloadPath.value = root.createTempSync('moved-').path;
    expect(await moving, isFalse);
    downloadSetting.downloadPath.value = original;
    final config = LocalConfigService(appDb);
    await config.write(configKey: ConfigEnum.downloadSetting, value: '{"downloadPath":"elsewhere"}');
    await expectRefusal(paused);
    await config.delete(configKey: ConfigEnum.downloadSetting);
    final changing = service.changeParseSource(gid, ArchiveParseSource.bot);
    final partial = File('${service.computePackingFileDownloadPath(paused)}.jdtemp')..writeAsStringSync('keep');
    expect(await changing, isFalse);
    expect(partial.readAsStringSync(), 'keep');
    expect(await ArchiveDao.selectArchives(), [paused]);
  });

  test('concurrent removal wins without a stale source update or task resurrection', () async {
    await start(paused);
    final backup = path.join(root.path, 'backup.sqlite');
    await appDb.customStatement('VACUUM INTO ?', [backup]);
    final restored = AppDb.forTesting(NativeDatabase(File(backup).copySync(path.join(root.path, 'restored.sqlite'))));
    addTearDown(restored.close);
    expect(await restored.select(restored.archiveDownloaded).get(), [paused]);
    final changing = service.changeParseSource(gid, ArchiveParseSource.bot);
    final removing = service.deleteArchive(gid);
    expect(await changing, isFalse);
    await removing;
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(service.archiveDownloadInfos, isEmpty);
    expect(await restored.select(restored.archiveDownloaded).get(), [paused]);
  });

  test('a tag refresh follows the same task and an overlapping edit cannot reuse its old URL', () async {
    await start(paused);
    final original = service.archives.single;
    final fresh = paused.copyWith(tags: 'artist:fresh', groupName: 'New', sortOrder: 7);
    await appDb.into(appDb.archiveDownloaded).insertOnConflictUpdate(fresh);
    final changing = service.changeParseSource(gid, ArchiveParseSource.bot);
    service.applyRefreshedTags(0, fresh.tags, '2001-01-01');
    expect(await service.changeParseSource(gid, ArchiveParseSource.bot), isFalse);
    expect(await changing, isTrue);
    expect(service.currentArchive(original, info), same(service.archives.single));
    expect(service.archives.single.tags, fresh.tags);
    expect(await ArchiveDao.selectArchives(), [
      fresh.copyWith(parseSource: ArchiveParseSource.bot.code, downloadPageUrl: const Value(null), downloadUrl: const Value(null)),
    ]);
  });

  test('a window holding the previous source cannot write its old URLs back even after switching back', () async {
    await start(paused);
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    await peer.select(peer.archiveDownloaded).get();
    for (final source in [ArchiveParseSource.bot, ArchiveParseSource.official]) {
      final saved = paused.copyWith(parseSource: source.code, downloadPageUrl: const Value(null), downloadUrl: const Value(null));
      await peer.update(peer.archiveDownloaded).write(ArchiveDownloadedCompanion(
            parseSource: Value(source.code),
            downloadPageUrl: const Value(null),
            downloadUrl: const Value(null),
          ));
      expect(await ArchiveDao.selectArchives(), [saved]);
      await service.resumeDownloadArchive(gid);
      expect(await ArchiveDao.selectArchives(), [saved]);
      expect(info.archiveStatus, ArchiveStatus.paused);
    }
  });

  for (final kind in ['copy', 'link', 'zip']) {
    test('a pre-existing $kind blocks transfer before a downloader can claim its output', () async {
      await start(paused);
      service.expectResume = true;
      final zip = info.downloadTask!.savePath;
      final target = kind == 'zip' ? zip : '$zip.jdcopy';
      if (kind == 'link') {
        Link(target).createSync(path.join(root.path, 'absent'));
      } else {
        File(target).writeAsStringSync('unrelated');
      }
      await service.resumeDownloadArchive(gid);
      expect(service.resumed, isEmpty);
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect(await ArchiveDao.selectArchives(), [paused]);
      if (kind == 'link') {
        expect(Link(target).targetSync(), path.join(root.path, 'absent'));
      } else {
        expect(File(target).readAsStringSync(), 'unrelated');
      }
    }, skip: kind == 'link' && Platform.isWindows);
  }

  test('a persisted root changed by another window prevents an old paused worker from starting', () async {
    await start(paused);
    service.expectResume = true;
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    final moved = root.createTempSync('moved-');
    await LocalConfigService(peer).write(configKey: ConfigEnum.downloadSetting, value: jsonEncode({'downloadPath': moved.path}));
    await service.resumeDownloadArchive(gid);
    expect(service.resumed, isEmpty);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(await ArchiveDao.selectArchives(), [paused]);
  });

  test('a pending local extraction written by another window blocks a stale network resume', () async {
    await start(paused);
    service.expectResume = true;
    await appDb.into(appDb.localConfig).insert(const LocalConfigData(configKey: 'archivePendingUnpack', subConfigKey: '$gid', value: '{}', utime: '0'));
    await service.resumeDownloadArchive(gid);
    expect(service.resumed, isEmpty);
    expect(await ArchiveDao.selectArchives(), [paused]);
  });

  test('startup cannot adopt or delete an unconfirmed same-name ZIP', () async {
    final zip = File(path.join(downloadSetting.downloadPath.value, 'ArchiveV2 - $gid - Demo.zip'))..writeAsStringSync('other');
    await start(paused);
    expect(info.downloadTask, isNull);
    await service.resumeDownloadArchive(gid);
    await service.deleteArchive(gid);
    expect(service.resumed, isEmpty);
    expect(zip.readAsStringSync(), 'other');
    expect(await ArchiveDao.selectArchives(), [paused]);
  });

  test('a final copy left in the original root blocks automatic startup and remains untouched', () async {
    final copy = File(path.join(downloadSetting.downloadPath.value, 'ArchiveV2 - $gid - Demo.zip.jdcopy'))..writeAsStringSync('keep');
    await start(paused.copyWith(archiveStatusCode: ArchiveStatus.downloading.code));
    expect(service.resumed, isEmpty);
    expect(info.archiveStatus, ArchiveStatus.paused);
    expect(info.downloadTask, isNull);
    expect(copy.readAsStringSync(), 'keep');
  });

  test('an old confirmation cannot cancel or unlock after a local source change', () async {
    await start(locked);
    final confirm = service.prepareArchiveReUnlock(service.archives.single);
    expect(await service.changeParseSource(gid, ArchiveParseSource.bot), isTrue);
    await confirm();
    expect(requests.calls, 0);
    expect(service.resumed, isEmpty);
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
  });

  test('a rejected cancellation must not continue into the download pipeline', () async {
    await start(locked);
    requests.reject = true;
    await service.prepareArchiveReUnlock(service.archives.single)();
    expect(requests.calls, greaterThan(0));
    expect(service.resumed, isEmpty);
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
  });

  test('a restart during cancellation cannot auto-unlock before the reply', () async {
    await start(locked);
    service.expectResume = true;
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    late ArchiveDownloadedData waiting;
    requests.beforeReply = () async {
      waiting = await peer.select(peer.archiveDownloaded).getSingle();
    };
    await service.prepareArchiveReUnlock(service.archives.single)();
    expect(waiting.archiveStatusCode, ArchiveStatus.needReUnlock.code);
    expect((waiting.downloadPageUrl, waiting.downloadUrl), (null, null));
    expect(service.resumed, [gid]);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.unlocking.code);
  });

  test('a confirmed re-unlock proceeds once with empty URLs and keeps the partial bytes', () async {
    final (partial, before) = createPartial();
    await start(locked);
    service.expectResume = true;
    expect(info.downloadTask!.currentBytes, 3);
    await service.prepareArchiveReUnlock(service.archives.single)();
    expect(requests.calls, 1);
    expect(service.resumed, [gid]);
    expect(partial.readAsBytesSync(), before);
    expect((info.downloadTask, info.downloadPageUrl, info.downloadUrl), (null, null, null));
    expect(await ArchiveDao.selectArchives(), [
      locked.copyWith(archiveStatusCode: ArchiveStatus.unlocking.code, downloadUrl: const Value(null), downloadPageUrl: const Value(null)),
    ]);
  });

  test('a failed unlock after cancellation stays consistent and retryable without the former URLs', () async {
    await appDb.into(appDb.archiveDownloaded).insert(locked);
    final real = ArchiveDownloadService();
    await real.doInitBean();
    requests.rejectUnlock = true;
    await real.prepareArchiveReUnlock(real.archives.single)();
    expect(requests.calls, 1);
    expect(requests.unlocks, 3);
    final saved = (await ArchiveDao.selectArchives()).single;
    expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, null, null));
    expect(await real.changeParseSource(gid, ArchiveParseSource.bot), isTrue);
  });

  Future<ArchiveDownloadService> openReal(ArchiveDownloadedData row) async {
    await appDb.into(appDb.archiveDownloaded).insert(row);
    final real = ArchiveDownloadService();
    await real.doInitBean();
    info = real.archiveDownloadInfos[gid]!;
    addTearDown(info.speedComputer.dispose);
    return real;
  }

  test('an offline page stops after three attempts and keeps the unlocked page for resume', () async {
    final real = await openReal(locked);
    requests.page = 'fixture:new-page';
    await real.prepareArchiveReUnlock(real.archives.single)();
    expect((requests.calls, requests.unlocks, requests.resolves), (1, 1, 3));
    expect(info.archiveStatus, ArchiveStatus.paused);
    final saved = (await ArchiveDao.selectArchives()).single;
    expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, requests.page, null));
  });

  _OfflineBot useBot() {
    final providers = (archiveBotRequest, archiveBotSetting);
    addTearDown(() {
      archiveBotRequest = providers.$1;
      archiveBotSetting = providers.$2;
    });
    final bot = _OfflineBot();
    archiveBotRequest = bot;
    archiveBotSetting = ArchiveBotSetting()..apiKey.value = 'fixture';
    return bot;
  }

  test('offline bot resolution has one retry budget and never falls back to unlocking', () async {
    final bot = useBot();
    final real = await openReal(locked.copyWith(parseSource: ArchiveParseSource.bot.code));
    await real.prepareArchiveReUnlock(real.archives.single)();
    expect(bot.reparse, [true, true, true]);
    expect((requests.calls, requests.unlocks, requests.resolves), (0, 0, 0));
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
  });

  for (final failure in [true, false]) {
    test('pausing during an unlock keeps late replies and retries out of the next attempt (failure=$failure)', () async {
      final real = await openReal(locked);
      requests
        ..page = 'fixture:late-page'
        ..rejectUnlock = failure
        ..duringUnlock = () => real.pauseDownloadArchive(gid);
      await real.prepareArchiveReUnlock(real.archives.single)();
      expect((requests.unlocks, requests.resolves), (1, 0));
      expect((info.archiveStatus, info.downloadPageUrl), (ArchiveStatus.paused, null));
      final saved = (await ArchiveDao.selectArchives()).single;
      expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, null, null));
    });
  }

  Future<ArchiveDownloadService> fullQueue(ArchiveDownloadedData row) async {
    // Occupy all slots without opening a socket. Inspect the URL that the
    // real queue and SQLite would use when capacity becomes available.
    downloadSetting.archiveDownloadIsolateCount.value = DownloadSetting.maxArchiveIsolates;
    await appDb.into(appDb.archiveDownloaded).insert(paused.copyWith(gid: gid + 1));
    final real = await openReal(row);
    real.archiveDownloadInfos[gid + 1]!.archiveStatus = ArchiveStatus.downloading;
    expect(real.archiveDownloadInfos[gid + 1]!.downloadTask!.isolateCount, 10);
    return real;
  }

  test('the cookie interceptor blocks a queued request and ignores changes from a retired account', () async {
    final jar = EHCookieManager(LocalConfigService(appDb), onAccountChanged: () {}, onFavoriteSessionChanged: (_) {});
    final transport = Dio();
    addTearDown(() => transport.close(force: true));
    final calls = <String>[];
    transport.interceptors
      ..add(jar)
      ..add(InterceptorsWrapper(onRequest: (options, handler) {
        calls.add(options.method);
        expect(options.headers[HttpHeaders.cookieHeader], contains('ipb_member_id=22'));
        requests.favoriteSessionRevision.value++;
        handler.resolve(
          Response(
            requestOptions: options,
            data: 'late',
            statusCode: 200,
            headers: Headers.fromMap({HttpHeaders.setCookieHeader: ['ipb_member_id=11']}),
          ),
          true,
        );
      }));
    final stale = requests.archiveOptions();
    await jar.replaceCookies([Cookie('ipb_member_id', '22')]);
    requests.favoriteSessionRevision.value++;
    final url = 'https://${NetworkSetting.host2IPs.keys.first}/fixture';
    await expectLater(transport.post(url, options: stale), throwsA(isA<DioException>().having((e) => e.type, 'type', DioExceptionType.cancel)));
    expect(calls, isEmpty);
    await transport.get(url, options: requests.archiveOptions());
    expect(calls, ['GET']);
    expect(jar.cookies.singleWhere((cookie) => cookie.name == 'ipb_member_id').value, '22');
  });

  test('a changed bot configuration cannot take over an in-flight retry', () async {
    final bot = useBot()..onResolve = () => archiveBotSetting.apiKey.value = 'other-fixture';
    final real = await openReal(locked.copyWith(parseSource: ArchiveParseSource.bot.code));
    await real.prepareArchiveReUnlock(real.archives.single)();
    expect(bot.reparse, [true]);
    expect((requests.calls, requests.unlocks, requests.resolves), (0, 0, 0));
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.paused.code);
  });

  for (final target in ['EH/41', 'EH/82', 'EX/41', null]) {
    test('a cold restart only repeats a pending official request for its confirmed account and site ($target)', () async {
      requests.archiveAccount = 'EH/41';
      await start(locked);
      expect(await service.cancelArchive(gid), isTrue);
      final saved = (await ArchiveDao.selectArchives()).single;
      expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.unlocking.code, null, null));
      // This is the committed state while an unlock is awaiting the server.
      await Get.delete<ArchiveDownloadService>(force: true);
      await appDb.close();
      appDb = AppDb.forTesting(NativeDatabase(database));
      ehRequest = requests = _CancelRequests()..archiveAccount = target;
      service = _OfflineArchives()..expectResume = true;
      await service.doInitBean();
      if (target == 'EH/41') {
        expect(service.resumed, [gid]);
        expect(await ArchiveDao.selectArchives(), [saved]);
      } else {
        await service.resumeAllDownloadArchive();
        expect(service.resumed, isEmpty);
        expect(service.archiveDownloadInfos[gid]!.archiveStatus, ArchiveStatus.needReUnlock);
        expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
      }
      expect((requests.calls, requests.unlocks), (0, 0));
    });
  }

  test('a bulk resume after switching accounts cannot replace the original approval', () async {
    requests.archiveAccount = 'EH/41';
    await start(locked);
    expect(await service.cancelArchive(gid), isTrue);
    await service.pauseDownloadArchive(gid);
    expect(info.archiveStatus, ArchiveStatus.paused);
    requests.archiveAccount = 'EH/82';
    requests.favoriteSessionRevision.value++;
    service.expectResume = true;
    await service.resumeAllDownloadArchive();
    expect(service.resumed, isEmpty);
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
  });

  test('a refused account receipt cannot commit the unlocking status or start a transfer', () async {
    requests.archiveAccount = 'EH/41';
    await start(locked);
    await appDb.customStatement("""
      CREATE TRIGGER refuse_owner BEFORE INSERT ON local_config
      WHEN NEW.config_key = 'archiveUnlockOwner' BEGIN SELECT RAISE(IGNORE); END
    """);
    await service.prepareArchiveReUnlock(service.archives.single)();
    expect(service.resumed, isEmpty);
    expect(await ArchiveDao.ownsUnlock(appDb, locked, requests.archiveAccount), isFalse);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    await appDb.customStatement('DROP TRIGGER refuse_owner');
    expect(await service.cancelArchive(gid), isTrue);
    expect(await ArchiveDao.ownsUnlock(appDb, locked, requests.archiveAccount), isTrue);
    await service.deleteArchive(gid);
    expect(await ArchiveDao.selectArchives(), isEmpty);
    expect(await ArchiveDao.ownsUnlock(appDb, locked, requests.archiveAccount), isFalse);
  });

  test('an unowned pending unlock requires confirmation but a stored page can still resume', () async {
    final legacy = paused.copyWith(
      archiveStatusCode: ArchiveStatus.parsingDownloadPageUrl.code,
      downloadUrl: const Value(null),
      downloadPageUrl: const Value(null),
    );
    final ready = legacy.copyWith(gid: gid + 1, downloadPageUrl: const Value('fixture:ready'));
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, [legacy, ready]));
    requests.archiveAccount = 'EH/41';
    service = _OfflineArchives()..expectResume = true;
    await service.doInitBean();
    expect(service.resumed, [gid + 1]);
    expect(service.archiveDownloadInfos[gid]!.archiveStatus, ArchiveStatus.needReUnlock);
    expect((await ArchiveDao.selectArchivesByGid([gid + 1]))[gid + 1], ready);
  });

  test('an old confirmation cannot cancel a transfer for a different account', () async {
    final real = await openReal(locked);
    final confirm = real.prepareArchiveReUnlock(real.archives.single);
    requests.favoriteSessionRevision.value++;
    requests.rejectUnlock = true;
    await confirm();
    expect((requests.calls, requests.unlocks), (0, 0));
    expect(await ArchiveDao.selectArchives(), [locked]);
  });

  test('switching accounts while a cancellation is in flight cannot admit a new unlock', () async {
    final real = await openReal(locked);
    requests
      ..beforeReply = () async {
        requests.favoriteSessionRevision.value++;
      }
      ..rejectUnlock = true;
    await real.prepareArchiveReUnlock(real.archives.single)();
    expect((requests.calls, requests.unlocks), (1, 0));
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
  });

  for (final failure in [false, true]) {
    test('an official lookup cannot poll or retry with the next account (failure=$failure)', () async {
      final real = await openReal(locked);
      requests
        ..page = 'fixture:next-account'
        ..preparing = 1
        ..rejectUnlock = failure
        ..duringUnlock = () async {
          requests.favoriteSessionRevision.value++;
        };
      await real.prepareArchiveReUnlock(real.archives.single)();
      expect((requests.calls, requests.unlocks, requests.resolves), (1, 1, 0));
      expect(info.archiveStatus, ArchiveStatus.needReUnlock);
      final saved = (await ArchiveDao.selectArchives()).single;
      expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.needReUnlock.code, null, null));
      await real.resumeAllDownloadArchive();
      expect((requests.calls, requests.unlocks, requests.resolves), (1, 1, 0));
    });
  }

  test('switching accounts while a page is being resolved discards a successful late address', () async {
    final real = await fullQueue(locked);
    requests
      ..page = 'https://archive.invalid/first'
      ..resolved = '/pack/2'
      ..duringResolve = () => requests.favoriteSessionRevision.value++;
    await real.prepareArchiveReUnlock(real.archives.singleWhere((a) => a.gid == gid))();
    expect((requests.calls, requests.unlocks, requests.resolves), (1, 1, 1));
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect(info.downloadTask, isNull);
    final saved = (await ArchiveDao.selectArchivesByGid([gid]))[gid]!;
    expect((saved.archiveStatusCode, saved.downloadUrl), (ArchiveStatus.needReUnlock.code, null));
  });

  test('a server that keeps returning no archive link backs off and pauses within one preparation budget', () async {
    final real = await openReal(locked);
    requests
      ..page = 'fixture:too-late'
      ..preparing = 120;
    final waits = <int>[];
    await runZoned(real.prepareArchiveReUnlock(real.archives.single), zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, delay, callback) {
        if (delay.inSeconds >= 1 && delay.inSeconds <= 5 && delay.inMilliseconds % 1000 == 0) {
          waits.add(delay.inSeconds);
          return parent.createTimer(zone, Duration.zero, callback);
        }
        return parent.createTimer(zone, delay, callback);
      },
    ));
    expect((requests.calls, requests.unlocks, requests.resolves), (1, 120, 0));
    expect(waits, [1, 2, 3, 4, ...List.filled(115, 5)]);
    expect(info.archiveStatus, ArchiveStatus.paused);
    final saved = (await ArchiveDao.selectArchives()).single;
    expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, null, null));
  });

  test('an official archive that is still preparing is polled before resolving the URL', () async {
    final real = await fullQueue(locked);
    requests
      ..page = 'https://archive.invalid/download'
      ..preparing = 2
      ..resolved = '/archive/2?autostart=yes&key=fixture';
    await real.prepareArchiveReUnlock(real.archives.singleWhere((a) => a.gid == gid))();
    expect((requests.calls, requests.unlocks, requests.resolves), (1, 3, 1));
    final saved = (await ArchiveDao.selectArchives()).singleWhere((a) => a.gid == gid);
    expect((saved.archiveStatusCode, saved.downloadPageUrl), (ArchiveStatus.waitingIsolate.code, requests.page));
    expect(saved.downloadUrl, 'https://archive.invalid/archive/2?key=fixture&start=1');
    expect(info.downloadTask!.url, saved.downloadUrl);
    expect(info.downloadTask!.status, TaskStatus.none);
    expect(info.speedComputer.isActive(), isFalse);
  });

  for (final original in [true, false]) {
    test('the bot keeps its own URL for the selected archive variant (original=$original)', () async {
      final bot = useBot()..resolved = 'https://archive.invalid/pack/2?start=existing';
      final real = await fullQueue(locked.copyWith(isOriginal: original, parseSource: ArchiveParseSource.bot.code));
      await real.prepareArchiveReUnlock(real.archives.singleWhere((a) => a.gid == gid))();
      expect(bot.reparse, [true]);
      expect((requests.calls, requests.unlocks, requests.resolves), (0, 0, 0));
      final saved = (await ArchiveDao.selectArchives()).singleWhere((a) => a.gid == gid);
      expect((saved.archiveStatusCode, saved.downloadPageUrl), (ArchiveStatus.waitingIsolate.code, null));
      expect(saved.downloadUrl, 'https://archive.invalid/pack/${original ? 2 : 3}?start=existing');
      expect(info.downloadTask!.url, saved.downloadUrl);
      expect(info.speedComputer.isActive(), isFalse);
    });
  }

  test('a persisted waiting task checks available slots on restart without another unlock', () async {
    await appDb.into(appDb.archiveDownloaded).insert(paused.copyWith(archiveStatusCode: ArchiveStatus.waitingIsolate.code));
    final real = _RestartWaiting();
    await real.doInitBean();
    info = real.archiveDownloadInfos[gid]!;
    addTearDown(info.speedComputer.dispose);
    await real.restored;
    expect((real.worker.starts, requests.expired, requests.unlocks, requests.resolves), (1, 1, 0, 3));
    expect(info.archiveStatus, ArchiveStatus.paused);
  });

  test('a quota error before the first window keeps the task locked without reusing its URL', () async {
    final real = await openReal(paused);
    requests.reason = 'IP quota exhausted';
    final worker = _GoneWorker(real.computePackingFileDownloadPath(paused));
    info
      ..archiveStatus = ArchiveStatus.parsedDownloadUrl
      ..downloadTask = worker;
    await real.downloadArchive(real.archives.single, resume: true);
    expect((worker.starts, requests.expired, requests.resolves, requests.unlocks), (1, 1, 0, 0));
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
    await real.resumeDownloadArchive(gid);
    expect((worker.starts, requests.calls, requests.unlocks), (1, 0, 0));
  });

  for (final managed in [true, false]) {
    test('live archive concurrency reserves slots before overlapping resizes (managed=$managed)', () async {
      downloadSetting.manageArchiveDownloadConcurrency.value = managed;
      final rows = List.generate(6, (i) => paused.copyWith(gid: gid + i));
      await appDb.batch((b) => b.insertAll(appDb.archiveDownloaded, rows));
      final real = ArchiveDownloadService();
      await real.doInitBean();
      final release = Completer<void>();
      final tasks = <_ResizingWorker>[];
      for (final item in real.archiveDownloadInfos.values) {
        final worker = _ResizingWorker(release.future);
        tasks.add(worker);
        item
          ..archiveStatus = ArchiveStatus.downloading
          ..downloadCompleter = Completer<void>()
          ..downloadTask = worker;
      }
      downloadSetting.archiveDownloadIsolateCount.value = 2;
      await Future<void>.delayed(Duration.zero);
      final requests = tasks.where((task) => task.resizing).length;
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(requests, managed ? 4 : 6);
      expect(tasks.fold<int>(0, (total, worker) => total + worker.isolateCount), managed ? 10 : 12);
      downloadSetting.archiveDownloadIsolateCount.value = 1;
      await Future<void>.delayed(Duration.zero);
      expect(tasks.every((worker) => worker.isolateCount == 1), isTrue);
    });
  }

  test('a starting archive reserves every configured worker until startup completes', () async {
    final other = paused.copyWith(gid: gid + 1);
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, [paused, other]));
    final real = ArchiveDownloadService();
    await real.doInitBean();
    final worker = _ResizingWorker(Future.value());
    real.archiveDownloadInfos[gid]!
      ..archiveStatus = ArchiveStatus.downloading
      ..downloadCompleter = Completer<void>()
      ..downloadTask = _StartingWorker(Future.value());
    real.archiveDownloadInfos[gid + 1]!
      ..archiveStatus = ArchiveStatus.downloading
      ..downloadCompleter = Completer<void>()
      ..downloadTask = worker;
    downloadSetting.archiveDownloadIsolateCount.value = 4;
    await Future<void>.delayed(Duration.zero);
    expect(worker.isolateCount, 1);
  });

  for (final (parts, staggered, occupied) in [(2, true, false), (4, false, false), (2, false, true), (1, false, true), (1, false, false)]) {
    test('a $parts-part download publishes once or protects late files (staggered=$staggered, occupied=$occupied)', () async {
      downloadSetting.archiveDownloadIsolateCount.value = parts;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final responses = <HttpResponse>[];
      final page = List.generate(65553, (i) => i % 251);
      final archive = Archive()..addFile(ArchiveFile('1.jpg', page.length, page)..compress = false);
      final bytes = ZipEncoder().encode(archive)!;
      final allResponses = Completer<void>();
      var heads = 0;
      final row = paused.copyWith(size: bytes.length, downloadUrl: Value('http://127.0.0.1:${server.port}/body'));
      final real = staggered ? ArchiveDownloadService(extractArchive: (_, __) async => false) : ArchiveDownloadService();
      final zip = File(real.computePackingFileDownloadPath(row));
      final copy = _HeldCopy(File('${zip.path}.jdcopy'));
      server.listen((request) async {
        if (request.method == 'HEAD') {
          heads++;
          request.response.contentLength = bytes.length;
          await request.response.close();
          return;
        }
        final range = RegExp(r'(\d+)-(\d+)').firstMatch(request.headers.value('range')!)!;
        if (occupied && !copy.file.existsSync()) {
          copy.file.writeAsStringSync('unrelated');
        }
        final response = request.response;
        response.statusCode = HttpStatus.partialContent;
        response.bufferOutput = false;
        response.headers.chunkedTransferEncoding = true;
        response.add(bytes.sublist(int.parse(range[1]!), int.parse(range[2]!) + 1));
        await response.flush();
        responses.add(response);
        if (responses.length == parts) {
          allResponses.complete();
        }
      });
      const limit = Duration(seconds: 8);
      await HttpOverrides.runWithHttpOverrides(() async {
        final initial = Zone.current;
        await IOOverrides.runZoned(() async {
          await appDb.into(appDb.archiveDownloaded).insert(row);
          await real.doInitBean();
          info = real.archiveDownloadInfos[gid]!;
          info.archiveStatus = ArchiveStatus.parsedDownloadUrl;
          addTearDown(info.speedComputer.dispose);
          final running = real.downloadArchive(real.archives.single, resume: true);
          try {
            await allResponses.future.timeout(limit);
            final timer = Stopwatch()..start();
            while (info.speedComputer.downloadedBytes != bytes.length && timer.elapsed < limit) {
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }
            expect(info.speedComputer.downloadedBytes, bytes.length);
            if (staggered) {
              await responses.first.close();
              await copy.started.future.timeout(limit);
              await responses.last.close();
            } else {
              await Future.wait(responses.map((response) => response.close()));
              if (!occupied) {
                await copy.started.future.timeout(limit);
              }
            }
            await Future.any([copy.duplicate.future, Future<void>.delayed(const Duration(milliseconds: 100))]);
          } finally {
            copy.release.complete();
            await running.timeout(limit);
          }
          if (occupied) {
            expect(copy.attempts, 0);
            expect(copy.file.readAsStringSync(), 'unrelated');
            expect(zip.existsSync(), isFalse);
            expect(info.archiveStatus, ArchiveStatus.paused);
            return;
          }
          expect((heads, responses.length, copy.attempts), (1, parts, 1));
          expect((await ArchiveUnpackState.load()).containsKey('$gid'), staggered);
          if (staggered) {
            expect(info.archiveStatus, ArchiveStatus.paused);
            expect(zip.readAsBytesSync(), bytes);
          } else {
            expect(info.archiveStatus, ArchiveStatus.completed);
            expect(File(path.join(real.computeArchiveUnpackingPath(row), '1.jpg')).readAsBytesSync(), page);
          }
        }, createFile: (name) => name == copy.file.path ? copy : initial.run(() => File(name)));
      }, _Loopback());
    });
  }

  test('a concurrency change during final copy cannot start a second copy in the real downloader', () async {
    final (partial, bytes) = createPartial(received: 8);
    final zip = File(partial.path.substring(0, partial.path.length - '.jdtemp'.length));
    final copy = _HeldCopy(File('${zip.path}.jdcopy'));
    final original = Zone.current;
    await IOOverrides.runZoned(() async {
      await appDb.into(appDb.archiveDownloaded).insert(paused);
      final real = ArchiveDownloadService(extractArchive: (_, __) async => false);
      await real.doInitBean();
      info = real.archiveDownloadInfos[gid]!;
      addTearDown(info.speedComputer.dispose);
      info.archiveStatus = ArchiveStatus.parsedDownloadUrl;
      final running = real.downloadArchive(real.archives.single, resume: true);
      try {
        await copy.started.future.timeout(const Duration(seconds: 5));
        expect(info.downloadTask!.status, TaskStatus.downloading);
        expect(info.speedComputer.downloadedBytes, info.size);
        downloadSetting.archiveDownloadIsolateCount.value = 2;
        await Future.any([copy.duplicate.future, Future<void>.delayed(const Duration(milliseconds: 150))]);
      } finally {
        copy.release.complete();
        await running.timeout(const Duration(seconds: 5));
      }
      expect(copy.attempts, 1);
      expect(zip.readAsBytesSync(), bytes.sublist(16384));
      expect(info.archiveStatus, ArchiveStatus.paused);
      expect((await ArchiveUnpackState.load()).containsKey('$gid'), isTrue);
    }, createFile: (name) => name == copy.file.path ? copy : original.run(() => File(name)));
  });

  test('changing concurrency on a paused real transfer preserves its partial until a verified resume', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final first = Completer<void>();
    final both = Completer<void>();
    final hits = <String>[];
    server.listen((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = 8192;
        await request.response.close();
        return;
      }
      // Hold each range request open until the actual downloader cancels it.
      hits.add(request.headers.value('range')!);
      if (hits.length == 1) {
        first.complete();
      } else if (hits.length == 3) {
        both.complete();
      }
    });
    final url = 'http://127.0.0.1:${server.port}/pending';
    await HttpOverrides.runWithHttpOverrides(() async {
      final real = await openReal(paused.copyWith(downloadUrl: Value(url)));
      final worker = info.downloadTask!;
      final partial = File(worker.downloadPath);
      try {
        info.archiveStatus = ArchiveStatus.parsedDownloadUrl;
        final work = real.downloadArchive(real.archives.single, resume: true);
        await first.future.timeout(const Duration(seconds: 5));
        await real.pauseDownloadArchive(gid);
        await work;
        expect(worker.status, TaskStatus.paused);
        final before = partial.readAsBytesSync();
        downloadSetting.archiveDownloadIsolateCount.value = 2;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(partial.readAsBytesSync(), before);
        await real.resumeDownloadArchive(gid);
        expect(info.archiveStatus, isNot(ArchiveStatus.paused));
        await both.future.timeout(const Duration(seconds: 5));
        expect(worker.isolateCount, 2);
        expect(hits.toSet(), hasLength(3));
        await real.pauseDownloadArchive(gid);
        await real.deleteArchive(gid);
        expect(await ArchiveDao.selectArchives(), isEmpty);
        expect(partial.existsSync(), isFalse);
      } finally {
        if (worker.status != TaskStatus.disposed) {
          await real.pauseDownloadArchive(gid);
          await worker.dispose();
        }
      }
    }, _Loopback());
  });

  for (final status in [404, 410]) {
    test('the real downloader can refresh a rejected initial HEAD ($status) without re-unlocking', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final hits = <String>[];
      server.listen((request) async {
        hits.add(request.method);
        request.response.statusCode = status;
        await request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}/expired';
      requests.expiredUrl = url;
      await HttpOverrides.runWithHttpOverrides(() async {
        final real = await openReal(paused.copyWith(downloadUrl: Value(url)));
        final worker = info.downloadTask!;
        expect(worker.status, TaskStatus.none);
        info.archiveStatus = ArchiveStatus.parsedDownloadUrl;
        await real.downloadArchive(real.archives.single, resume: true);
        expect(hits, ['HEAD']);
        expect((requests.expired, requests.resolves, requests.unlocks), (1, 3, 0));
        expect(info.downloadTask, isNull);
        final saved = (await ArchiveDao.selectArchives()).single;
        expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, paused.downloadPageUrl, null));
      }, _Loopback());
    });
  }

  test('an account change during a transfer check cannot refresh the former link as the new owner', () async {
    final real = await openReal(paused);
    requests.duringCheck = () => requests.favoriteSessionRevision.value++;
    info
      ..archiveStatus = ArchiveStatus.parsedDownloadUrl
      ..downloadTask = _GoneWorker(real.computePackingFileDownloadPath(paused));
    await real.downloadArchive(real.archives.single, resume: true);
    expect((requests.expired, requests.resolves, requests.unlocks), (1, 0, 0));
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect((await ArchiveDao.selectArchives()).single.archiveStatusCode, ArchiveStatus.needReUnlock.code);
  });

  test('an expired transfer retires its worker before refreshing the page without unlocking again', () async {
    final real = await openReal(paused);
    final worker = _GoneWorker(real.computePackingFileDownloadPath(paused));
    info
      ..archiveStatus = ArchiveStatus.parsedDownloadUrl
      ..downloadTask = worker;
    await real.downloadArchive(real.archives.single, resume: true);
    expect((worker.starts, requests.expired, requests.resolves, requests.unlocks), (1, 1, 3, 0));
    expect(info.downloadTask, isNull);
    expect(info.speedComputer.isActive(), isFalse);
    final saved = (await ArchiveDao.selectArchives()).single;
    expect((saved.archiveStatusCode, saved.downloadPageUrl, saved.downloadUrl), (ArchiveStatus.paused.code, paused.downloadPageUrl, null));
  });

  test('a stale root or rejected write cannot issue a cancellation, unlock or resume', () async {
    await start(locked);
    final confirm = service.prepareArchiveReUnlock(service.archives.single);
    final config = LocalConfigService(appDb);
    await config.write(configKey: ConfigEnum.downloadSetting, value: '{"downloadPath":"different"}');
    await confirm();
    await config.delete(configKey: ConfigEnum.downloadSetting);
    await appDb.customStatement('CREATE TRIGGER skip BEFORE UPDATE ON archive_downloaded_v2 BEGIN SELECT RAISE(IGNORE); END');
    await service.prepareArchiveReUnlock(service.archives.single)();
    expect(requests.calls, 0);
    expect(service.resumed, isEmpty);
    expect(info.downloadTask?.url, locked.downloadUrl);
    expect(await ArchiveDao.selectArchives(), [locked]);
  });

  test('a peer switching the locked transfer to bot prevents the old official cancellation', () async {
    await start(locked);
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    final change = ArchiveDownloadedCompanion(
      parseSource: Value(ArchiveParseSource.bot.code),
      downloadUrl: const Value(null),
      downloadPageUrl: const Value(null),
    );
    await peer.update(peer.archiveDownloaded).write(change);
    await service.cancelArchive(gid);
    expect(requests.calls, 0);
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    expect(info.downloadUrl, locked.downloadUrl);
    expect(await ArchiveDao.selectArchives(), [locked.copyWithCompanion(change)]);
  });

  test('failed official cancellation clears both URLs and allows another explicit attempt after restart', () async {
    await start(locked);
    requests.reject = true;
    await service.cancelArchive(gid);
    expect(requests.calls, greaterThan(0));
    expect((info.downloadPageUrl, info.downloadUrl, info.downloadTask), (null, null, null));
    final saved = (await ArchiveDao.selectArchives()).single;
    expect((saved.downloadPageUrl, saved.downloadUrl), (null, null));
    expect(saved.archiveStatusCode, info.archiveStatus.code);
    await Get.delete<ArchiveDownloadService>(force: true);
    await start();
    expect(info.archiveStatus, ArchiveStatus.needReUnlock);
    requests
      ..reject = false
      ..calls = 0;
    expect(await service.cancelArchive(gid), isTrue);
    expect(requests.calls, 1);
    expect(info.archiveStatus, ArchiveStatus.unlocking);
  });

  test('a manual resume of the original paused transfer still reaches its existing downloader', () async {
    await start(paused);
    service.expectResume = true;
    final worker = info.downloadTask;
    await service.resumeDownloadArchive(gid);
    expect(service.resumed, [gid]);
    expect(info.downloadTask, same(worker));
    expect(await ArchiveDao.selectArchives(), [paused.copyWith(archiveStatusCode: ArchiveStatus.parsedDownloadUrl.code)]);
  });

  testWidgets('multi-select keeps the refused partial selected and applies the change to the remaining task', (tester) async {
    final previousService = archiveDownloadService;
    addTearDown(() {
      archiveDownloadService = previousService;
      Get.reset();
    });
    final bot = paused.copyWith(parseSource: ArchiveParseSource.bot.code);
    await pumpOperation(tester, appDb.into(appDb.archiveDownloaded).insert(bot.copyWith(gid: gid + 1)));
    await pumpOperation(tester, start(bot));
    archiveDownloadService = service;
    final partial = File(info.downloadTask!.downloadPath)..writeAsStringSync('keep');
    final logic = ArchiveGridDownloadPageLogic();
    logic.state.inMultiSelectMode = true;
    logic.state.selectedGids.addAll([gid, gid + 1]);
    try {
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      final changing = logic.handleChangeParseSource();
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'.tr));
      await pumpOperation(tester, changing);
      await tester.pumpAndSettle();
      expect(logic.state.inMultiSelectMode, isTrue);
      expect(logic.state.selectedGids, {gid});
      expect(partial.readAsStringSync(), 'keep');
      expect(info.parseSource, ArchiveParseSource.bot.code);
      expect(service.archiveDownloadInfos[gid + 1]!.parseSource, ArchiveParseSource.official.code);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      closed = true;
      await pumpOperation(tester, appDb.close());
    }
  });
}

DioException _offline(int attempt) => DioException(
      requestOptions: RequestOptions(path: 'fixture:offline'),
      type: attempt > 3 ? DioExceptionType.cancel : DioExceptionType.connectionError,
    );

DioException _gone([String reason = 'expired']) {
  final request = RequestOptions(path: 'fixture:transfer');
  return DioException(requestOptions: request, response: Response<String>(requestOptions: request, statusCode: 410, data: reason));
}

class _RestartWaiting extends ArchiveDownloadService {
  late Future<void> restored;
  late _GoneWorker worker;

  @override
  Future<void> downloadArchive(ArchiveDownloadedData row, {bool resume = false, bool reParse = false}) {
    worker = _GoneWorker(computePackingFileDownloadPath(row));
    archiveDownloadInfos[row.gid]!.downloadTask = worker;
    return restored = super.downloadArchive(row, resume: resume, reParse: reParse);
  }
}

class _ResizingWorker implements JDownloadTask {
  _ResizingWorker(this.release);

  final Future<void> release;
  bool resizing = false;

  @override
  TaskStatus get status => TaskStatus.downloading;
  @override
  int isolateCount = 1;
  @override
  int get activeIsolateCount => isolateCount;
  @override
  int get currentBytes => 0;

  @override
  Future<void> changeIsolateCount(int count) async {
    resizing = true;
    await release;
    isolateCount = count;
    resizing = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StartingWorker extends _ResizingWorker {
  _StartingWorker(super.release) {
    isolateCount = 8;
  }

  @override
  TaskStatus get status => TaskStatus.none;
  @override
  int get activeIsolateCount => 1;
}

// Intercept only the new staging file. The actual JDownloader owns the
// worker, file handles, progress table, final copy and callback order.
class _HeldCopy implements File {
  _HeldCopy(this.file);

  final File file;
  final started = Completer<void>();
  final duplicate = Completer<void>();
  final release = Completer<void>();
  int attempts = 0;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    if (++attempts > 1) {
      duplicate.complete();
      throw const FileSystemException('duplicate final copy');
    }
    await file.create(recursive: recursive, exclusive: exclusive);
    started.complete();
    await release.future;
    return this;
  }

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) => file.openWrite(mode: mode, encoding: encoding);

  @override
  Future<File> rename(String newPath) => file.rename(newPath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Loopback extends HttpOverrides {}

class _GoneWorker implements JDownloadTask {
  _GoneWorker(this.savePath);
  @override
  final String savePath;
  int starts = 0;
  @override
  int get currentBytes => 0;
  @override
  int get isolateCount => 1;
  @override
  TaskStatus get status => starts == 0 ? TaskStatus.none : TaskStatus.failed;
  @override
  Future<void> start() async {
    if (++starts > 1) {
      throw StateError('Restarted the expired worker');
    }
    throw JDownloadException(JDownloadExceptionType.downloadFailed, error: _gone());
  }

  @override
  Future<void> pause() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OfflineBot extends ArchiveBotRequest {
  final reparse = <bool>[];
  void Function()? onResolve;
  String? resolved;

  @override
  Future<ArchiveBotResponse> requestResolve({
    required ArchiveBotType botType,
    required String apiAddress,
    required String apiKey,
    required int gid,
    required String token,
    bool reParse = true,
    CancelToken? cancelToken,
  }) async {
    reparse.add(reParse);
    onResolve?.call();
    if (resolved != null) {
      return ArchiveBotResponse(code: 0, message: '', data: {'archive_url': resolved});
    }
    throw _offline(reparse.length);
  }
}

class _CancelRequests extends EHRequest {
  @override
  String? archiveAccount;
  int calls = 0;
  int unlocks = 0;
  int resolves = 0;
  int expired = 0;
  String reason = 'expired';
  String expiredUrl = 'fixture:transfer';
  int preparing = 0;
  String? resolved;
  String? page;
  Future<void> Function()? duringUnlock;
  void Function()? duringResolve;
  void Function()? duringCheck;

  @override
  Future<T> get<T>({required String url, Map<String, dynamic>? queryParameters, CancelToken? cancelToken, Options? options, HtmlParser<T>? parser}) async {
    if (url == expiredUrl) {
      expired++;
      duringCheck?.call();
      throw _gone(reason);
    }
    resolves++;
    duringResolve?.call();
    if (resolved != null) {
      return resolved as T;
    }
    throw _offline(resolves);
  }

  bool reject = false;
  bool rejectUnlock = false;
  Future<void> Function()? beforeReply;

  @override
  Future<T> requestCancelArchive<T>({required String url, CancelToken? cancelToken, HtmlParser<T>? parser}) async {
    calls++;
    if (reject) {
      throw DioException(requestOptions: RequestOptions(path: 'fixture:rejected'));
    }
    await beforeReply?.call();
    return null as T;
  }

  @override
  Future<T> requestUnlockArchive<T>({required String url, required bool isOriginal, CancelToken? cancelToken, HtmlParser<T>? parser}) async {
    await duringUnlock?.call();
    if (!rejectUnlock && page != null) {
      unlocks++;
      return ArchiveUnlockResult(success: true, msg: '', url: unlocks <= preparing ? null : page) as T;
    }
    if (!rejectUnlock || ++unlocks > 3) {
      fail('Unexpected unlock attempt');
    }
    throw DioException(requestOptions: RequestOptions(path: 'fixture:offline'));
  }
}

class _OfflineArchives extends ArchiveDownloadService {
  bool expectResume = false;
  final resumed = <int>[];

  @override
  Future<void> downloadArchive(ArchiveDownloadedData archive, {bool resume = false, bool reParse = false}) async {
    if (!expectResume) {
      fail('A source change must not start the download pipeline');
    }
    resumed.add(archive.gid);
  }
}

class _SilentLog extends LogService {
  @override
  void download(Object msg) {}
  @override
  void warning(Object msg, [Object? error, bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
