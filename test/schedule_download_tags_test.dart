import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/download_search/download_search_logic.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/schedule_service.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';

const _otherToken = '9876543210';
const _oldTags = 'artist:before';
const _newTags = 'language:english';
const _wait = Duration(seconds: 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GallerySelectionFixture fixture;
  late ScheduleService schedule;

  setUp(() async {
    final oldGalleries = galleryDownloadService;
    final oldArchives = archiveDownloadService;
    fixture = await GallerySelectionFixture.create();
    galleryDownloadService = fixture.service;
    archiveDownloadService = ArchiveDownloadService();
    schedule = ScheduleService();
    addTearDown(() async {
      if (Get.isRegistered<ArchiveDownloadService>()) {
        await Get.delete<ArchiveDownloadService>(force: true);
      }
      galleryDownloadService = oldGalleries;
      archiveDownloadService = oldArchives;
      await fixture.close();
    });
  });

  void respond(void Function(GallerySelectionLookup) handle) {
    final subscription = fixture.network.lookups.stream.listen(handle);
    addTearDown(subscription.cancel);
  }

  Future<void> seed(int count) => appDb.batch((batch) {
        for (var gid = count; gid > 0; gid--) {
          // Initial ties, then distinct times. Each archive is due later than
          // its gallery, including overlaps across a batch boundary.
          final time = gid <= 3 ? null : DateTime(2020, 1, 1, 0, gid).toString();
          batch.insert(appDb.galleryDownloaded, _gallery(gid).copyWith(tagRefreshTime: Value(time)));
          batch.insert(appDb.archiveDownloaded, _archive(gid).copyWith(tagRefreshTime: const Value('2021-01-01')));
        }
      });

  for (final count in [0, 25, 26, 50, 51]) {
    test('refresh snapshots $count gallery and archive pairs once in oldest-first batches', () async {
      await seed(count);
      final batches = <List<int>>[];
      respond((request) {
        batches.add([for (final key in request.list) key.gid]);
        request.response.complete([for (final key in request.list.reversed) selectionMetadata(key.gid)]);
      });
      await schedule.refreshDownloadTags().timeout(_wait);

      expect(batches.expand((batch) => batch), [for (var gid = 1; gid <= count; gid++) gid]);
      expect(batches.map((batch) => batch.length), [for (var i = 0; i < count; i += 25) (count - i).clamp(1, 25)]);
      final galleries = {for (final row in await GalleryDao.selectGalleries()) row.gid: row};
      final archives = await ArchiveDao.selectArchives();
      expect(galleries, hasLength(count));
      expect(archives, hasLength(count));
      for (final archive in archives) {
        final gallery = galleries[archive.gid]!;
        expect(DateTime.parse(gallery.tagRefreshTime!).year, greaterThan(2021));
        final stamp = Value(gallery.tagRefreshTime);
        expect(gallery, _gallery(gallery.gid).copyWith(tags: _newTags, tagRefreshTime: stamp));
        expect(archive, _archive(archive.gid).copyWith(tags: _newTags, tagRefreshTime: stamp));
      }
    });
  }

  test('same-site overlaps use the earliest refresh time across both queues, breaking ties by GID', () async {
    final shared = _gallery(9).copyWith(tagRefreshTime: const Value('2022-01-01'));
    await appDb.batch((batch) {
      batch.insert(appDb.galleryDownloaded, shared);
      batch.insert(appDb.galleryDownloaded, _gallery(1).copyWith(tagRefreshTime: const Value('2021-01-01')));
      batch.insert(appDb.galleryDownloaded, _gallery(4).copyWith(tagRefreshTime: const Value('2020-01-01')));
      batch.insert(appDb.archiveDownloaded, _archive(2).copyWith(tagRefreshTime: const Value('2020-01-01')));
      batch.insert(appDb.archiveDownloaded, _archive(9).copyWith(galleryUrl: shared.galleryUrl));
    });
    final ids = <int>[];
    respond((request) {
      ids.addAll(request.list.map((key) => key.gid));
      request.response.complete([for (final key in request.list.reversed) selectionMetadata(key.gid)]);
    });
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(fixture.network.requestCount, 1);
    expect(ids, [9, 2, 4, 1]);
    expect((await GalleryDao.selectGallery(9))!.tags, _newTags);
    expect((await ArchiveDao.selectArchivesByGid([9]))[9]!.tags, _newTags);
  });

  test('a failed batch can be retried next round and malformed, ambiguous and unsolicited rows stay isolated', () async {
    await seed(51);
    var calls = 0;
    respond((request) {
      if (++calls == 1) {
        request.response.completeError(const SocketException('offline'));
      } else if (calls == 2) {
        request.response.complete([
          selectionMetadata(30),
          selectionMetadata(29),
          selectionMetadata(29),
          selectionMetadata(28, token: _otherToken),
          selectionMetadata(27)..remove('tags'),
          {'gid': 26, 'error': 'unavailable'},
          selectionMetadata(1),
          selectionMetadata(51),
        ]);
      } else {
        request.response.complete([]);
      }
    });
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(calls, 3);
    expect((await GalleryDao.selectGalleries()).where((r) => r.tags == _newTags).map((r) => r.gid), [30]);
    expect((await ArchiveDao.selectArchives()).where((r) => r.tags == _newTags).map((r) => r.gid), [30]);
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(calls, 6);
  });

  test('one GID with different tokens cannot cross-update queues', () async {
    await appDb.into(appDb.galleryDownloaded).insert(_gallery(8));
    await appDb.into(appDb.archiveDownloaded).insert(_archive(8, token: _otherToken));
    await appDb.into(appDb.archiveDownloaded).insert(_archive(9).copyWith(token: _otherToken));
    final requests = <String>[];
    respond((request) {
      final token = request.list.single.token;
      requests.add(token);
      request.response.complete([selectionMetadata(8, token: token)..['tags'] = ['artist:$token']]);
    });
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(requests, unorderedEquals([galleryToken, _otherToken]));
    expect((await GalleryDao.selectGallery(8))!.tags, 'artist:$galleryToken');
    final archives = await ArchiveDao.selectArchivesByGid([8, 9]);
    expect(archives[8]!.tags, 'artist:$_otherToken');
    expect(archives[9]!.tags, _oldTags);
  });

  test('late responses respect deletion, replacement, newer details and concurrent progress', () async {
    await seed(7);
    final waiting = fixture.network.lookups.stream.first;
    final refresh = schedule.refreshDownloadTags();
    final request = await waiting.timeout(_wait);
    expect(schedule.refreshDownloadTags(), same(refresh));

    await GalleryDao.deleteGallery(1);
    await appDb.into(appDb.galleryDownloaded).insert(_gallery(1));
    await ArchiveDao.deleteArchive(1);
    final replacement = _archive(1).copyWith(insertTime: '2026-07-01', tagRefreshTime: const Value('2021-01-01'));
    await appDb.into(appDb.archiveDownloaded).insert(replacement);
    await GalleryDao.deleteGallery(2);
    await ArchiveDao.deleteArchive(2);
    await GalleryDao.updateGalleryTags(3, 'artist:detail');
    await ArchiveDao.updateArchiveTags(3, 'artist:detail');
    await GalleryDao.updateGallery(const GalleryDownloadedCompanion(gid: Value(4), token: Value(_otherToken)));
    await ArchiveDao.updateArchive(const ArchiveDownloadedCompanion(gid: Value(4), isOriginal: Value(true)));
    await GalleryDao.updateGallery(GalleryDownloadedCompanion(gid: const Value(5), downloadStatusIndex: Value(DownloadStatus.downloaded.index)));
    await ArchiveDao.updateArchive(const ArchiveDownloadedCompanion(gid: Value(5), sortOrder: Value(123), groupName: Value('moved')));
    await ArchiveDao.updateArchive(ArchiveDownloadedCompanion(gid: const Value(6), galleryUrl: Value(_gallery(6).galleryUrl)));
    await appDb.into(appDb.galleryDownloaded).insert(_gallery(8));
    await appDb.into(appDb.archiveDownloaded).insert(_archive(8));
    request.response.complete([for (var gid = 1; gid <= 8; gid++) selectionMetadata(gid)]);
    await refresh.timeout(_wait);

    expect(fixture.network.requestCount, 1);
    final galleries = {for (final row in await GalleryDao.selectGalleries()) row.gid: row};
    final archives = await ArchiveDao.selectArchivesByGid(List.generate(8, (i) => i + 1));
    expect(galleries[1], _gallery(1));
    expect(archives[1], replacement);
    expect(galleries[2], isNull);
    expect(archives[2], isNull);
    expect(galleries[3]!.tags, 'artist:detail');
    expect(archives[3]!.tags, 'artist:detail');
    expect(galleries[4]!.tags, _oldTags);
    expect(archives[4]!.tags, _oldTags);
    expect(galleries[5]!.downloadStatusIndex, DownloadStatus.downloaded.index);
    expect((archives[5]!.sortOrder, archives[5]!.groupName), (123, 'moved'));
    expect(galleries[5]!.tags, _newTags);
    expect(archives[5]!.tags, _newTags);
    expect(archives[6]!.tags, _oldTags);
    expect(galleries[6]!.tags, _newTags);
    expect(archives[7]!.tags, _newTags);
    expect(galleries[8], _gallery(8));
    expect(archives[8], _archive(8));
  });

  test('restoring even the same saved archive while waiting gives it a new live task', () async {
    final archive = _archive(1);
    await appDb.into(appDb.archiveDownloaded).insert(archive);
    await archiveDownloadService.doInitBean();
    final waiting = fixture.network.lookups.stream.first;
    final refresh = schedule.refreshDownloadTags();
    final request = await waiting.timeout(_wait);
    await Get.delete<ArchiveDownloadService>(force: true);
    await ArchiveDao.deleteArchive(1);
    await appDb.into(appDb.archiveDownloaded).insert(archive);
    archiveDownloadService = ArchiveDownloadService();
    await archiveDownloadService.doInitBean();
    request.response.complete([selectionMetadata(1)]);
    await refresh.timeout(_wait);
    expect((await ArchiveDao.selectArchives()).single, archive);
    expect(archiveDownloadService.archives.single, archive);
  });

  test('an account change discards the pending reply and stops subsequent requests', () async {
    await seed(26);
    respond((request) {
      ehRequest.ranklistAccountRevision.value++;
      request.response.complete([selectionMetadata(1)]);
    });
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(fixture.network.requestCount, 1);
    expect((await GalleryDao.selectGallery(1))!.tags, _oldTags);
    expect((await ArchiveDao.selectArchivesByGid([1]))[1]!.tags, _oldTags);
  });

  test('new searches see only committed tags while live download and archive progress survive', () async {
    await fixture.enqueue([selectionGallery(1, pages: 2), selectionGallery(2, pages: 2)]);
    for (final gid in [1, 2]) {
      await appDb.into(appDb.archiveDownloaded).insert(_archive(gid));
    }
    await archiveDownloadService.doInitBean();
    final gallery = galleryDownloadService.galleryDownloadInfos[1]!;
    final progress = gallery.downloadProgress;
    final info = archiveDownloadService.archiveDownloadInfos[1]!;
    final search = Get.put(DownloadSearchLogic());
    await search.search(_newTags);
    expect(search.state.galleries, isEmpty);
    expect(search.state.archives, isEmpty);

    await appDb.customStatement('''
      CREATE TRIGGER reject_tags BEFORE UPDATE OF tags ON archive_downloaded_v2
      BEGIN SELECT RAISE(ABORT, 'failed archive write'); END
    ''');
    respond((request) => request.response.complete([for (final key in request.list) selectionMetadata(key.gid)]));
    await schedule.refreshDownloadTags().timeout(_wait);
    expect(archiveDownloadService.archives.map((a) => a.tags), everyElement(_oldTags));
    expect(gallery.tags, _newTags);
    expect(gallery.tagRefreshTime, (await GalleryDao.selectGallery(1))!.tagRefreshTime);
    await appDb.customStatement('DROP TRIGGER reject_tags');
    await schedule.refreshDownloadTags().timeout(_wait);
    await search.search(_newTags);
    expect(search.state.galleries.map((g) => g.gid), unorderedEquals([1, 2]));
    expect(search.state.archives.map((a) => a.gid), unorderedEquals([1, 2]));
    expect(galleryDownloadService.galleryDownloadInfos[1], same(gallery));
    expect(gallery.downloadProgress, same(progress));
    expect(archiveDownloadService.archiveDownloadInfos[1], same(info));
    final saved = await ArchiveDao.selectArchivesByGid([1, 2]);
    for (final row in archiveDownloadService.archives) {
      expect(row, saved[row.gid]);
    }
  });

  test('the real anonymous metadata gate paces batches and stops on a persisted cool-down', () async {
    await seed(51);
    final clock = Stopwatch()..start();
    final arrivals = <Duration>[];
    await fixture.withLoopback((request, list) async {
      arrivals.add(clock.elapsed);
      if (arrivals.length == 1) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'gmetadata': [for (final item in list) selectionMetadata(item.first as int)]}));
      } else {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(HttpHeaders.retryAfterHeader, '60');
      }
    }, () async {
      await schedule.refreshDownloadTags().timeout(_wait);
      expect(ehRequest.activeGalleryMetadataCooldownUntil, isNotNull);
      ehRequest = EHRequest();
      await ehRequest.doInitBean();
      await schedule.refreshDownloadTags().timeout(_wait);
    });
    expect(arrivals, hasLength(2));
    expect(arrivals.last - arrivals.first, greaterThanOrEqualTo(const Duration(seconds: 1)));
    expect((await GalleryDao.selectGalleries()).where((row) => row.tags == _newTags), hasLength(25));
    expect((await ArchiveDao.selectArchives()).where((row) => row.tags == _newTags), hasLength(25));
  });
}

GalleryDownloadedData _gallery(int gid) => GalleryDownloadedData(
      gid: gid,
      token: galleryToken,
      title: 'Gallery $gid',
      category: 'Non-H',
      pageCount: 2,
      galleryUrl: GalleryUrl(isEH: true, gid: gid, token: galleryToken).url,
      publishTime: gallerySelectionPublishTime,
      downloadStatusIndex: DownloadStatus.paused.index,
      insertTime: gallerySelectionPublishTime,
      downloadOriginalImage: false,
      priority: 4,
      sortOrder: gid,
      groupName: 'Default',
      tags: _oldTags,
    );

ArchiveDownloadedData _archive(int gid, {String token = galleryToken}) => ArchiveDownloadedData(
      gid: gid,
      token: token,
      title: 'Archive $gid',
      category: 'Non-H',
      pageCount: 2,
      galleryUrl: GalleryUrl(isEH: false, gid: gid, token: token).url,
      coverUrl: 'https://example.invalid/cover.png',
      size: 100,
      publishTime: gallerySelectionPublishTime,
      archiveStatusCode: ArchiveStatus.completed.code,
      archivePageUrl: 'https://example.invalid/archive',
      isOriginal: false,
      insertTime: gallerySelectionPublishTime,
      sortOrder: gid,
      groupName: 'Default',
      tags: _oldTags,
      parseSource: 0,
    );
