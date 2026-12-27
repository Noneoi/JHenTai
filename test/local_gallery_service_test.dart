import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('local gallery files', () {
    late Directory temp;
    late String root;
    late String group;
    late String book;
    late LocalGalleryService service;
    late _ScanLog scanLog;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('jhentai-local-files-');
      addTearDown(() => temp.delete(recursive: true));
      root = join(temp.path, 'Library');
      group = join(root, 'Group 1');
      book = join(group, 'Book');
      scanLog = _useScanPaths(temp, [root]);
      service = LocalGalleryService();
      await _createGallery(book);
    });

    LocalGallery selected() => service.path2GalleryDir[group]!.single;

    test('unpublished pages stay out of local scans from above, inside and below download staging', () async {
      downloadSetting.downloadPath.value = root;
      final unpack = await Directory(root).createTemp('.jhentai-unpack-');
      final chapter = join(unpack.path, 'Chapter');
      final staged = [
        unpack.path,
        chapter,
        join(group, '.jhentai-delete-txn', 'Saved'),
        join(group, '.jhentai-repair-pending-1'),
        join(root, '.jhentai-download-test'),
      ];
      for (final path in staged) {
        await _createGallery(path);
      }
      for (final scan in [[temp.path], [root], [chapter, root, unpack.path], [unpack.path], [chapter], staged]) {
        downloadSetting.extraGalleryScanPath.assignAll(scan);
        await service.refreshLocalGalleries();
        final includesBook = scan.contains(root) || scan.contains(temp.path);
        expect(service.allGalleries.map((entry) => entry.path), includesBook ? [book] : isEmpty, reason: scan.toString());
        expect(service.path2SubDir.values.expand((dirs) => dirs), isNot(contains(unpack.path)));
      }
      for (final path in staged) {
        expect(await File(join(path, '01.jpg')).exists(), isTrue);
      }
      expect(scanLog.errors, isEmpty);
    });

    test('ordinary hidden books and matching names outside downloads remain local', () async {
      downloadSetting.downloadPath.value = root;
      final hidden = join(root, '.personal', 'My book');
      final similar = join(root, '.jhentai-notes');
      final outside = join(temp.path, 'Library copy', '.jhentai-unpack-personal');
      for (final path in [hidden, similar, outside]) {
        await _createGallery(path);
      }
      downloadSetting.extraGalleryScanPath.assignAll([temp.path]);
      await service.refreshLocalGalleries();
      expect(service.allGalleries.map((entry) => entry.path), unorderedEquals([book, hidden, similar, outside]));
      final gallery = service.path2GalleryDir[dirname(outside)]!.single;
      expect(service.getGalleryImages(gallery), hasLength(1));
      expect(await service.deleteGallery(gallery, dirname(outside)), isTrue);
      expect(await File(join(hidden, '01.jpg')).exists(), isTrue);
    });

    test('a download alias remounted during listing invalidates existing and standalone reader entries', () async {
      final original = await Directory(join(temp.path, 'Previous')).create();
      final alias = await Link(join(temp.path, 'Alias')).create(original.path);
      final chapter = Directory(join(root, '.jhentai-unpack-current', 'Chapter'));
      await _createGallery(chapter.path);
      downloadSetting.downloadPath.value = alias.path;
      downloadSetting.extraGalleryScanPath.assignAll([chapter.path]);
      await service.refreshLocalGalleries();
      final old = service.allGalleries.single;
      final copy = LocalGallery(title: old.title, path: old.path, cover: old.cover);
      final switched = _ListingDirectory(chapter, () async* {
        yield* chapter.list(followLinks: false);
        await alias.update(root);
      });
      final removed = await IOOverrides.runWithIOOverrides(
        () => service.deleteGallery(old, LocalGalleryService.rootPath),
        _ListingOverrides(switched),
      );
      expect(await alias.target(), root);
      expect(removed, isFalse);
      expect(service.allGalleries, isEmpty);
      expect(service.getGalleryImages(old), isEmpty);
      expect(service.getGalleryImages(copy), isEmpty);
      expect(await File(join(chapter.path, '01.jpg')).exists(), isTrue);
    }, skip: Platform.isWindows);

    test('moving the download root away and back retires a pending local confirmation', () async {
      final previous = galleryDownloadService;
      galleryDownloadService = GalleryDownloadService();
      addTearDown(() => galleryDownloadService = previous);
      await service.refreshLocalGalleries();
      final old = selected();
      final original = downloadSetting.downloadPath.value;
      await galleryDownloadService.runWithGalleryDownloadPathChange(() async {
        downloadSetting.downloadPath.value = root;
        downloadSetting.downloadPath.value = original;
      });
      expect(await service.deleteGallery(old, group), isFalse);
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
      expect(selected(), isNot(same(old)));
      expect(await service.deleteGallery(selected(), group), isTrue);
    });

    test('reader entries survive refresh and can be opened independently without gaining delete permission', () async {
      await File(join(book, '12.webp')).create();
      await File(join(book, '2.png')).create();
      await service.refreshLocalGalleries();
      final original = selected();
      final copy = LocalGallery(title: original.title, path: book, cover: original.cover);
      await service.refreshLocalGalleries();
      final independent = LocalGalleryService();
      expect(independent.getGalleryImages(copy).map((page) => basename(page.path!)), ['01.jpg', '2.png', '12.webp']);
      expect(service.getGalleryImages(original), hasLength(3));
      expect(await service.deleteGallery(copy, group), isFalse);
      expect(await service.deleteGallery(original, group), isFalse);
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
    });

    test('an explicitly configured child is still scanned when listing the parent fails', () async {
      downloadSetting.extraGalleryScanPath.assignAll([group, root, group]);
      final blocked = FileSystemException('Denied listing', root);
      final denied = _ListingDirectory(Directory(root), () => Stream.error(blocked));
      await IOOverrides.runWithIOOverrides(service.refreshLocalGalleries, _ListingOverrides(denied));
      expect(scanLog.errors, [same(blocked)]);
      expect(service.rootDirectories, [group]);
      expect(service.allGalleries.single, same(selected()));
      expect(service.getGalleryImages(selected()), hasLength(1));
    });

    test('overlapping roots retain one hierarchy and never bypass a managed ancestor', () async {
      await _createGallery(group);
      downloadSetting.extraGalleryScanPath.assignAll([book, group, root]);
      await service.refreshLocalGalleries();
      expect(service.rootDirectories, [root]);
      expect(service.allGalleries, hasLength(2));
      final child = selected();
      final parent = service.path2GalleryDir[root]!.single;
      expect(await service.deleteGallery(parent, root), isTrue);
      expect(await Directory(group).exists(), isTrue);
      expect(service.allGalleries.single, same(child));
      expect(service.getGalleryImages(child), hasLength(1));
      await File(join(group, 'ametadata')).create();
      await service.refreshLocalGalleries();
      expect(service.allGalleries, isEmpty);
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
    });

    test('a read-only directory reports an unlink failure and stays visible', () async {
      await _chmod('500', book);
      try {
        await service.refreshLocalGalleries();
        expect(await service.deleteGallery(selected(), group), isFalse);
        expect(scanLog.errors.single, isA<FileSystemException>());
        expect(service.getGalleryImages(selected()), hasLength(1));
        expect(await File(join(book, '01.jpg')).exists(), isTrue);
      } finally {
        await _chmod('700', book);
      }
    }, skip: !Platform.isMacOS);

    test('deleting a parent preserves its nested books, managed downloads, empty folders and namesakes', () async {
      final nested = join(book, 'Nested');
      final other = join(root, 'Group 2', 'Book');
      final empty = join(book, 'Empty');
      await Directory(empty).create();
      await _createGallery(nested);
      await _createGallery(other);
      for (final name in ['metadata', 'ametadata']) {
        await _createGallery(join(book, 'Managed $name'));
        await File(join(book, 'Managed $name', name)).create();
      }
      await File(join(book, '02.PNG')).create();

      await service.refreshLocalGalleries();
      final namesake = service.path2GalleryDir[dirname(other)]!.single;
      expect(await service.deleteGallery(selected(), group), isTrue);

      expect(await File(join(book, '01.jpg')).exists(), isFalse);
      expect(await File(join(book, '02.PNG')).exists(), isFalse);
      expect(await Directory(empty).exists(), isTrue);
      for (final path in [nested, other, join(book, 'Managed metadata'), join(book, 'Managed ametadata')]) {
        expect(await File(join(path, '01.jpg')).exists(), isTrue);
      }
      expect(service.allGalleries.map((g) => g.path), unorderedEquals([nested, other]));
      expect(service.path2GalleryDir[dirname(other)]?.single, same(namesake));
      expect(service.path2GalleryDir[group], isNull);
      expect(service.path2SubDir[group], [book]);
      expect(service.path2GalleryDir[book]?.single.path, nested);
      expect(scanLog.errors, isEmpty);
    });

    test('a configured root keeps its directory and sidecars when its own images are deleted', () async {
      await _createGallery(root);
      final notes = File(join(root, 'notes.txt'));
      await notes.writeAsString('keep');
      await service.refreshLocalGalleries();

      final gallery = service.path2GalleryDir[LocalGalleryService.rootPath]!.single;
      expect(await service.deleteGallery(gallery, LocalGalleryService.rootPath), isTrue);
      expect(await File(join(root, '01.jpg')).exists(), isFalse);
      expect(await notes.readAsString(), 'keep');
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
      expect(service.rootDirectories, [root]);
      expect(service.allGalleries.single.path, book);
    });

    test('scan, reader and deletion skip links and visit overlapping roots only once', () async {
      final outside = join(temp.path, 'Outside');
      final alias = join(temp.path, 'Alias');
      await _createGallery(outside);
      await _createGallery(join(outside, 'Sub'));
      await Link(alias).create(outside);
      final linked = Link(join(book, '00.jpg'));
      await linked.create(join(outside, '01.jpg'));
      await Link(join(book, 'Back')).create(root);
      await Link(join(book, 'Elsewhere')).create(outside);
      await Link(join(book, 'Broken.jpg')).create(join(temp.path, 'Missing'));
      await File(join(book, '10.webp')).create();
      await File(join(book, '2.JPEG')).create();
      final notes = File(join(book, '.notes'));
      await notes.writeAsString('unrelated');
      downloadSetting.extraGalleryScanPath.assignAll([group, alias, join(alias, 'Sub'), root, root, '$root$separator']);

      await service.refreshLocalGalleries().timeout(const Duration(seconds: 5));
      final gallery = selected();
      expect(service.rootDirectories, [root]);
      expect(service.allGalleries, [gallery]);
      expect(basename(gallery.cover.path!), isIn(['01.jpg', '2.JPEG', '10.webp']));
      expect(service.getGalleryImages(gallery).map((image) => basename(image.path!)), ['01.jpg', '2.JPEG', '10.webp']);

      expect(await service.deleteGallery(gallery, group), isTrue);
      expect(await linked.target(), join(outside, '01.jpg'));
      expect(await File(join(outside, '01.jpg')).exists(), isTrue);
      expect(await Link(join(book, 'Back')).target(), root);
      expect(await notes.readAsString(), 'unrelated');
      expect(service.allGalleries, isEmpty);
      expect(service.path2SubDir, isEmpty);
    }, skip: Platform.isWindows);

    test('wrong parent, refresh, stale selection and withdrawn scan root cannot delete a page', () async {
      await service.refreshLocalGalleries();
      final gallery = selected();
      expect(await service.deleteGallery(gallery, root), isFalse);
      final refresh = service.refreshLocalGalleries();
      expect(await service.deleteGallery(gallery, group), isFalse);
      await refresh;
      expect(await service.deleteGallery(gallery, group), isFalse);
      final current = selected();
      downloadSetting.extraGalleryScanPath.clear();
      expect(await service.deleteGallery(current, group), isFalse);
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
      expect(service.allGalleries, isEmpty);
    });

    for (final marker in ['metadata', 'ametadata']) {
      test('refuses a newly managed ${marker == 'metadata' ? 'book' : 'ancestor'} and reconciles the list', () async {
        await service.refreshLocalGalleries();
        final gallery = selected();
        await File(join(marker == 'metadata' ? book : group, marker)).create();
        expect(service.getGalleryImages(gallery), isEmpty);
        expect(await service.deleteGallery(gallery, group), isFalse);
        expect(await File(join(book, '01.jpg')).exists(), isTrue);
        expect(service.allGalleries, isEmpty);
      });
    }

    test('protects a newly selected download directory before its metadata is written', () async {
      await service.refreshLocalGalleries();
      downloadSetting.downloadPath.value = book;
      expect(await service.deleteGallery(selected(), group), isFalse);
      expect(await File(join(book, '01.jpg')).exists(), isTrue);
    });

    test('a replacement at the same path with the same image name requires a fresh selection', () async {
      await service.refreshLocalGalleries();
      final original = selected();
      final moved = await Directory(book).rename(join(temp.path, 'Original'));
      await _createGallery(book);
      final replacement = File(join(book, '01.jpg'));
      await replacement.writeAsString('new page');
      expect(service.getGalleryImages(original), isEmpty);
      expect(await service.deleteGallery(original, group), isFalse);
      expect(await replacement.readAsString(), 'new page');
      expect(await File(join(moved.path, '01.jpg')).exists(), isTrue);
      expect(selected(), isNot(same(original)));
    }, skip: !Platform.isMacOS);

    test('a replaced ancestor cannot redirect reads or deletion to a symlink target', () async {
      await service.refreshLocalGalleries();
      final gallery = selected();
      final outside = join(temp.path, 'Elsewhere');
      await _createGallery(join(outside, 'Book'));
      final moved = await Directory(group).rename(join(temp.path, 'Original'));
      await Link(group).create(outside);
      expect(service.getGalleryImages(gallery), isEmpty);
      expect(await service.deleteGallery(gallery, group), isFalse);
      expect(await File(join(outside, 'Book', '01.jpg')).exists(), isTrue);
      expect(await File(join(moved.path, 'Book', '01.jpg')).exists(), isTrue);
      expect(service.allGalleries, isEmpty);
    }, skip: Platform.isWindows);

    test('an empty former gallery cannot delete the folder or its new contents', () async {
      await service.refreshLocalGalleries();
      final nested = join(book, 'New');
      await File(join(book, '01.jpg')).delete();
      await _createGallery(nested);
      expect(await service.deleteGallery(selected(), group), isFalse);
      expect(await File(join(nested, '01.jpg')).exists(), isTrue);
      expect(service.allGalleries.single.path, nested);
    });

    test('a partial failure reloads the remaining image and cover', () async {
      await File(join(book, '02.png')).create();
      await service.refreshLocalGalleries();
      final gallery = selected();
      final pages = [File(join(book, '01.jpg')), File(join(book, '02.png'))];
      final failure = _InterruptAfterFirstImage(book, pages);
      final deleted = await IOOverrides.runWithIOOverrides(() => service.deleteGallery(gallery, group), failure);
      expect(deleted, isFalse);
      expect(failure.interrupted, isTrue);
      expect(scanLog.errors, [same(failure.error)]);
      final remaining = pages.singleWhere((file) => file.existsSync());
      expect(selected(), isNot(same(gallery)));
      expect(selected().cover.path, relative(remaining.path, from: temp.path));
      expect(service.getGalleryImages(selected()).single.path, selected().cover.path);
      expect(service.loadingState, LoadingState.success);
    });

    test('refresh waits for deletion and a second action cannot race the first', () async {
      await service.refreshLocalGalleries();
      final gallery = selected();
      final directory = Directory(book);
      final started = Completer<void>();
      final resume = Completer<void>();
      final delayed = _ListingDirectory(directory, () async* {
        if (!started.isCompleted) {
          started.complete();
          await resume.future;
        }
        yield* directory.list(followLinks: false);
      });

      await IOOverrides.runWithIOOverrides(() async {
        final pending = service.deleteGallery(gallery, group);
        await started.future;
        var refreshed = false;
        final refresh = service.refreshLocalGalleries().then((_) => refreshed = true);
        try {
          expect(await service.deleteGallery(gallery, group), isFalse);
          expect(selected(), same(gallery));
          expect(refreshed, isFalse);
        } finally {
          resume.complete();
        }
        expect(await pending, isTrue);
        await refresh;
        expect(service.allGalleries, isEmpty);
        expect(service.rootDirectories, isEmpty);
        expect(await directory.exists(), isTrue);
      }, _ListingOverrides(delayed));
    }, timeout: const Timeout(Duration(seconds: 10)));
  });

  test(
      'startup keeps sibling galleries when a child directory cannot be listed',
      () async {
    final temp =
        await Directory.systemTemp.createTemp('jhentai-local-gallery-');
    final root = join(temp.path, 'Library');
    final group2 = join(root, 'Group 2');
    final group10 = join(root, 'Group 10');
    final blocked = join(group2, 'Unreadable');

    addTearDown(() async {
      Get.reset();
      if (await Directory(blocked).exists()) {
        await _chmod('700', blocked);
      }
      await temp.delete(recursive: true);
    });

    await _createGallery(join(group10, 'Gallery 1'));
    await _createGallery(join(group2, 'Gallery 10'));
    await _createGallery(join(group2, 'Gallery 2'));
    final managedGallery = join(group2, 'Managed gallery');
    final managedArchive = join(group2, 'Managed archive');
    await _createGallery(join(managedGallery, 'Nested gallery'));
    await File(join(managedGallery, GalleryDownloadService.metadataFileName))
        .create();
    await _createGallery(join(managedArchive, 'Nested archive'));
    await File(join(managedArchive, ArchiveDownloadService.metadataFileName))
        .create();
    await _createGallery(blocked);
    // Keep search permission so metadata lookups can succeed before the listing fails.
    await _chmod('100', blocked);

    final permissionDenied = isA<FileSystemException>()
        .having((error) => error.osError?.errorCode, 'errno', 13);
    await expectLater(
        Directory(blocked).list().toList(), throwsA(permissionDenied));

    final scanLog = _useScanPaths(temp, [root]);

    final service = LocalGalleryService();
    await service.initBean().timeout(const Duration(seconds: 5));

    expect(service.loadingState, LoadingState.success);
    expect(service.rootDirectories, [root]);
    expect(service.path2SubDir[root], [group2, group10]);
    expect(service.allGalleries.map((gallery) => gallery.title),
        ['Gallery 1', 'Gallery 2', 'Gallery 10']);
    expect(service.path2GalleryDir[group2]?.map((gallery) => gallery.title),
        ['Gallery 2', 'Gallery 10']);
    expect(scanLog.errors, [
      permissionDenied.having(
          (error) => error.path, 'path', startsWith(blocked))
    ]);
  }, skip: !Platform.isMacOS, timeout: const Timeout(Duration(seconds: 15)));

  test('publishes sibling directories in legacy sort order as each scan finishes', () async {
    final temp = await Directory.systemTemp.createTemp('jhentai-scan-order-');
    addTearDown(() => temp.delete(recursive: true));
    final root = Directory(join(temp.path, 'Library'));
    final groups = [
      for (var version = 0; version < 3; version++)
        for (var i = 0; i < 23; i++)
          join(root.path, 'Group ${(22 - (i * 7 + version * 3) % 23).toString().padLeft(2, '0')}.v$version'),
    ];
    for (final group in groups) {
      await _createGallery(join(group, 'Book'));
    }

    _useScanPaths(temp, [root.path]);
    final service = LocalGalleryService();
    final entries = StreamController<FileSystemEntity>();
    final listingRoot = _ListingDirectory(root, () => entries.stream);
    final expected = <String>[];

    await IOOverrides.runWithIOOverrides(() async {
      final scan = service.refreshLocalGalleries();
      try {
        for (final group in groups) {
          entries.add(Directory(group));
          expected.add(group);
          expected.sort((a, b) => FileUtil.naturalCompare(basenameWithoutExtension(a), basenameWithoutExtension(b)));
          for (var retry = 0; retry < 500 && (service.path2SubDir[root.path]?.length ?? 0) < expected.length; retry++) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
          expect(service.loadingState, LoadingState.loading);
          expect(service.path2SubDir[root.path], expected);
        }
      } finally {
        await entries.close();
        await scan;
      }

      expect(service.path2SubDir[root.path], expected);
      expect(service.loadingState, LoadingState.success);
    }, _ListingOverrides(listingRoot));
  }, timeout: const Timeout(Duration(seconds: 15)));

  test(
    'waits for listed subtrees across repeated directory errors before a new refresh',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'jhentai-scan-stream-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final root = Directory(join(temp.path, 'First root'));
      final delayed = Directory(join(root.path, 'Gallery 10'));
      final sibling = Directory(join(root.path, 'Gallery 2'));
      final next = Directory(join(temp.path, 'Next root'));
      for (final directory in [root, delayed, sibling, next]) {
        await _createGallery(directory.path);
      }

      final scanLog = _useScanPaths(temp, [root.path]);
      final entries = StreamController<FileSystemEntity>();
      final childStarted = Completer<void>();
      final releaseChild = Completer<void>();
      final delayedDirectory = _ListingDirectory(delayed, () async* {
        childStarted.complete();
        await releaseChild.future;
        yield* delayed.list();
      });
      final listingRoot = _ListingDirectory(root, () => entries.stream);
      final firstError = FileSystemException('Unreadable entry', root.path);

      await IOOverrides.runWithIOOverrides(() async {
        final service = LocalGalleryService();
        final first = service.refreshLocalGalleries();
        entries.add(File(join(root.path, '01.jpg')));
        entries.add(delayedDirectory);
        await childStarted.future;

        bool joinedFinished = false;
        final joined = service.refreshLocalGalleries().then((_) {
          joinedFinished = true;
        });
        entries.addError(firstError);
        entries.addError(
          FileSystemException('Another unreadable entry', root.path),
        );
        entries.add(sibling);
        await entries.close();
        // Let completion callbacks run while the first child is still gated.
        await Future<void>.delayed(Duration.zero);
        final stateWithPendingChild = service.loadingState;
        final joinedWithPendingChild = joinedFinished;
        releaseChild.complete();
        await first;
        await joined;

        expect(stateWithPendingChild, LoadingState.loading);
        expect(joinedWithPendingChild, isFalse);
        expect(service.loadingState, LoadingState.success);
        expect(service.allGalleries.map((gallery) => gallery.path), [
          root.path,
          sibling.path,
          delayed.path,
        ]);
        expect(service.rootDirectories, [root.path]);
        expect(
          service.path2GalleryDir[LocalGalleryService.rootPath]?.single.path,
          root.path,
        );
        expect(
          service.path2GalleryDir[root.path]?.map((gallery) => gallery.path),
          [sibling.path, delayed.path],
        );

        downloadSetting.extraGalleryScanPath.assignAll([next.path]);
        await service.refreshLocalGalleries();
        expect(service.loadingState, LoadingState.success);
        expect(service.allGalleries.map((gallery) => gallery.path), [
          next.path,
        ]);
        expect(service.path2GalleryDir.keys, [LocalGalleryService.rootPath]);
        expect(service.path2SubDir, isEmpty);
        expect(scanLog.errors, [same(firstError)]);
      }, _ListingOverrides(listingRoot));
    },
    timeout: const Timeout(Duration(seconds: 15)),
  );

  test(
    'propagates a non-I/O child error even if the parent is still listing',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'jhentai-scan-unexpected-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final child = Directory(join(temp.path, 'Child'));
      await child.create();
      final unexpected = StateError('Unexpected child failure');
      final childStarted = Completer<void>();
      final listingChild = _ListingDirectory(child, () async* {
        childStarted.complete();
        throw unexpected;
      });
      final root = _ListingDirectory(temp, () async* {
        yield listingChild;
        await childStarted.future;
        await Future<void>.delayed(Duration.zero);
      });

      final scanLog = _useScanPaths(temp, [root.path]);
      final service = LocalGalleryService();
      await IOOverrides.runWithIOOverrides(() async {
        await expectLater(
          service.refreshLocalGalleries(),
          throwsA(same(unexpected)),
        );
      }, _ListingOverrides(root));
      expect(service.loadingState, LoadingState.error);
      expect(scanLog.errors, isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 15)),
  );
}

Future<void> _createGallery(String path) async {
  await Directory(path).create(recursive: true);
  await File(join(path, '01.jpg')).create();
}

Future<void> _chmod(String mode, String path) async {
  final result = await Process.run('/bin/chmod', [mode, path]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

_ScanLog _useScanPaths(Directory temp, List<String> roots) {
  final originalPathService = pathService;
  final originalDownloadSetting = downloadSetting;
  final originalLog = log;
  addTearDown(() {
    pathService = originalPathService;
    downloadSetting = originalDownloadSetting;
    log = originalLog;
  });

  final scanLog = _ScanLog();
  pathService = PathService()..appDocDir = temp;
  downloadSetting = DownloadSetting()
    ..downloadPath = join(temp.path, 'Downloads').obs
    ..extraGalleryScanPath = roots.obs;
  log = scanLog;
  return scanLog;
}

// Delegate file types to the real filesystem. The SDK's default IOOverrides
// reports notFound for an existing directory on async lookups on macOS.
abstract base class _DirectoryOverrides extends IOOverrides {
  final _original = Zone.current;

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      _original.run(() => FileSystemEntity.type(path, followLinks: followLinks));

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      _original.run(() => FileSystemEntity.typeSync(path, followLinks: followLinks));
}

final class _ListingOverrides extends _DirectoryOverrides {
  _ListingOverrides(this.root);

  final Directory root;

  @override
  Directory createDirectory(String path) =>
      path == root.path ? root : super.createDirectory(path);
}

final class _InterruptAfterFirstImage extends _DirectoryOverrides {
  _InterruptAfterFirstImage(this.directory, this.pages);

  final String directory;
  final List<File> pages;
  final error = const FileSystemException('Directory became unavailable');
  bool interrupted = false;

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    if (!interrupted && path == directory && pages.any((file) => !file.existsSync())) {
      interrupted = true;
      throw error;
    }
    return super.fseGetTypeSync(path, followLinks);
  }
}

class _ListingDirectory implements Directory {
  _ListingDirectory(this.directory, this.entries);

  final Directory directory;
  final Stream<FileSystemEntity> Function() entries;

  @override
  String get path => directory.path;

  @override
  Directory get parent => directory.parent;

  @override
  Future<bool> exists() => directory.exists();

  @override
  Future<String> resolveSymbolicLinks() => directory.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => directory.resolveSymbolicLinksSync();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) =>
      entries();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScanLog extends LogService {
  final errors = <Object?>[];

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) =>
      errors.add(error);
}
