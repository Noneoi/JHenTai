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
  downloadSetting = DownloadSetting()..extraGalleryScanPath = roots.obs;
  log = scanLog;
  return scanLog;
}

final class _ListingOverrides extends IOOverrides {
  _ListingOverrides(this.root);

  final Directory root;

  @override
  Directory createDirectory(String path) =>
      path == root.path ? root : super.createDirectory(path);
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
