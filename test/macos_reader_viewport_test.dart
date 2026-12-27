import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

const _gid = 42;
const _count = 6;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(_gid, _count);
  setUp(fixture.install);

  const viewportRecord = 'viewport-fixture';
  const wide = 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGNwaGAAIgAFxwGBqQSOFQAAAABJRU5ErkJggg==';
  const portrait = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAACCAIAAAAW4yFwAAAADklEQVR4nGNwaGBgAGIABogBgTtKJFYAAAAASUVORK5CYII=';
  const tall = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAAECAIAAADAusJtAAAADklEQVR4nGNwaGBgQMIAGRADAUKpD+IAAAAASUVORK5CYII=';

  void setImage(int index, String png) {
    File(p.join(pathService.appDocDir!.path, fixture.images[index].path!)).writeAsBytesSync(base64Decode(png));
  }

  Future<void> startLibrary(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 400);
    addTearDown(tester.view.reset);
    readSetting.imageSpace.value = 20;
    readSetting.preloadDistanceLocal.value = 6;
    readSetting.showThumbnails.value = false;
    await tester.pumpWidget(GetMaterialApp(home: const Scaffold(), getPages: [GetPage(name: '/read', page: () => const ReadPage())]));
  }

  Future<String?> stored(WidgetTester tester) =>
      pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: viewportRecord));

  Future<ReadPageLogic> openPages(WidgetTester tester, ReadDirection direction, {int? index, int count = _count}) async {
    readSetting.readDirection.value = direction;
    final info = ReadPageInfo(
      mode: ReadMode.archive,
      gid: _gid,
      galleryTitle: 'Viewport fixture',
      initialIndex: index ?? int.tryParse(await stored(tester) ?? '') ?? 0,
      pageCount: count,
      images: fixture.images.take(count).toList(),
      readProgressRecordStorageKey: viewportRecord,
      useSuperResolution: false,
    );
    Get.toNamed<void>('/read', arguments: info);
    await pumpUntil(tester, () => Get.isRegistered<ReadPageLogic>() && Get.find<ReadPageLogic>().inited);
    return Get.find<ReadPageLogic>();
  }

  Future<void> closePages(WidgetTester tester) async {
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> showImages(WidgetTester tester) async {
    // Allow the image's fitted layout and fade-in to paint before moving the clock to a checkpoint.
    for (int frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> checkpoint(WidgetTester tester, int? index) async {
    await showImages(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(await stored(tester), index?.toString());
  }

  void testReader(String description, Future<void> Function(WidgetTester) body) {
    testWidgets(description, (tester) async {
      await startLibrary(tester);
      try {
        await body(tester);
      } finally {
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  for (final direction in [ReadDirection.top2bottomList, ReadDirection.left2rightList, ReadDirection.right2leftList]) {
    testReader('$direction uses the decoded last edge and replaces it on a backward scroll', (tester) async {
      for (int i = 0; i < _count; i++) {
        setImage(i, direction == ReadDirection.top2bottomList ? wide : portrait);
      }
      final reader = await openPages(tester, direction, index: 4);
      await pumpUntil(tester, () => reader.state.imageContainerSizes.every((size) => size != null));
      await showImages(tester);
      final list = reader.layoutLogic as ListLayoutLogicMixin;
      expect(find.descendant(of: find.byType(ReadPage), matching: find.byType(ScrollablePositionedList)), findsOneWidget);
      final position = list.scrollOffsetController.position;
      expect(position.viewportDimension, 400);
      for (final (edge, expected) in [(1.20, 3), (1.15, 3), (1.0025, 4), (1.0, 5), (1.15, 3)]) {
        position.jumpTo(position.maxScrollExtent - (edge - 1) * position.viewportDimension);
        await tester.pump();
        await tester.pump();
        final visible = list.getCurrentVisibleItems();
        expect(visible.last.index, 5);
        expect(visible.last.itemTrailingEdge, closeTo(edge, .002));
        if (edge != 1) {
          expect(visible.first.index, expected);
        }
        await checkpoint(tester, expected);
      }
      await closePages(tester);
      final reopened = await openPages(tester, direction);
      expect(reopened.state.readPageInfo.initialIndex, 3);
      await closePages(tester);
    });
  }

  for (final direction in [ReadDirection.top2bottomList, ReadDirection.right2leftList]) {
    testReader('zooming a long final strip in $direction measures its painted reading end', (tester) async {
      final vertical = direction == ReadDirection.top2bottomList;
      setImage(1, vertical ? tall : wide);
      final reader = await openPages(tester, direction, count: 2);
      await pumpUntil(tester, () => reader.state.imageContainerSizes.every((size) => size != null));
      await checkpoint(tester, 0);
      final list = reader.layoutLogic as ListLayoutLogicMixin;
      final zoom = vertical ? (list as VerticalListLayoutLogic).state.photoViewController : (list as HorizontalListLayoutLogic).state.photoViewController;
      final position = list.scrollOffsetController.position;
      position.jumpTo(position.maxScrollExtent - 60);
      await tester.pump();
      expect(list.getCurrentVisibleItems().single.itemTrailingEdge, closeTo(1.15, .002));
      await checkpoint(tester, 0);

      // At 2x, the list itself can be at the end while the image's trailing edge remains outside the reader.
      zoom.scale = 2;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(list.getCurrentVisibleItems().single.itemTrailingEdge, closeTo(1, .002));
      await checkpoint(tester, 0);
      zoom.position = Offset(vertical ? -200 : 200, -200);
      await tester.pump();
      await tester.pump();
      await checkpoint(tester, 1);
      await closePages(tester);
    });
  }

  testReader('closing during continuous scrolling cannot stop automatic turns in the next reader', (tester) async {
    final first = await openPages(tester, ReadDirection.top2bottomList, index: 0);
    await pumpUntil(tester, () => first.state.imageContainerSizes[0] != null);
    await showImages(tester);
    final list = first.layoutLogic as VerticalListLayoutLogic;
    readSetting.autoModeStyle.value = AutoModeStyle.scroll;
    readSetting.autoModeInterval.value = 1;
    first.toggleMenu();
    first.enterAutoMode();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(list.scrollOffsetController.position.pixels, greaterThan(0));
    expect(first.state.autoMode, isTrue);
    var lateUpdates = 0;
    first.addListenerId(first.autoModeId, () {
      if (first.isClosed) {
        lateUpdates++;
      }
    });
    await closePages(tester);
    expect(list.isClosed, isTrue);

    final next = await openPages(tester, ReadDirection.right2leftList, index: 0);
    await pumpUntil(tester, () => next.state.imageContainerSizes[0] != null);
    await showImages(tester);
    readSetting.autoModeStyle.value = AutoModeStyle.turnPage;
    readSetting.autoModeInterval.value = 10;
    next.toggleMenu();
    next.enterAutoMode();
    await tester.pump(const Duration(seconds: 6));
    expect(lateUpdates, 0);
    expect(next.state.autoMode, isTrue);
    expect(next.layoutLogic.autoModeTimer!.isActive, isTrue);
    await closePages(tester);
  });

  testReader('the first decoded strip can follow a loading first page without moving the thumbnail anchor', (tester) async {
    setImage(0, wide);
    setImage(1, wide);
    fixture.images[0].downloadStatus = DownloadStatus.paused;
    final reader = await openPages(tester, ReadDirection.top2bottomList, count: 4);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 1);
    expect(reader.state.visibleImageIndices.value, [0, 1]);
    await checkpoint(tester, 1);
    fixture.images[0].downloadStatus = DownloadStatus.downloaded;
    galleryDownloadService.update(['${galleryDownloadService.downloadImageId}::$_gid::0']);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 0);
    await checkpoint(tester, 0);
    expect(reader.state.visibleImageIndices.value, [0, 1]);
    await closePages(tester);
  });

  testReader('fit-width paging waits for the actual bottom of a tall last original', (tester) async {
    setImage(1, tall);
    final reader = await openPages(tester, ReadDirection.left2rightSinglePageFitWidth, count: 2);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    await checkpoint(tester, 0);
    reader.jump2ImageIndex(1);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[1] != null);
    await showImages(tester);
    final lastPage = find.byWidgetPredicate((widget) => widget is ReaderPageRegion && widget.index == 1);
    final scroll = Scrollable.of(tester.element(lastPage), axis: Axis.vertical).position;
    expect(scroll.viewportDimension, 400);
    expect(scroll.maxScrollExtent, 1200);
    scroll.jumpTo(scroll.maxScrollExtent - 60);
    await checkpoint(tester, 0);
    scroll.jumpTo(scroll.maxScrollExtent);
    await checkpoint(tester, 1);
    await closePages(tester);
  });

  testReader('a stationary spread checkpoints only decoded originals and reopens on the final pair', (tester) async {
    fixture.images[0].downloadStatus = DownloadStatus.paused;
    fixture.images[3].downloadStatus = DownloadStatus.paused;
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, count: 4);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 1);
    expect(reader.state.visibleImageIndices.value, [0, 1]);
    await checkpoint(tester, 1);
    reader.jump2ImageIndex(3);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 2);
    await checkpoint(tester, 2);
    fixture.images[3].downloadStatus = DownloadStatus.downloaded;
    galleryDownloadService.update(['${galleryDownloadService.downloadImageId}::$_gid::3']);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 3);
    await checkpoint(tester, 3);
    expect(reader.state.visibleImageIndices.value, [2, 3]);
    await closePages(tester);

    final reopened = await openPages(tester, ReadDirection.right2leftDoubleColumn, count: 4);
    expect(reopened.state.readPageInfo.initialIndex, 3);
    await pumpUntil(tester, () => reopened.state.imageContainerSizes[3] != null);
    await showImages(tester);
    final spread = reopened.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    expect(spread.computeImagesInPageIndex(spread.state.pageController.page!.round()), [2, 3]);
    reopened.toggleDisplayFirstPageAlone();
    await pumpUntil(tester, () => spread.state.pageController.page == 2);
    expect(spread.computeImagesInPageIndex(2), [3]);
    reopened.toggleDisplayFirstPageAlone();
    await pumpUntil(tester, () => spread.state.pageController.page == 1);
    reopened.jump2ImageIndex(0);
    await pumpUntil(tester, () => reopened.state.readPageInfo.currentImageIndex == 1);
    await checkpoint(tester, 1);
    await closePages(tester);
    await pumpOperation(tester, readProgressService.deleteReadProgress(viewportRecord));
    expect(await stored(tester), isNull);
  });

  testReader('visiting a single-page placeholder leaves no record until its first decoded frame', (tester) async {
    fixture.images[0].downloadStatus = DownloadStatus.paused;
    final reader = await openPages(tester, ReadDirection.left2rightSinglePage, count: 1);
    await pumpUntil(tester, () => find.byIcon(Icons.pause_circle_outline).evaluate().isNotEmpty);
    await checkpoint(tester, null);
    fixture.images[0].downloadStatus = DownloadStatus.downloaded;
    galleryDownloadService.update(['${galleryDownloadService.downloadImageId}::$_gid::0']);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    await tester.pump();
    await checkpoint(tester, 0);
    // A second window can remove a row between checkpoints. The active
    // reader still reports the page it is reading at the next checkpoint.
    await pumpOperation(tester, readProgressService.deleteReadProgress(viewportRecord));
    expect(await stored(tester), isNull);
    await checkpoint(tester, 0);
    await closePages(tester);
  });

  testReader('returning to a previously used spread layout keeps the last original reached in single-page mode', (tester) async {
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    await showImages(tester);
    readSetting.readDirection.value = ReadDirection.right2leftSinglePage;
    await pumpUntil(tester, () => Get.isRegistered<HorizontalPageLayoutLogic>() && (reader.layoutLogic as HorizontalPageLayoutLogic).pageController.hasClients);
    reader.jump2ImageIndex(5);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[5] != null && reader.state.readPageInfo.currentImageIndex == 5);
    await checkpoint(tester, 5);
    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    expect(spread.computeImagesInPageIndex(spread.state.pageController.page!.round()), [4, 5]);
    await checkpoint(tester, 5);
    reader.jump2ImageIndex(2);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 2 && reader.state.imageContainerSizes[2] != null);
    await showImages(tester);
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    await showImages(tester);
    expect((reader.layoutLogic as HorizontalPageLayoutLogic).pageController.page, 2);
    await closePages(tester);
  });

  testReader('returning to spreads picks up a cover setting changed in single-page mode', (tester) async {
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, index: 5);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[5] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    expect(spread.state.pageCount, 3);
    readSetting.readDirection.value = ReadDirection.right2leftSinglePage;
    await pumpUntil(tester, () => !spread.state.pageController.hasClients && reader.state.imageContainerSizes[5] != null);
    readSetting.displayFirstPageAlone.value = true;
    await pumpUntil(tester, () => reader.state.displayFirstPageAlone);
    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    await pumpUntil(tester, () => spread.state.pageController.hasClients && reader.state.imageContainerSizes[5] != null);
    await showImages(tester);
    expect(spread.state.pageCount, 4);
    expect(spread.state.pageController.page, 3);
    expect(reader.state.visibleImageIndices.value, [5]);
    await closePages(tester);
  });

  testReader('splitting a pair keeps the selected loading original despite invalid follow-up jumps', (tester) async {
    fixture.images[3].downloadStatus = DownloadStatus.paused;
    final reader = await openPages(tester, ReadDirection.left2rightDoubleColumn, index: 2);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[2] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    await spread.jump2ImageIndex(3);
    await spread.jump2ImageIndex(-1);
    await spread.scroll2ImageIndex(_count);
    expect(reader.state.readPageInfo.currentImageIndex, 2);
    reader.toggleDisplayFirstPageAlone();
    await showImages(tester);
    expect(reader.state.visibleImageIndices.value, [3, 4]);
    await closePages(tester);
  });

  testReader('a newer jump wins over a cover reflow queued in the same frame', (tester) async {
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, index: 5);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[5] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    expect(reader.state.readPageInfo.currentImageIndex, 5);
    reader.toggleDisplayFirstPageAlone();
    await spread.jump2ImageIndex(0);
    await showImages(tester);
    expect(spread.state.pageCount, 4);
    expect(spread.state.pageController.page, 0);
    expect(reader.state.visibleImageIndices.value, [0]);
    await closePages(tester);
  });

  testReader('a decoded portrait replaces a stale landscape flag and rejoins the preceding original', (tester) async {
    setImage(3, portrait);
    await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.isSpreadPage, subConfigKey: viewportRecord, value: '[0,0,0,1]'));
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, index: 3);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[3] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    expect(spread.state.pageCount, 3);
    expect(spread.state.pageController.page, 1);
    expect(reader.state.visibleImageIndices.value, [2, 3]);
    final flags = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.isSpreadPage, subConfigKey: viewportRecord));
    expect(flags, '[0,0,0,0,0,0]');
    await closePages(tester);
  });

  testReader('late spread discovery preserves a newly requested original even before the next paint', (tester) async {
    final reader = await openPages(tester, ReadDirection.left2rightDoubleColumn);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    await spread.jump2ImageIndex(4);
    // A preloaded image reveals its landscape dimensions before the jumped-to frame paints.
    await pumpOperation(tester, spread.updateSpreadPage(1));
    await showImages(tester);
    expect(spread.computeImagesInPageIndex(spread.state.pageController.page!.round()), contains(4));
    await closePages(tester);
  });

  testReader('an animated page turn still reaches its original when an earlier spread changes mid-turn', (tester) async {
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, index: 2);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[2] != null);
    await showImages(tester);
    final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    final turn = spread.scroll2ImageIndex(4, const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(spread.state.pageController.page, allOf(greaterThan(1), lessThan(2)));
    await pumpOperation(tester, spread.updateSpreadPage(1));
    await tester.pump(const Duration(seconds: 1));
    await turn;
    await showImages(tester);
    expect(reader.state.visibleImageIndices.value, [4, 5]);
    await closePages(tester);
  });

  for (final (startIndex, action) in [(3, 'opening'), (2, 'selecting')]) {
    testReader('$action a loading original in an RTL spread keeps it on screen when it becomes a landscape page', (tester) async {
      setImage(3, wide);
      fixture.images[3].downloadStatus = DownloadStatus.paused;
      final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, index: startIndex);
      await pumpUntil(tester, () => reader.state.imageContainerSizes[2] != null);
      final spread = reader.layoutLogic as HorizontalDoubleColumnLayoutLogic;
      await checkpoint(tester, 2);
      expect(reader.state.visibleImageIndices.value, [2, 3]);
      if (startIndex != 3) {
        await spread.jump2ImageIndex(3);
      }
      fixture.images[3].downloadStatus = DownloadStatus.downloaded;
      galleryDownloadService.update(['${galleryDownloadService.downloadImageId}::$_gid::3']);
      await pumpUntil(tester, () => spread.state.isSpreadPage[3]);
      await showImages(tester);
      expect(reader.state.visibleImageIndices.value, [3]);
      await checkpoint(tester, 3);
      await closePages(tester);
    });
  }

  testReader('late image sizes outside the book or after close cannot reflow a spread', (tester) async {
    final reader = await openPages(tester, ReadDirection.right2leftDoubleColumn, count: 4);
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null);
    final view = tester.widget<HorizontalDoubleColumnLayout>(find.byType(HorizontalDoubleColumnLayout));
    const landscape = Size(2, 1);
    view.onImageSized(-1, landscape);
    view.onImageSized(4, landscape);
    await tester.pump();
    expect(view.state.pageCount, 2);
    await closePages(tester);
    view.onImageSized(0, landscape);
    await tester.pump();
    expect(view.state.isSpreadPage[0], isFalse);
  });

  testReader('closing a reader releases its visible pages and rejects a late layout result after reopening', (tester) async {
    final first = await openPages(tester, ReadDirection.right2leftDoubleColumn, count: 4);
    final visible = first.state.visibleImageIndices;
    var notifications = 0;
    void onVisible() => notifications++;
    visible.addListener(onVisible);
    // The last original has decoded in the next spread while only the first pair is painted.
    await pumpUntil(tester, () => first.state.imageContainerSizes[3] != null);
    final spread = first.layoutLogic as HorizontalDoubleColumnLayoutLogic;
    await checkpoint(tester, 0);
    expect(visible.value, [0, 1]);
    await closePages(tester);
    final atClose = notifications;

    final next = await openPages(tester, ReadDirection.right2leftSinglePage, index: 1, count: 2);
    await spread.updateSpreadPage(3);
    expect(spread.state.isSpreadPage[3], isFalse);
    await pumpUntil(tester, () => next.state.imageContainerSizes[1] != null);
    await checkpoint(tester, 1);
    expect(next.state.visibleImageIndices.value, [1]);
    expect(notifications, atClose);
    expect(() => visible.addListener(onVisible), throwsFlutterError);
    expect(first.toggleDeviceOrientationLister.disposed, isTrue);
    await closePages(tester);
    await pumpOperation(tester, readProgressService.deleteReadProgress(viewportRecord));
    await tester.pump(const Duration(seconds: 5));
    expect(await stored(tester), isNull);
  });
}
