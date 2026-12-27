import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/pages/download_search/download_search_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(51, 3);
  late DownloadSearchLogic search;
  late GalleryDownloadInfo gallery;
  late _ReaderQueries queries;
  late ModalRoute<dynamic> source;

  setUp(() async {
    await fixture.install();
    // Reopen the fixture's temporary database with query counting and gates.
    await appDb.close();
    queries = _ReaderQueries();
    appDb = AppDb.forTesting(NativeDatabase(File('${pathService.tempDir.path}/db.sqlite')).interceptWith(queries));
    gallery = galleryDownloadService.galleryDownloadInfos[fixture.gid]!;
    readSetting.showThumbnails.value = false;
    search = DownloadSearchLogic();
    addTearDown(search.onDelete);
    await search.onInit();
    await search.search('Reader fixture');
    expect(search.state.galleries.single.download, same(gallery));
    expect(gallery.images, isNull);
  });

  Future<void> open() => search.goToGalleryReadPage(search.state.galleries.single, source);

  void check(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      await tester.pumpWidget(GetMaterialApp(
        navigatorObservers: [RouteDepartureObserver()],
        home: const Scaffold(),
        getPages: [GetPage(name: Routes.read, page: () => const ReadPage())],
      ));
      source = ModalRoute.of(tester.element(find.byType(Scaffold)))!;
      try {
        await body(tester);
      } finally {
        queries.releaseAll();
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  for (final duringImages in [true, false]) {
    check('clearing during the ${duringImages ? "page" : "progress"} read leaves only the cover', (tester) async {
      queries.holdImages = duringImages;
      final pending = open();
      await pumpUntil(tester, () => duringImages ? queries.images == 1 : queries.progress.length == 1);
      search.handleTapClearButton();
      queries.releaseAll();
      await pumpOperation(tester, pending);
      expect(Get.isRegistered<ReadPageLogic>(), isFalse);
      expect(gallery.imagesRetained, isFalse);
      expect(gallery.images, isNull);
      expect(gallery.coverImage?.path, '0.png');
      expect(queries.images, 1);
      expect(queries.progress, hasLength(duringImages ? 0 : 1));
    });
  }

  check('a failed progress read releases the prepared pages', (tester) async {
    final failed = expectLater(open(), throwsA(isA<StateError>()));
    await pumpUntil(tester, () => queries.progress.isNotEmpty);
    queries.progress.single.completeError(StateError('synthetic read failure'));
    await pumpOperation(tester, failed);
    expect(gallery.images, isNull);
    expect(gallery.imagesRetained, isFalse);
    expect(gallery.coverImage?.path, '0.png');
    expect(queries.images, 1);
  });

  check('a real refresh of an already resident book releases its new snapshot on cancel', (tester) async {
    await pumpOperation(tester, gallery.ensureImagesLoaded());
    final existing = gallery.images;
    expect(existing, hasLength(3));
    final pending = open();
    await pumpUntil(tester, () => queries.progress.isNotEmpty);
    expect(gallery.images, isNot(same(existing)));
    search.handleTapClearButton();
    queries.releaseAll();
    await pumpOperation(tester, pending);
    expect(gallery.images, isNull);
    expect(gallery.coverImage?.path, '0.png');
    expect(queries.images, 2); // One explicit read and one reader refresh.
  });

  check('a new input cancels navigation even before its search timer fires', (tester) async {
    final pending = open();
    await pumpUntil(tester, () => queries.progress.isNotEmpty);
    search.handleSearchFieldChanged('new input');
    queries.releaseAll();
    await pumpOperation(tester, pending);
    expect(Get.isRegistered<ReadPageLogic>(), isFalse);
    expect(gallery.imagesRetained, isFalse);
    expect(gallery.images, isNull);
    await tester.pump(const Duration(milliseconds: 300));
    expect(search.state.galleries, isEmpty);
  });

  check('another page can keep the images when the search closes', (tester) async {
    final pending = open();
    await pumpUntil(tester, () => queries.progress.isNotEmpty);
    await gallery.retainImages(owner: 'detail');
    final loaded = gallery.images;
    search.onDelete();
    queries.releaseAll();
    await pumpOperation(tester, pending);
    expect(gallery.images, same(loaded));
    expect(gallery.imageAtSync(2)?.path, '2.png');
    gallery.releaseImages(owner: 'detail');
    expect(gallery.images, isNull);
    expect(queries.images, 1);
  });

  for (final olderFirst in [true, false]) {
    check('two opens of one book hand the latest snapshot to the reader, older finishes first = $olderFirst', (tester) async {
      final first = open();
      await pumpUntil(tester, () => queries.progress.length == 1);
      final latest = open();
      await pumpUntil(tester, () => queries.progress.length == 2);
      final snapshot = gallery.images;
      expect(snapshot, hasLength(3));
      if (olderFirst) {
        queries.progress.first.complete();
        await pumpOperation(tester, first);
        expect(Get.isRegistered<ReadPageLogic>(), isFalse);
        expect(gallery.images, same(snapshot));
        expect(gallery.imagesRetained, isTrue);
      }
      queries.progress.last.complete();
      await pumpOperation(tester, latest);
      await pumpUntil(tester, () => Get.isRegistered<ReadPageLogic>() && Get.find<ReadPageLogic>().inited);
      if (!olderFirst) {
        queries.progress.first.complete();
        await pumpOperation(tester, first);
      }
      final reader = Get.find<ReadPageLogic>().state;
      expect(reader.currentDownload, same(gallery));
      expect(reader.readPageInfo.initialIndex, 2);
      expect(reader.readPageInfo.currentImageIndex, 2);
      expect(reader.images, same(snapshot));
      expect(gallery.imagesRetained, isTrue);
      expect(queries.images, 2);
      expect(queries.progress, hasLength(2));
      await tester.pump(const Duration(milliseconds: 400));
      Get.back<void>();
      await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
      await tester.pump(const Duration(milliseconds: 350));
      expect(gallery.imagesRetained, isFalse);
      expect(gallery.images, isNull);
      expect(gallery.coverImage?.path, '0.png');
    });
  }
}

class _ReaderQueries extends QueryInterceptor {
  bool holdImages = false;
  bool released = false;
  int images = 0;
  Completer<void>? imageGate;
  final progress = <Completer<void>>[];

  void releaseAll() {
    released = true;
    for (final gate in [if (imageGate != null) imageGate!, ...progress]) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final rows = await executor.runSelect(statement, args);
    if (rows.firstOrNull?.containsKey('serialNo') == true) {
      images++;
      if (holdImages && !released) {
        imageGate = Completer<void>();
        await imageGate!.future;
      }
    } else if (args.firstOrNull == ConfigEnum.readIndexRecord.key && statement.contains('sub_config_key IN')) {
      final gate = Completer<void>();
      progress.add(gate);
      if (!released) {
        await gate.future;
      }
    }
    return rows;
  }
}
