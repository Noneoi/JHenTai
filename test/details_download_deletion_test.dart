import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/download_page_gallery_type.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:path/path.dart' as path;

import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const gid = 51;
  late GallerySelectionFixture fixture;
  late GalleryDownloadInfo original;
  late File page;

  setUp(() async {
    fixture = await GallerySelectionFixture.create();
    addTearDown(fixture.close);
    final previous = galleryDownloadService;
    galleryDownloadService = fixture.service;
    addTearDown(() => galleryDownloadService = previous);
    await fixture.enqueue([selectionGallery(gid, pages: 1)]);
    original = fixture.service.galleryDownloadInfos[gid]!;
    await fixture.service.pauseDownloadGallery(original);
    final directory = DownloadPathResolver.computeGalleryDownloadAbsolutePath(original.toGalleryDownloadedData());
    page = File(path.join(directory, '0.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
  });

  void checkDialog(String name, WidgetTesterCallback check, {bool skip = false}) {
    testWidgets(name, (tester) async {
      try {
        await check(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, skip: skip);
  }

  Future<void> respond(
    WidgetTester tester, {
    Future<void> Function()? whileOpen,
    DownloadPageGalleryType type = DownloadPageGalleryType.download,
    bool accept = true,
    bool warning = false,
  }) async {
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    final action = DetailsPageLogic.preview().handleTapDeleteDownload(tester.element(find.byType(Scaffold)), gid, type);
    await tester.pumpAndSettle();
    expect(find.byType(EHDialog), findsOneWidget);
    expect(find.text('deleteUpdatingDependentHint'.tr), warning ? findsOneWidget : findsNothing);
    if (whileOpen != null) {
      await whileOpen();
    }
    await tester.tap(find.text(accept ? 'OK'.tr : 'cancel'.tr));
    await pumpOperation(tester, action);
    await tester.pumpAndSettle();
  }

  Future<void> expectKept(WidgetTester tester, GalleryDownloadInfo gallery, List<int> bytes) async {
    expect(fixture.service.galleryDownloadInfos[gid], same(gallery));
    final rows = await pumpOperation(tester, GalleryDao.selectQueueEntries(appDb, gids: [gid]));
    expect(rows.single.taskId, gallery.taskId);
    expect(page.readAsBytesSync(), bytes);
  }

  checkDialog('a detail confirmation cannot delete a restored task with the same gid and path', (tester) async {
    late GalleryDownloadInfo replacement;
    await respond(tester, whileOpen: () async {
      await pumpOperation(tester, fixture.service.deleteGallery(original, deleteImages: false));
      expect(await pumpOperation(tester, fixture.service.restoreTasks()), 1);
      replacement = fixture.service.galleryDownloadInfos[gid]!;
      expect(replacement.taskId, isNot(original.taskId));
      page.writeAsBytesSync([4, 5]);
    });
    await expectKept(tester, replacement, [4, 5]);
  });

  checkDialog('a second database connection can replace the task before the user confirms', (tester) async {
    final peer = AppDb();
    late GalleryQueueEntry replacement;
    try {
      await respond(tester, whileOpen: () async {
        await pumpOperation(tester, peer.transaction(() async {
          await peer.customStatement('DELETE FROM gallery_downloaded_v2 WHERE gid = ?', [gid]);
          await peer.into(peer.galleryDownloaded).insert(original.toGalleryDownloadedData());
          replacement = (await GalleryDao.selectQueueEntries(peer, gids: [gid])).single;
        }));
        expect(replacement.taskId, isNot(original.taskId));
      });
      expect(await pumpOperation(tester, GalleryDao.selectQueueEntries(peer, gids: [gid])), [replacement]);
      expect(page.readAsBytesSync(), [1, 2, 3]);
    } finally {
      await pumpOperation(tester, peer.close());
    }
  });

  checkDialog('moving away and back invalidates the detail confirmation even when the same files return', (tester) async {
    final root = downloadSetting.downloadPath.value;
    await respond(tester,
        whileOpen: () => fixture.service.runWithGalleryDownloadPathChange(() async {
              downloadSetting.downloadPath.value = path.join(fixture.root.path, 'other');
              downloadSetting.downloadPath.value = root;
            }));
    await expectKept(tester, original, [1, 2, 3]);
  });

  for (final replaceRoot in [true, false]) {
    checkDialog('a detail confirmation cannot delete a replacement ${replaceRoot ? 'root' : 'album'} at the same path', (tester) async {
      final moved = path.join(fixture.root.path, 'previous');
      final directory = replaceRoot ? page.parent.parent : page.parent;
      final relative = path.relative(page.path, from: directory.path);
      await respond(tester, whileOpen: () async {
        directory.renameSync(moved);
        page.createSync(recursive: true);
        page.writeAsBytesSync([6, 7]);
      });
      await expectKept(tester, original, [6, 7]);
      expect(File(path.join(moved, relative)).readAsBytesSync(), [1, 2, 3]);
    }, skip: !Platform.isMacOS);
  }

  checkDialog('cancel keeps the ordinary download and its files', (tester) async {
    await respond(tester, accept: false);
    await expectKept(tester, original, [1, 2, 3]);
  });

  Future<void> addDependent(WidgetTester tester) async {
    await pumpOperation(
        tester,
        fixture.service.downloadGallery(GalleryDownloadRequest(
          gid: gid + 1,
          token: '0123456789',
          title: 'Updated',
          category: 'Manga',
          pageCount: 1,
          galleryUrl: 'https://example.invalid/update',
          oldVersionGalleryUrl: original.galleryUrl,
          publishTime: original.publishTime,
          downloadOriginalImage: false,
          group: original.group,
          tags: '',
        )));
    await pumpOperation(tester, fixture.service.pauseDownloadGalleryByGid(gid + 1));
  }

  checkDialog('a new dependent needs a new confirmation with its warning', (tester) async {
    await respond(tester, whileOpen: () => addDependent(tester));
    await expectKept(tester, original, [1, 2, 3]);
  });

  checkDialog('confirm removes only the displayed book after warning about its updating dependent', (tester) async {
    await addDependent(tester);
    await respond(tester, warning: true);
    expect(fixture.service.galleryDownloadInfos.keys, [gid + 1]);
    expect(await pumpOperation(tester, GalleryDao.selectGallery(gid)), isNull);
    expect(page.parent.existsSync(), isFalse);
  });

  checkDialog('archive deletion prepares its own action before the dialog opens', (tester) async {
    final previous = archiveDownloadService;
    final archives = _Archives();
    archiveDownloadService = archives;
    addTearDown(() => archiveDownloadService = previous);
    await respond(tester, type: DownloadPageGalleryType.archive, whileOpen: () async {
      expect(archives.prepared, gid);
      expect(archives.confirmed, isFalse);
    });
    expect(archives.confirmed, isTrue);
    await expectKept(tester, original, [1, 2, 3]);
  });
}

class _Archives extends ArchiveDownloadService {
  int? prepared;
  bool confirmed = false;

  @override
  Future<void> Function() prepareArchiveDeletion(int gid, {ArchiveDownloadedData? displayed}) {
    prepared = gid;
    return () async {
      confirmed = true;
    };
  }
}
