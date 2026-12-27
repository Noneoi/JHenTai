import 'dart:async';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';

import 'fixtures/gallery_selection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GallerySelectionFixture fixture;
  late GalleryDownloadInfo gallery;
  late _ImageReads reads;

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final previous = galleryDownloadService;
    galleryDownloadService = fixture.service;
    addTearDown(() => galleryDownloadService = previous);
    await appDb.close();
    reads = _ImageReads();
    appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(reads));
    await fixture.enqueue([selectionGallery(51, pages: 2)]);
    gallery = fixture.service.galleryDownloadInfos[51]!;
    final images = [
      for (int i = 0; i < 2; i++)
        ImageData(
          gid: gallery.gid,
          serialNo: i,
          url: 'https://example.invalid/$i.jpg',
          path: '$i.jpg',
          imageHash: '',
          downloadStatusIndex: DownloadStatus.downloaded.index,
        ),
    ];
    await appDb.batch((batch) => batch.insertAll(appDb.image, images));
    await appDb.customStatement('UPDATE gallery_downloaded_v2 SET download_status_index = ?', [DownloadStatus.downloaded.index]);
    await gallery.prepareForReader();
    gallery.evictImages();
    reads.hold = true;
    addTearDown(() {
      if (!reads.resume.isCompleted) {
        reads.resume.complete();
      }
    });
  });

  test('closing a detail and its thumbnail view before SQLite returns keeps only the cover', () async {
    final cover = gallery.coverImage;
    expect(cover?.path, '0.jpg');
    final detail = DetailsPageLogic();
    final first = detail.loadThumbnailImages(gallery);
    await reads.started.future;
    final second = detail.loadThumbnailImages(gallery);
    detail.onDelete();
    expect(gallery.imagesRetained, isFalse);
    reads.resume.complete();
    await Future.wait([first, second]);
    expect(gallery.images, isNull);
    expect(gallery.coverImage, same(cover));
    await detail.loadThumbnailImages(gallery);
    expect(gallery.imagesRetained, isFalse);
    expect(reads.count, 1);

    final reopened = DetailsPageLogic();
    await reopened.loadThumbnailImages(gallery);
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
    expect(reads.count, 2);
    reopened.onDelete();
    expect(gallery.images, isNull);
  });

  test('reopening during the read and two readers with the same owner share one query', () async {
    final first = gallery.retainImages(owner: 'detail');
    await reads.started.future;
    gallery.releaseImages(owner: 'detail');
    final second = gallery.retainImages(owner: 'reader');
    final third = gallery.retainImages(owner: 'reader');
    gallery.releaseImages(owner: 'reader');
    reads.resume.complete();
    await Future.wait([first, second, third]);
    expect(reads.count, 1);
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
    gallery.releaseImages(owner: 'reader');
    expect(gallery.images, isNull);
    expect(gallery.coverImage?.path, '0.jpg');
  });

  for (final explicitFirst in [true, false]) {
    test('an explicit read shares the query and survives detail closure (explicit first: $explicitFirst)', () async {
      final first = explicitFirst ? gallery.ensureImagesLoaded() : gallery.retainImages(owner: 'detail');
      await reads.started.future;
      final second = explicitFirst ? gallery.retainImages(owner: 'detail') : gallery.ensureImagesLoaded();
      gallery.releaseImages(owner: 'detail');
      reads.resume.complete();
      await Future.wait([first, second]);
      expect(gallery.imagesRetained, isFalse);
      expect(gallery.imageAtSync(1)?.path, '1.jpg');
      expect(reads.count, 1);
    });
  }

  test('an async image read can take over after the final release', () async {
    final first = gallery.retainImages(owner: 'detail');
    await reads.started.future;
    gallery.releaseImages(owner: 'detail');
    final page = gallery.imageAt(1);
    reads.resume.complete();
    await first;
    expect((await page)?.path, '1.jpg');
    expect(reads.count, 1);
  });

  test('release without eviction hands the pending list to a synchronous caller', () async {
    final pending = gallery.retainImages(owner: 'detail');
    await reads.started.future;
    gallery.releaseImages(owner: 'detail', evictIfComplete: false);
    reads.resume.complete();
    await pending;
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
  });

  test('a handoff ends when the replacement reader closes before the query returns', () async {
    final first = gallery.retainImages(owner: 'detail');
    await reads.started.future;
    gallery.releaseImages(owner: 'detail', evictIfComplete: false);
    final second = gallery.retainImages(owner: 'reader');
    gallery.releaseImages(owner: 'reader');
    reads.resume.complete();
    await Future.wait([first, second]);
    expect(gallery.images, isNull);
    expect(reads.count, 1);
  });

  test('a paused download keeps its list when a background controller closes during a read', () async {
    gallery.downloadProgress.downloadStatus = DownloadStatus.paused;
    final service = SuperResolutionService();
    final pending = service.retainGalleryImages(gallery.gid);
    await reads.started.future;
    service.onDelete();
    expect(gallery.imagesRetained, isFalse);
    reads.resume.complete();
    expect(await pending, isNull);
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
  });

  test('a download that resumes while loading still receives the rows and progress', () async {
    final pending = gallery.retainImages(owner: 'detail');
    await reads.started.future;
    gallery.releaseImages(owner: 'detail');
    gallery.downloadProgress.downloadStatus = DownloadStatus.downloading;
    reads.resume.complete();
    await pending;
    expect(gallery.downloadProgress.curCount, 2);
    expect(gallery.downloadProgress.hasDownloaded, [true, true]);
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
  });

  test('a newer list can be evicted and reloaded without reviving stale rows', () async {
    final old = gallery.ensureImagesLoaded();
    await reads.started.future;
    gallery.upsertImage(0, GalleryImage(url: 'fresh'));
    gallery.evictImages();
    await appDb.customStatement("UPDATE image SET path = 'new.jpg' WHERE serialNo = 1");
    final current = gallery.retainImages(owner: 'reader');
    reads.resume.complete();
    await Future.wait([old, current]);
    expect(gallery.imageAtSync(1)?.path, 'new.jpg');
    gallery.releaseImages(owner: 'reader');
    expect(reads.count, 2);
  });

  test('a failed shared read reaches both waiters, releases the background owner and can retry', () async {
    final service = SuperResolutionService();
    final detail = DetailsPageLogic();
    final error = StateError('synthetic read failure');
    final background = expectLater(service.retainGalleryImages(51), throwsA(same(error)));
    await reads.started.future;
    final foreground = expectLater(detail.loadThumbnailImages(gallery), throwsA(same(error)));
    reads.resume.completeError(error);
    await Future.wait([background, foreground]);
    expect(gallery.images, isNull);
    await detail.loadThumbnailImages(gallery);
    expect(reads.count, 2);
    expect(gallery.imageAtSync(1)?.path, '1.jpg');
    detail.onDelete();
    expect(gallery.imagesRetained, isFalse);
    expect(gallery.images, isNull);
  });

  test('a removed task cannot repopulate or release a replacement under the same GID', () async {
    final service = SuperResolutionService();
    final cover = gallery.coverImage;
    final old = service.retainGalleryImages(51);
    await reads.started.future;
    await fixture.service.deleteGallery(gallery, deleteImages: false);
    await fixture.enqueue([selectionGallery(51, pages: 2)]);
    final replacement = fixture.service.galleryDownloadInfos[51]!;
    expect(replacement.taskId, isNot(gallery.taskId));
    expect(await service.retainGalleryImages(51), same(replacement));
    reads.resume.complete();
    expect(await old, isNull);
    expect(gallery.images, isNull);
    expect(gallery.coverImage, same(cover));
    expect(gallery.imagesRetained, isFalse);
    expect(replacement.imagesRetained, isTrue);
    service.onDelete();
    expect(replacement.imagesRetained, isFalse);
  });

  test('closing super-resolution before its initial read completes leaves no pending task or list', () async {
    final service = SuperResolutionService();
    final started = service.superResolve(51, SuperResolutionType.gallery);
    await reads.started.future;
    service.onDelete();
    reads.resume.complete();
    expect(await started, isFalse);
    expect(service.get(51, SuperResolutionType.gallery), isNull);
    expect(gallery.imagesRetained, isFalse);
    expect(gallery.images, isNull);
  });

  test('a superseded super-resolution job cannot resume the replacement after loading', () async {
    final service = SuperResolutionService();
    const type = SuperResolutionType.gallery;
    SuperResolutionInfo paused() => SuperResolutionInfo(type, SuperResolutionStatus.paused, List.filled(2, SuperResolutionStatus.paused));
    service.superResolutionInfoTable.put(51, type, paused());
    expect(await service.superResolve(51, type), isTrue);
    await reads.started.future;
    final replacement = paused();
    service.superResolutionInfoTable.put(51, type, replacement);
    reads.resume.complete();
    await service.executor.close();
    expect(replacement.status, SuperResolutionStatus.paused);
    expect(gallery.imagesRetained, isFalse);
    expect(gallery.images, isNull);
  });
}

// Hold the first completed image SELECT so intervening changes can use SQLite.
class _ImageReads extends QueryInterceptor {
  final started = Completer<void>();
  final resume = Completer<void>();
  bool hold = false;
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final rows = await executor.runSelect(statement, args);
    if (hold && rows.firstOrNull?.containsKey('serialNo') == true && ++count == 1) {
      started.complete();
      await resume.future;
    }
    return rows;
  }
}
