import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:executor/executor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart';

const _published = '2026-01-01 10:00';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late GalleryDownloadService service;
  late _OfflineDetails network;
  late _RecordingExecutor executor;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jhentai-gallery-queue-');
    final previousDb = appDb;
    final previousPath = pathService;
    final previousSettings = downloadSetting;
    final previousRequest = ehRequest;
    final previousLog = log;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    log = _SilentLog();
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = join(root.path, 'download')
      ..downloadPath = join(root.path, 'download').obs;
    downloadSetting.defaultGalleryGroup.value = 'Card default';
    downloadSetting.downloadOriginalImageByDefault.value = true;
    service = GalleryDownloadService();
    network = _OfflineDetails();
    ehRequest = network;
    await service.doInitBean();
    executor = _RecordingExecutor();
    service.executor = executor;
    addTearDown(() async {
      for (final entry in service.galleries) {
        await service.pauseDownloadGallery(entry);
        entry.speedComputer.dispose();
      }
      await service.shutdown();
      await network.lookups.close();
      await appDb.close();
      Get.reset();
      log = previousLog;
      appDb = previousDb;
      pathService = previousPath;
      downloadSetting = previousSettings;
      ehRequest = previousRequest;
      await root.delete(recursive: true);
    });
  });

  test('complete card queues before background metadata can finish and uses configured defaults', () async {
    final card = _gallery(101, pages: 3);
    final background = Completer<GalleryDetail>();
    network.background = background.future;
    try {
      final first = service.enqueueGalleryWithDefaults(card);
      final second = service.enqueueGalleryWithDefaults(card);
      expect(await first, GalleryEnqueueResult.queued);
      expect(await second, GalleryEnqueueResult.alreadyExists);
      expect(background.isCompleted, isFalse);
      expect(network.requestedUrls, isEmpty);

      final row = (await GalleryDao.selectGalleries()).single;
      expect(row.gid, card.gid);
      expect(row.pageCount, 3);
      expect(row.groupName, 'Card default');
      expect(row.downloadOriginalImage, isTrue);
      expect(row.downloadStatusIndex, DownloadStatus.downloading.index);
      expect(executor.submitted, 1);
    } finally {
      background.completeError(StateError('No background metadata in this test'));
    }
  });

  test('missing required fields fetch this gallery once for two concurrent actions', () async {
    final card = _gallery(102, pages: 0, title: '', category: '', published: '');
    final nextLookup = network.lookups.stream.first;
    final first = service.enqueueGalleryWithDefaults(card);
    final second = service.enqueueGalleryWithDefaults(card);
    final lookup = await nextLookup;
    expect(lookup.url, card.galleryUrl.url);
    lookup.result.complete(_detail(card, pages: 6));

    expect(await first, GalleryEnqueueResult.queued);
    expect(await second, GalleryEnqueueResult.alreadyExists);
    expect(network.requestedUrls, [card.galleryUrl.url]);
    expect(network.backgroundCount, 0);
    expect(executor.submitted, 1);
    final row = (await GalleryDao.selectGalleries()).single;
    expect(row.pageCount, 6);
    expect(row.title, 'Details title');
    expect(row.category, 'Manga');
    expect(row.publishTime, _published);
    await _expectComicInfo(row);
  });

  test('metadata failure is retryable and does not create a task or group', () async {
    final card = _gallery(104);
    var nextLookup = network.lookups.stream.first;
    final networkFailure = service.enqueueGalleryWithDefaults(card);
    final sameFailure = service.enqueueGalleryWithDefaults(card);
    (await nextLookup).result.completeError(StateError('Synthetic failed lookup'));
    expect(await networkFailure, GalleryEnqueueResult.failed);
    expect(await sameFailure, GalleryEnqueueResult.failed);
    expect(await GalleryDao.selectGalleries(), isEmpty);
    expect(await GalleryGroupDao.selectGalleryGroups(), isEmpty);

    nextLookup = network.lookups.stream.first;
    final mismatch = service.enqueueGalleryWithDefaults(card);
    (await nextLookup).result.complete(_detail(_gallery(999), pages: 5));
    expect(await mismatch, GalleryEnqueueResult.failed);
    expect(await GalleryDao.selectGalleries(), isEmpty);

    nextLookup = network.lookups.stream.first;
    final success = service.enqueueGalleryWithDefaults(card);
    (await nextLookup).result.complete(_detail(card, pages: 5));
    expect(await success, GalleryEnqueueResult.queued);
    expect(executor.submitted, 1);
    await _expectComicInfo((await GalleryDao.selectGalleries()).single);
  });

  test('deletion cancels a pending card lookup before its response and a fresh click can queue', () async {
    final card = _gallery(401);
    final firstLookup = network.lookups.stream.first;
    final stale = service.enqueueGalleryWithDefaults(card);
    final staleLookup = await firstLookup;
    await service.downloadGallery(_request(card));
    await service.deleteGalleryByGid(card.gid);
    expect(await stale.timeout(const Duration(seconds: 3)), GalleryEnqueueResult.cancelled);
    expect(await GalleryDao.selectGalleries(), isEmpty);

    final secondLookup = network.lookups.stream.first;
    final fresh = service.enqueueGalleryWithDefaults(card);
    final freshLookup = await secondLookup;
    staleLookup.result.complete(_detail(card, pages: 99));
    final duplicate = service.enqueueGalleryWithDefaults(card);
    freshLookup.result.complete(_detail(card, pages: 6));
    expect(await fresh, GalleryEnqueueResult.queued);
    expect(await duplicate, GalleryEnqueueResult.alreadyExists);
    final row = (await GalleryDao.selectGalleries()).single;
    expect(row.pageCount, 6);
    expect(executor.submitted, 2);
    expect(network.requestedUrls, [card.galleryUrl.url, card.galleryUrl.url]);
    await _expectComicInfo(row);
  });

  test('a DB-only existing gallery is reported before lookup and left intact', () async {
    final card = _gallery(105);
    final old = GalleryDownloadedData(
      gid: card.gid,
      token: card.token,
      title: 'Existing task',
      category: card.category,
      galleryUrl: card.galleryUrl.url,
      pageCount: 4,
      publishTime: card.publishTime,
      downloadStatusIndex: DownloadStatus.paused.index,
      insertTime: '2026-01-01 11:00:00.000',
      downloadOriginalImage: false,
      priority: 5,
      sortOrder: 3,
      groupName: 'Existing group',
      tags: '',
    );
    expect(await GalleryDao.insertGalleryIfAbsent(old), isTrue);

    expect(await service.enqueueGalleryWithDefaults(card), GalleryEnqueueResult.alreadyExists);
    expect(await service.enqueueGalleryWithDefaults(_gallery(card.gid, pages: 6)), GalleryEnqueueResult.alreadyExists);
    expect((await GalleryDao.selectGalleries()).single, old);
    expect(network.requestedUrls, isEmpty);
    expect(executor.submitted, 0);
  });

  test('invalid download directory rolls back the row and group, then allows retry', () async {
    final card = _gallery(106, pages: 3);
    final badPath = await File(join(root.path, 'file-not-directory')).create();
    downloadSetting.downloadPath.value = badPath.path;
    expect(await service.enqueueGalleryWithDefaults(card), GalleryEnqueueResult.failed);
    expect(await GalleryDao.selectGalleries(), isEmpty);
    expect(await GalleryGroupDao.selectGalleryGroups(), isEmpty);
    expect(service.containGallery(card.gid), isFalse);
    expect(executor.submitted, 0);

    downloadSetting.downloadPath.value = downloadSetting.defaultDownloadPath;
    downloadSetting.defaultGalleryGroup.value = null;
    downloadSetting.downloadOriginalImageByDefault.value = false;
    expect(await service.enqueueGalleryWithDefaults(card), GalleryEnqueueResult.queued);
    final row = (await GalleryDao.selectGalleries()).single;
    expect(row.groupName, 'default'.tr);
    expect(row.downloadOriginalImage, isFalse);
    expect(executor.submitted, 1);
  });
}

Gallery _gallery(int gid, {int? pages, String title = 'Card title', String category = 'Manga', String published = _published}) {
  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
    title: title,
    category: category,
    cover: GalleryImage(url: 'https://example.invalid/cover'),
    pageCount: pages,
    rating: 4,
    hasRated: false,
    publishTime: published,
    isExpunged: false,
    tags: LinkedHashMap(),
  );
}

GalleryDetail _detail(Gallery gallery, {required int pages}) {
  return GalleryDetail(
    galleryUrl: gallery.galleryUrl,
    rawTitle: 'Details title',
    category: 'Manga',
    cover: gallery.cover,
    pageCount: pages,
    rating: 4,
    realRating: 4,
    hasRated: false,
    ratingCount: 0,
    favoriteCount: 0,
    language: 'english',
    uploader: 'Test uploader',
    publishTime: _published,
    isExpunged: false,
    tags: LinkedHashMap(),
    size: '',
    torrentCount: '0',
    torrentPageUrl: '',
    archivePageUrl: '',
    comments: [],
    thumbnails: [],
    thumbnailsPageCount: 1,
  );
}

GalleryDownloadRequest _request(Gallery gallery) {
  return GalleryDownloadRequest(
    gid: gallery.gid,
    token: gallery.token,
    title: 'Details request',
    category: gallery.category,
    pageCount: 4,
    galleryUrl: gallery.galleryUrl.url,
    publishTime: gallery.publishTime,
    downloadOriginalImage: false,
    group: 'Chosen in details',
    tags: '',
  );
}

Future<void> _expectComicInfo(GalleryDownloadedData row) async {
  final file = File(join(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row), 'ComicInfo.xml'));
  for (int attempt = 0; attempt < 30; attempt++) {
    if (await file.exists() && (await file.readAsString()).contains('Details title')) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('The downloaded details should also populate ComicInfo.xml');
}

class _OfflineDetails extends EHRequest {
  final lookups = StreamController<({String url, Completer<GalleryDetail> result})>.broadcast();
  final List<String> requestedUrls = [];
  Future<GalleryDetail>? background;
  int backgroundCount = 0;

  @override
  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    final GalleryDetail detail;
    if (useCacheIfAvailable) {
      backgroundCount++;
      final response = background;
      if (response == null) {
        throw StateError('Background details are offline in these checks');
      }
      detail = await response;
    } else {
      requestedUrls.add(galleryUrl);
      final pending = Completer<GalleryDetail>();
      lookups.add((url: galleryUrl, result: pending));
      detail = await pending.future;
    }
    return (galleryDetails: detail, apikey: '') as T;
  }
}

class _RecordingExecutor implements EHExecutor {
  int submitted = 0;

  @override
  Future<R> scheduleTask<R>(int priority, AsyncTask<R> task) {
    submitted++;
    return Completer<R>().future;
  }

  @override
  void cancelTask(AsyncTask task) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
