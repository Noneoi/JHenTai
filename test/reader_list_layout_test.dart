import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

void main() {
  const vertical = ReadDirection.top2bottomList;
  const rtl = ReadDirection.right2leftList;
  const ltr = ReadDirection.left2rightList;
  const tick = Duration(milliseconds: 500);

  _Reader open(ReadDirection direction, {int count = 9}) {
    final previous = readSetting;
    readSetting = ReadSetting();
    readSetting.readDirection.value = direction;
    readSetting.enablePageTurnAnime.value = false;
    readSetting.autoModeInterval.value = 0.5;
    final reader = _Reader(count);
    Get.put<ReadPageLogic>(reader);
    Get.put(HorizontalListLayoutLogic());
    Get.put(VerticalListLayoutLogic());
    addTearDown(() async {
      await Get.delete<HorizontalListLayoutLogic>(force: true);
      await Get.delete<VerticalListLayoutLogic>(force: true);
      await Get.delete<ReadPageLogic>(force: true);
      readSetting = previous;
    });
    return reader;
  }

  for (final direction in [ltr, rtl, vertical]) {
    testWidgets('$direction turns from the visible originals once and aligns a clipped leading image', (tester) async {
      final reader = open(direction);
      final position = await _showList(tester, reader);
      final forward = direction == rtl ? reader.toLeft : reader.toRight;
      final backward = direction == rtl ? reader.toRight : reader.toLeft;
      // Two complete images and half a third. Only the vertical layout advances to the third.
      forward();
      expect(reader.visibleReads, 1);
      expect(reader.thumbnailTargets, [direction == vertical ? 2 : 1]);
      await tester.pumpAndSettle();
      expect(position.pixels, direction == vertical ? 200 : 100);

      position.jumpTo(125);
      await tester.pumpAndSettle();
      backward();
      await tester.pumpAndSettle();
      expect(position.pixels, 100);
      backward();
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      backward();
      reader.list.onWheelScroll(false);
      expect(reader.boundaries, [false, false]);
      expect(reader.thumbnailTargets, [direction == vertical ? 2 : 1, 1, 0]);
    });

    testWidgets('$direction uses the actual viewport for adaptive and animated screen turns', (tester) async {
      final reader = open(direction);
      readSetting.enableImmersiveMode.value = false;
      final position = await _showList(tester, reader, extent: 600, padding: const EdgeInsets.only(top: 20, bottom: 10));
      reader.toNext();
      await tester.pumpAndSettle();
      final first = direction == vertical ? 220 : 250;
      expect(position.pixels, first);
      readSetting.enableImmersiveMode.value = true;
      readSetting.enablePageTurnAnime.value = true;
      readSetting.turnPageMode.value = TurnPageMode.screen;
      reader.toNext();
      await tester.pumpAndSettle();
      expect(position.pixels, first + (direction == vertical ? 240 : 250));
      reader.toPrev();
      await tester.pumpAndSettle();
      expect(position.pixels, first);
      expect(reader.thumbnailTargets, isEmpty);
    });
  }

  testWidgets('a complete vertical image advances past its trailing edge and jumps keep original indices', (tester) async {
    final reader = open(vertical);
    readSetting.turnPageMode.value = TurnPageMode.image;
    final position = await _showList(tester, reader, extent: 125);
    reader.toNext();
    await tester.pumpAndSettle();
    expect(position.pixels, 250);
    reader.jump2ImageIndex(4);
    await tester.pumpAndSettle();
    expect(position.pixels, 500);
    reader.list.scroll2ImageIndex(3, Duration.zero);
    await tester.pumpAndSettle();
    expect(position.pixels, 375);
    reader.jump2ImageIndex(-1);
    reader.list.scroll2ImageIndex(9);
    expect(reader.thumbnailTargets, [2, 4]);
    expect(position.pixels, 375);
  });

  testWidgets('an empty list ignores wheel, turn and bookmark requests and finishes auto mode', (tester) async {
    final reader = open(rtl, count: 0);
    await _showList(tester, reader);
    for (final style in AutoModeStyle.values) {
      readSetting.autoModeStyle.value = style;
      reader.enterAutoMode();
      expect(reader.state.autoMode, isFalse);
      reader.list.onWheelScroll(true);
      reader.toNext();
      reader.jump2ImageIndex(0);
    }
    expect(reader.boundaries, isEmpty);
    expect(reader.thumbnailTargets, isEmpty);
    expect(reader.list.autoModeTimer, isNull);
  });

  testWidgets('vertical width changes invalidate fitted sizes only until the controller closes', (tester) async {
    final reader = open(vertical);
    reader.state.displayRegionSize = const Size(400, 300);
    const fitted = Size(120, 240);
    for (final ratio in [readSetting.imageRegionWidthRatio, readSetting.portraitImageRegionWidthRatio, readSetting.landscapeImageRegionWidthRatio]) {
      reader.state.imageContainerSizes[0] = fitted;
      expect(reader.list.getPlaceHolderSize(0), fitted);
      ratio.value = 75;
      await tester.pump();
      expect(reader.state.imageContainerSizes[0], isNull);
    }
    expect(reader.list.getPlaceHolderSize(0), const Size(300, 150));
    await Get.delete<VerticalListLayoutLogic>(force: true);
    reader.state.imageContainerSizes[0] = fitted;
    readSetting.imageRegionWidthRatio.value = 90;
    await tester.pump();
    expect(reader.state.imageContainerSizes[0], fitted);
  });

  testWidgets('a detached list forgets its old viewport and a closed controller releases its zoom stream', (tester) async {
    final reader = open(vertical);
    final list = reader.list;
    reader.jump2ImageIndex(2);
    await _showList(tester, reader);
    reader.enterAutoMode();
    final timer = list.autoModeTimer!;
    await tester.pumpWidget(const SizedBox.shrink());
    reader.jump2ImageIndex(3);
    reader.toPrev();
    reader.toNext();
    expect(list.getCurrentVisibleItems(), isEmpty);
    expect(reader.thumbnailTargets, isEmpty);
    expect(reader.boundaries, isEmpty);
    final zoomClosed = list.state.photoViewController.outputStateStream.isEmpty;
    await Get.delete<VerticalListLayoutLogic>(force: true);
    expect(await zoomClosed, isTrue);
    expect(timer.isActive, isFalse);
    expect(reader.state.autoMode, isFalse);
    await tester.pump(tick);
  });

  testWidgets('restarting timed turns cancels the old timer and stops at the end without changing books', (tester) async {
    final reader = open(ltr);
    final position = await _showList(tester, reader);
    reader.enterAutoMode();
    final first = reader.list.autoModeTimer!;
    reader.enterAutoMode();
    expect(first.isActive, isFalse);
    reader.visibleReads = 0;
    await tester.pump(tick);
    expect(reader.visibleReads, 1);
    await tester.pumpAndSettle();
    expect(reader.thumbnailTargets, [1]);

    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.pump(tick);
    expect(reader.state.autoMode, isFalse);
    expect(reader.boundaries, isEmpty);
    reader.toNext();
    expect(reader.boundaries, [true]);
  });

  testWidgets('stopping a continuous scroll cannot close a subsequent timer or keep moving the list', (tester) async {
    final reader = open(rtl);
    final position = await _showList(tester, reader);
    readSetting.autoModeStyle.value = AutoModeStyle.scroll;
    reader.enterAutoMode();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final stoppedAt = position.pixels;
    expect(stoppedAt, greaterThan(0));
    reader.closeAutoMode();
    readSetting.autoModeStyle.value = AutoModeStyle.turnPage;
    reader.enterAutoMode();
    await tester.pump(const Duration(milliseconds: 200));
    expect(position.pixels, stoppedAt);
    expect(reader.state.autoMode, isTrue);
    expect(reader.list.autoModeTimer!.isActive, isTrue);
    reader.closeAutoMode();
  });

  testWidgets('a long animated jump cannot move the new list after an axis change', (tester) async {
    final reader = open(vertical);
    final oldPosition = await _showList(tester, reader, extent: 600);
    reader.list.scroll2ImageIndex(8, const Duration(seconds: 1));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(oldPosition.isScrollingNotifier.value, isTrue);
    expect(oldPosition.pixels, greaterThan(0));

    readSetting.readDirection.value = rtl;
    reader.onEffectiveSettingChanged();
    final newPosition = await _showList(tester, reader);
    reader.jump2ImageIndex(2);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(newPosition.pixels, 200);
    expect(reader.thumbnailTargets, [2]);
  });

  testWidgets('a direction change stops the previous layout before the next controller is attached', (tester) async {
    final reader = open(vertical);
    await _showList(tester, reader);
    reader.enterAutoMode();
    final oldTimer = reader.list.autoModeTimer!;
    readSetting.readDirection.value = rtl;
    reader.onEffectiveSettingChanged();
    expect(oldTimer.isActive, isFalse);
    expect(reader.state.autoMode, isFalse);
    await _showList(tester, reader);
    reader.enterAutoMode();
    await tester.pump(tick);
    await tester.pumpAndSettle();
    expect(reader.thumbnailTargets, [1]);
    expect(reader.state.autoMode, isTrue);
    reader.closeAutoMode();
  });

  for (final style in AutoModeStyle.values) {
    testWidgets('$style finishes a tall last original without a zero duration or repeated jump', (tester) async {
      final reader = open(vertical, count: 1);
      readSetting.autoModeStyle.value = style;
      readSetting.turnPageMode.value = TurnPageMode.image;
      final position = await _showList(tester, reader, extent: 500);
      reader.enterAutoMode();
      await tester.pump(tick);
      await tester.pumpAndSettle();
      await tester.pump(tick);
      expect(position.pixels, position.maxScrollExtent);
      expect(reader.state.autoMode, isFalse);
      reader.enterAutoMode();
      expect(reader.state.autoMode, isFalse);
      expect(reader.boundaries, isEmpty);
    });
  }
}

Future<ScrollPosition> _showList(WidgetTester tester, _Reader reader, {double extent = 100, EdgeInsets padding = EdgeInsets.zero}) async {
  final list = reader.list;
  final content = ScrollablePositionedList.builder(
    key: ObjectKey(list),
    scrollDirection: reader.effectiveReadDirection == ReadDirection.top2bottomList ? Axis.vertical : Axis.horizontal,
    reverse: reader.isInRight2LeftDirection,
    physics: const ClampingScrollPhysics(),
    itemCount: reader.state.readPageInfo.pageCount,
    itemBuilder: (_, index) => SizedBox(width: extent, height: extent),
    itemPositionsListener: list.state.itemPositionsListener,
    itemScrollController: list.state.itemScrollController,
    scrollOffsetController: list.scrollOffsetController,
  );
  await tester.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: PageStorage(
      bucket: PageStorageBucket(),
      child: MediaQuery(
        data: MediaQueryData(size: const Size(800, 600), padding: padding),
        child: Center(child: SizedBox(width: 250, height: 250, child: content)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return list.scrollOffsetController.position;
}

class _Reader extends ReadPageLogic {
  _Reader(int count)
      : super(
          readPageInfo: ReadPageInfo(
            mode: ReadMode.local,
            galleryTitle: 'List fixture',
            initialIndex: 0,
            pageCount: count,
            images: const [],
            readProgressRecordStorageKey: 'list-fixture',
            useSuperResolution: false,
          ),
        );

  final thumbnailTargets = <int>[];
  final boundaries = <bool>[];
  int visibleReads = 0;
  ListLayoutLogicMixin get list => layoutLogic as ListLayoutLogicMixin;

  @override
  List<ItemPosition> filterAndSortItems(Iterable<ItemPosition> positions) {
    visibleReads++;
    return super.filterAndSortItems(positions);
  }

  @override
  void syncThumbnails(int targetImageIndex) => thumbnailTargets.add(targetImageIndex);

  @override
  void handleTurnPageBeyondBoundary(bool next) => boundaries.add(next);

  @override
  void onReady() {}

  @override
  void onClose() {
    executor.close();
    state.dispose();
  }
}
