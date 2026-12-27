import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/download/download_badges.dart';
import 'package:jhentai/src/pages/download/grid/mixin/grid_download_page_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/download_page_placeholder.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;

import 'fixtures/pump_io.dart';

const _gid = 71;
const _gallery = SuperResolutionType.gallery;
const _archive = SuperResolutionType.archive;
const _running = SuperResolutionStatus.running;
const _paused = SuperResolutionStatus.paused;
const _done = SuperResolutionStatus.success;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final previousService = superResolutionService;
    final previousDownloads = galleryDownloadService;
    final previousNoImages = advancedSetting.inNoImageMode.value;
    superResolutionService = Get.put(SuperResolutionService(), permanent: true);
    galleryDownloadService = Get.put(GalleryDownloadService(), permanent: true);
    advancedSetting.inNoImageMode.value = true;
    addTearDown(() async {
      await Get.delete<HorizontalPageLayoutLogic>(force: true);
      await Get.delete<ReadPageLogic>(force: true);
      galleryDownloadService.galleryDownloadInfos.clear();
      await galleryDownloadService.shutdown();
      Get.reset();
      superResolutionService = previousService;
      galleryDownloadService = previousDownloads;
      advancedSetting.inNoImageMode.value = previousNoImages;
    });
  });

  for (final grid in [false, true]) {
    testWidgets('${grid ? 'grid' : 'list'} badges follow task type, progress and replacement notifications', (tester) async {
      Future<void> show(SuperResolutionType type, {int gid = _gid, bool original = true}) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: grid
                  ? GridGallery(
                      title: 'Fixture',
                      widget: const SizedBox.expand(),
                      parseFromBot: false,
                      isOriginal: original,
                      gid: gid,
                      superResolutionType: type,
                    )
                  : Builder(builder: (context) => Row(children: downloadBadges(context, gid: gid, type: type, isOriginal: original))),
            ),
          ));
      Container badge(String label) {
        final text = tester.widget<Text>(find.text(label));
        return tester.widget<Container>(find.byWidgetPredicate((w) => w is Container && w.child == text));
      }

      final tasks = superResolutionService.superResolutionInfoTable;
      tasks.put(_gid, _archive, SuperResolutionInfo(_archive, _paused, [_done, _paused]));
      await show(_gallery);
      expect(find.text('AI'), findsNothing);
      expect(tester.widget<Text>(find.text('original'.tr)).style!.fontWeight, grid ? isNull : FontWeight.bold);
      await show(_archive);
      expect(tester.widget<Text>(find.text('AI')).style!.decoration, TextDecoration.lineThrough);
      expect((badge('AI').decoration as BoxDecoration).shape, BoxShape.rectangle);
      expect(badge('original'.tr).margin, grid ? isNull : const EdgeInsets.only(right: 8));
      expect(tester.getCenter(find.text('AI')).dx < tester.getCenter(find.text('original'.tr)).dx, grid);

      final pages = [_done, _running, _paused, _done];
      tasks.put(_gid, _gallery, SuperResolutionInfo(_gallery, _running, pages));
      await show(_gallery);
      expect(find.text('AI(2/4)'), findsOneWidget);
      pages[1] = _done;
      superResolutionService.update(['${SuperResolutionService.superResolutionId}::$_gid']);
      await tester.pump();
      expect(find.text('AI(3/4)'), findsOneWidget);
      tasks.put(_gid, _gallery, SuperResolutionInfo(_gallery, _done, [_done]));
      superResolutionService.update(['${SuperResolutionService.superResolutionId}::$_gid']);
      await tester.pump();
      final finished = badge('AI');
      final decoration = finished.decoration as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
      expect(decoration.borderRadius, isNull);
      expect(decoration.color, grid ? isNotNull : isNull);
      expect(finished.padding, EdgeInsets.symmetric(horizontal: grid ? 2 : 4));
      expect((finished.child as Text).style!.decoration, isNull);

      await show(_gallery, gid: 72, original: false);
      expect(find.text('original'.tr), findsNothing);
      expect(find.text('AI'), findsNothing);
      tasks.put(72, _gallery, SuperResolutionInfo(_gallery, _running, []));
      superResolutionService.update(['${SuperResolutionService.superResolutionId}::72']);
      await tester.pump();
      expect(find.text('AI(0/0)'), findsOneWidget);
      tasks.remove(72, _gallery);
      superResolutionService.update(['${SuperResolutionService.superResolutionId}::72']);
      await tester.pump();
      expect(find.text('AI(0/0)'), findsNothing);
    });
  }

  for (final mode in [ReadMode.archive, ReadMode.downloaded]) {
    testWidgets('${mode.name} reader checks task type and the whole page mapping on every image update', (tester) async {
      final type = mode == ReadMode.archive ? _archive : _gallery;
      final other = type == _archive ? _gallery : _archive;
      final tasks = superResolutionService.superResolutionInfoTable;
      tasks.put(_gid, other, SuperResolutionInfo(other, _done, [_done, _done]));
      final reader = _openReader(mode);
      final source = reader.state.images[1]!;
      GalleryImage displayed() => tester.widget<EHImage>(find.byType(EHImage)).galleryImage;
      await _showPage(tester, 1);
      expect(displayed(), same(source));
      for (final info in [
        SuperResolutionInfo(type, _done, []),
        SuperResolutionInfo(type, _done, [_done]),
        SuperResolutionInfo(type, _done, [_done, _done, _done]),
        SuperResolutionInfo(other, _done, [_done, _done]),
        SuperResolutionInfo(type, _running, [_done, _running]),
      ]) {
        tasks.put(_gid, type, info);
        superResolutionService.update(['${SuperResolutionService.superResolutionImageId}::$_gid::1']);
        await tester.pump();
        expect(displayed(), same(source));
      }

      tasks.put(_gid, type, SuperResolutionInfo(type, _paused, [_paused, _done]));
      superResolutionService.update(['${SuperResolutionService.superResolutionImageId}::$_gid::1']);
      await tester.pump();
      expect(displayed().path, p.join('pages', 'super_resolution', '1.png'));
      expect(source.path, p.join('pages', '1.jpg'));
      expect(reader.getSuperResolutionProgress(), '(1/2)');
      reader.state.useSuperResolution = false;
      await _showPage(tester, 1);
      expect(displayed(), same(source));
      reader.state.useSuperResolution = true;
      if (mode == ReadMode.downloaded) {
        galleryDownloadService.galleryDownloadInfos[_gid] = _Pages();
        await _showPage(tester, 1);
        expect(find.byType(DownloadPagePlaceholder), findsOneWidget);
        expect(reader.getSuperResolutionProgress(), isEmpty);
      }
    });
  }

  testWidgets('invalid IDs, missing local paths and absent pages never choose an enhanced or network image', (tester) async {
    final reader = _openReader(ReadMode.archive);
    final page = reader.state.readPageInfo;
    final original = reader.state.images[1]!;
    for (final gid in [null, -1, 0, _gid]) {
      page.gid = gid;
      if (gid != null) {
        superResolutionService.superResolutionInfoTable.put(gid, _archive, SuperResolutionInfo(_archive, _done, [_done, _done]));
      }
      if (gid == _gid) {
        page.mode = ReadMode.local;
      }
      await _showPage(tester, 1);
      expect(tester.widget<EHImage>(find.byType(EHImage)).galleryImage, same(original));
      expect(reader.getSuperResolutionProgress(), isEmpty);
    }
    page.mode = ReadMode.archive;
    for (final path in [null, '', '  ']) {
      original.path = path;
      await _showPage(tester, 1);
      expect(find.byType(EHImage), findsNothing);
      expect(find.byType(DownloadPagePlaceholder), findsOneWidget);
    }
    reader.state.images = [null, null];
    await _showPage(tester, 1);
    expect(find.byType(DownloadPagePlaceholder), findsOneWidget);
    reader.state.images.removeLast();
    await _showPage(tester, 1);
    expect(find.byType(DownloadPagePlaceholder), findsOneWidget);
    for (final index in [-1, 2]) {
      await _showPage(tester, index);
      expect(find.byType(EHImage), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing enhanced file still decodes the original page', (tester) async {
    final reader = _openReader(ReadMode.archive);
    final original = reader.state.images.first!;
    final previousPath = pathService;
    final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('jhentai-badges-')))!;
    addTearDown(() async {
      pathService = previousPath;
      await root.delete(recursive: true);
    });
    pathService = PathService()..appDocDir = root;
    await tester.runAsync(() async {
      final file = File(p.join(root.path, original.path!));
      await file.parent.create();
      await file.writeAsBytes(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg=='));
    });
    advancedSetting.inNoImageMode.value = false;
    superResolutionService.superResolutionInfoTable.put(_gid, _archive, SuperResolutionInfo(_archive, _done, [_done, _done]));
    await _showPage(tester, 0);
    expect(tester.widget<EHImage>(find.byType(EHImage).first).galleryImage.path, p.join('pages', 'super_resolution', '0.png'));
    await pumpUntil(tester, () => find.byType(ExtendedRawImage).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(tester.widget<EHImage>(find.byType(EHImage).last).galleryImage, same(original));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

ReadPageLogic _openReader(ReadMode mode) {
  final pages = _Pages();
  if (mode == ReadMode.downloaded) {
    galleryDownloadService.galleryDownloadInfos[_gid] = pages;
  }
  final reader = Get.put<ReadPageLogic>(
      _Reader(ReadPageInfo(
        mode: mode,
        gid: _gid,
        downloadGallery: mode == ReadMode.downloaded ? pages : null,
        galleryTitle: 'Fixture',
        initialIndex: 0,
        pageCount: pages.pageCount,
        readProgressRecordStorageKey: 'fixture',
        images: pages.images,
        useSuperResolution: true,
      )),
      permanent: true);
  reader.state.imageContainerSizes.fillRange(0, pages.pageCount, const Size(100, 100));
  return reader;
}

Future<void> _showPage(WidgetTester tester, int index) {
  final layout = HorizontalPageLayout();
  return tester.pumpWidget(MaterialApp(home: Center(child: Builder(builder: (context) => layout.buildItemInLocalMode(context, index)))));
}

class _Reader extends ReadPageLogic {
  _Reader(ReadPageInfo page) : super(readPageInfo: page);

  @override
  void onReady() {}

  @override
  void onClose() {
    executor.close();
    state.dispose();
  }
}

class _Pages extends Fake implements GalleryDownloadInfo {
  @override
  int get gid => _gid;

  @override
  final List<GalleryImage> images = [
    for (int i = 0; i < 2; i++) GalleryImage(url: '', path: p.join('pages', '$i.jpg'), downloadStatus: DownloadStatus.downloaded)
  ];

  @override
  int get pageCount => images.length;

  @override
  Future<void> retainImages({required String owner}) async {}
}
