import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_navigation/get_navigation.dart';
import 'package:get/get_rx/get_rx.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:jhentai/src/database/dao/download_tag_dao.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:retry/retry.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../model/archive_bot_response/archive_bot_response.dart';
import '../network/archive_bot_request.dart';
import '../network/ranklist_request_gate.dart' show SiteRequestCooldown;
import '../setting/advanced_setting.dart';
import '../utils/version_util.dart';
import '../widget/update_dialog.dart';
import 'archive_download_service.dart';
import 'gallery_download/gallery_download_service.dart';
import 'jh_service.dart';
import 'local_config_service.dart';
import 'log.dart';

ScheduleService scheduleService = ScheduleService();

class ScheduleService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    Timer(const Duration(seconds: 3), _checkUpdate);
    Timer(const Duration(seconds: 10), refreshDownloadTags);
    Timer(const Duration(seconds: 5), clearOutdatedImageCache);
    Timer(const Duration(seconds: 1), _clearOutdatedGalleryImageHashCache);

    Timer(const Duration(seconds: 5), checkEHEvent);
    Timer.periodic(const Duration(minutes: 5), (_) => checkEHEvent());

    if (archiveBotSetting.botType.value.supportsCheckIn) {
      Timer(const Duration(seconds: 5), checkInArchiveBot);
      Timer.periodic(const Duration(minutes: 5), (_) => checkInArchiveBot());
    }
  }

  Future<void> _checkUpdate() async {
    if (advancedSetting.enableCheckUpdate.isFalse) {
      return;
    }

    String url = 'https://api.github.com/repos/jiangtian616/JHenTai/releases';
    String latestVersion;

    try {
      latestVersion = (await retry(
        () => ehRequest.get(url: url, parser: EHSpiderParser.githubReleasePage2LatestVersion),
        maxAttempts: 3,
      ))
          .trim()
          .split('+')[0];
    } on Exception catch (_) {
      log.info('check update failed');
      return;
    }

    String? dismissVersion = await localConfigService.read(configKey: ConfigEnum.dismissVersion);
    if (dismissVersion == latestVersion) {
      return;
    }

    PackageInfo packageInfo = await PackageInfo.fromPlatform();
    String currentVersion = 'v${packageInfo.version}'.trim();
    log.info('Latest version:[$latestVersion], current version: [$currentVersion], current build: [${packageInfo.buildNumber}]');

    if (compareVersion(currentVersion, latestVersion) >= 0) {
      return;
    }

    SchedulerBinding.instance.addPostFrameCallback((_) {
      Get.dialog(UpdateDialog(currentVersion: currentVersion, latestVersion: latestVersion));
    });
  }

  Future<void>? _tagRefresh;

  Future<void> refreshDownloadTags() => _tagRefresh ??= _refreshDownloadTags().whenComplete(() => _tagRefresh = null);

  Future<void> _refreshDownloadTags() async {
    final db = appDb;
    final client = ehRequest;
    if (client.activeGalleryMetadataCooldownUntil != null) {
      return;
    }
    final account = client.ranklistAccountRevision.value;
    bool current() => identical(db, appDb) && identical(client, ehRequest) && account == client.ranklistAccountRevision.value;

    // Archive rows have no persistent task ID. Also check the live task in
    // case a deleted archive was restored with its original insertion time.
    final archives = archiveDownloadService;
    final archiveTasks = Map.of(archives.archiveDownloadInfos);
    bool sameArchive(int gid) => identical(archives, archiveDownloadService) && identical(archiveTasks[gid], archives.archiveDownloadInfos[gid]);
    Map<int, int> indexArchives() => {for (final (index, row) in archives.archives.indexed) row.gid: index};
    late var indices = indexArchives();

    void publish(DownloadTagTarget row, String tags, String refreshedAt) {
      final gid = row.key.gid;
      if (row.taskId != null) {
        final gallery = galleryDownloadService.galleryDownloadInfos[gid];
        if (gallery != null && gallery.taskId == row.taskId && gallery.token == row.key.token && gallery.galleryUrl == row.url) {
          gallery.tags = tags;
          gallery.tagRefreshTime = refreshedAt;
        }
      } else if (sameArchive(gid) && archiveTasks.containsKey(gid)) {
        // Rebuild only if the list was reordered while a request was in flight.
        final index = indices[gid];
        if (index == null || index >= archives.archives.length || archives.archives[index].gid != gid) {
          indices = indexArchives();
        }
        if (indices[gid] case final i?) {
          final archive = archives.archives[i];
          if (archive.token == row.key.token && archive.galleryUrl == row.url && archive.insertTime == row.insertTime && archive.isOriginal == row.original) {
            archives.applyRefreshedTags(i, tags, refreshedAt);
          }
        }
      }
    }

    final Map<DownloadTagKey, List<DownloadTagTarget>> targets;
    try {
      targets = await DownloadTagDao.snapshot(db);
    } catch (error) {
      log.warning('Could not read downloads for tag refresh', error);
      return;
    }

    for (final batch in _tagBatches(targets.keys)) {
      if (!current()) {
        return;
      }
      final tags = <int, String>{};
      try {
        // Both EH and EX downloads use the same anonymous EH gdata endpoint.
        final metadata = await client.requestGalleryMetadatas(list: batch, parser: EHSpiderParser.galleryMetadataJson2GalleryMetadatasByGid);
        for (final key in batch) {
          final item = metadata[key.gid];
          if (item != null && item.galleryUrl.isEH && item.galleryUrl.gid == key.gid && item.galleryUrl.token == key.token) {
            tags[key.gid] = tagMap2TagString(item.tags);
          }
        }
      } on SiteRequestCooldown {
        return;
      } catch (error) {
        log.warning('Could not fetch download tags', error);
        continue;
      }

      final refreshedAt = DateTime.now().toString();
      final rows = batch.where((key) => tags.containsKey(key.gid)).expand((key) => targets[key]!);
      for (final group in rows.groupListsBy((row) => row.taskId == null).values) {
        if (!current()) {
          return;
        }
        group.removeWhere((row) => row.taskId == null && !sameArchive(row.key.gid));
        if (group.isEmpty) {
          continue;
        }
        try {
          final saved = await DownloadTagDao.update(db, group, tags, refreshedAt);
          for (final row in group) {
            final gid = row.key.gid;
            if (saved.contains(gid)) {
              publish(row, tags[gid]!, refreshedAt);
            }
          }
        } catch (error) {
          log.warning('Could not update download tags', error);
        }
      }
    }
  }

  /// The parser rejects duplicate GIDs. Keep conflicting tokens in separate
  /// requests so each response can only be used for the requested identity.
  Iterable<List<DownloadTagKey>> _tagBatches(Iterable<DownloadTagKey> keys) sync* {
    var batch = <DownloadTagKey>[];
    final gids = <int>{};
    for (final key in keys) {
      if (batch.length == EHRequest.galleryMetadataRequestLimit || gids.contains(key.gid)) {
        yield batch;
        batch = [];
        gids.clear();
      }
      gids.add(key.gid);
      batch.add(key);
    }
    if (batch.isNotEmpty) {
      yield batch;
    }
  }

  Future<int> clearOutdatedImageCache() async {
    var removed = 0;
    var failures = 0;
    try {
      final temporary = normalize((await getTemporaryDirectory()).path);
      final cache = Directory(join(temporary, cacheImageFolderName));
      Future<bool> validDirectory() async =>
          await FileSystemEntity.type(temporary, followLinks: false) == FileSystemEntityType.directory &&
          await FileSystemEntity.type(cache.path, followLinks: false) == FileSystemEntityType.directory;
      if (!isAbsolute(temporary) || !await validDirectory()) {
        return 0;
      }

      final cutoff = DateTime.now().subtract(networkSetting.cacheImageExpireDuration.value);
      Future<void> removeIfExpired(File file) async {
        try {
          final before = await file.stat();
          if (before.type != FileSystemEntityType.file || !before.accessed.isBefore(cutoff)) {
            return;
          }
          // Recheck the file and both directories before deleting: readers
          // publish replacements by rename and the cache can disappear.
          final current = await file.stat();
          if (current.type != FileSystemEntityType.file ||
              current.accessed != before.accessed ||
              current.modified != before.modified ||
              current.changed != before.changed ||
              current.size != before.size ||
              await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file ||
              !await validDirectory()) {
            return;
          }
          await file.delete();
          removed++;
        } on FileSystemException {
          failures++;
        }
      }

      final batch = <File>[];
      final entries = cache.list(followLinks: false).handleError((Object _) => failures++, test: (error) => error is FileSystemException);
      await for (final entry in entries) {
        if (entry is File && dirname(entry.path) == cache.path) {
          batch.add(entry);
          if (batch.length == 4) {
            await Future.wait(batch.map(removeIfExpired));
            batch.clear();
          }
        }
      }
      await Future.wait(batch.map(removeIfExpired));
    } on Exception {
      failures++;
    }
    if (failures > 0) {
      log.warning('Image cache cleanup encountered $failures errors');
    }
    log.info('Cleared outdated image cache, count: $removed');
    return removed;
  }

  Future<void> _clearOutdatedGalleryImageHashCache() async {
    DateTime thresholdTime = DateTime.now().subtract(const Duration(days: 3));
    String thresholdTimeStr = thresholdTime.toString();

    return appDb.managers.localConfig
        .filter((config) => config.configKey.equals(ConfigEnum.galleryImageHash.key) & config.utime.column.isSmallerThanValue(thresholdTimeStr))
        .delete()
        .then((value) => value > 0);
  }

  Future<void> checkEHEvent() async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    if (preferenceSetting.showHVInfo.isFalse && preferenceSetting.showDawnInfo.isFalse) {
      return;
    }

    ({String? dawnInfo, String? hvUrl}) eventInfo;
    try {
      eventInfo = await retry(
        () => ehRequest.requestNews(EHSpiderParser.newsPage2Event),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } catch (e) {
      log.warning('ScheduleService checkDawn failed', e);
      return;
    }

    if (preferenceSetting.showDawnInfo.isTrue && eventInfo.dawnInfo != null) {
      log.info('Check dawn success: ${eventInfo.dawnInfo}');
      snack(
        'dawnOfaNewDay'.tr,
        eventInfo.dawnInfo!,
        isShort: false,
      );
    }

    if (preferenceSetting.showHVInfo.isTrue && eventInfo.hvUrl != null) {
      log.info('Site event received');
      snack(
        'encounterMonster'.tr,
        'encounterMonsterHint'.tr,
        onPressed: () => launchUrlString(eventInfo.hvUrl!, mode: LaunchMode.externalApplication),
        isShort: false,
      );
    }
  }

  Future<void> checkInArchiveBot() async {
    if (!archiveBotSetting.isReady) {
      return;
    }
    if (!archiveBotSetting.botType.value.supportsCheckIn) {
      return;
    }

    try {
      ArchiveBotResponse response = await archiveBotRequest.requestCheckIn(
        botType: archiveBotSetting.botType.value,
        apiAddress: archiveBotSetting.apiAddress.value!,
        apiKey: archiveBotSetting.apiKey.value!,
      );
      log.debug('Automatic check-in succeeded: ${response.isSuccess}');
      if (response.isSuccess) {
        final checkInVO = archiveBotSetting.botType.value.parseCheckIn(response.data);
        snack('checkInSuccess'.tr, 'checkInSuccessHint'.trArgs([checkInVO.getGP.toString(), checkInVO.currentGP.toString()]));
      }
    } on DioException catch (e) {
      log.error('Failed to auto checkin', e.type, e.stackTrace);
    } catch (e) {
      log.error('Failed to auto checkin', e.runtimeType, StackTrace.current);
    }
  }
}
