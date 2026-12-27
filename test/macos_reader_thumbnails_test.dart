import 'dart:convert';
import 'dart:io';

import 'package:animate_do/animate_do.dart' show FadeIn;
import 'package:extended_image/extended_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/read_page_thumbnails.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_image_server.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(73, 48);
  setUp(fixture.install);

  void testReader(String name, WidgetTesterCallback run) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(620, 680);
      addTearDown(tester.view.reset);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, readerFileOperation);
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, null));
      try {
        await run(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await fixture.close(tester);
        clearMemoryImageCache();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  Future<_Reader> open(WidgetTester tester, ReadDirection direction, {ReadMode mode = ReadMode.local, int? count, void Function(_Reader)? seed}) async {
    readSetting.readDirection.value = direction;
    readSetting.enablePageTurnByVolumeKeys.value = false;
    readSetting.keepScreenAwakeWhenReading.value = false;
    late _Reader reader;
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [
        GetPage(
          name: '/read',
          page: () => const ReadPage(),
          binding: BindingsBuilder(() {
            reader = _Reader(Get.arguments as ReadPageInfo);
            seed?.call(reader);
            Get.put<ReadPageLogic>(reader);
          }),
        ),
      ],
    ));
    Get.toNamed<void>('/read',
        arguments: ReadPageInfo(
          mode: mode,
          gid: mode == ReadMode.local ? null : fixture.gid,
          galleryTitle: 'Thumbnail fixture',
          initialIndex: 0,
          pageCount: count ?? fixture.pageCount,
          images: count == null ? fixture.images : fixture.images.take(count).toList(),
          readProgressRecordStorageKey: 'thumbnail-fixture',
          useSuperResolution: false,
        ));
    await tester.pump();
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.visibleImageIndices.value.contains(0));
    await tester.pump(const Duration(milliseconds: 400));
    return reader;
  }

  Finder inStrip(Finder finder) => find.descendant(of: find.byType(ReadPageThumbnails, skipOffstage: false), matching: finder, skipOffstage: false);
  final strip = inStrip(find.byType(ScrollablePositionedList, skipOffstage: false));
  final previews = inStrip(find.byType(EHImage, skipOffstage: false));

  Future<void> toggle(WidgetTester tester, ReadPageLogic reader) async {
    reader.toggleMenu();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pump();
  }

  for (final overlap in [false, true]) {
    testReader('a new pixel ratio preserves the mounted thumbnail center, transition=$overlap', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1240, 1360);
      final reader = await open(tester, ReadDirection.left2rightSinglePage);
      final state = reader.state;
      final lists = find.descendant(of: strip, matching: find.byType(Scrollable));
      reader.jump2ImageIndex(1);
      await pumpUntil(tester, () => state.visibleImageIndices.value.contains(1) && state.imageContainerSizes[1] != null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(state.readPageInfo.currentImageIndex, 1);
      await toggle(tester, reader);
      expect(reader.getCurrentVisibleThumbnails().first.index, 1);
      reader.jump2ImageIndex(17);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      tester.view.physicalSize = const Size(1244, 1360);
      await tester.pump();
      await tester.pump();
      final list = tester.state<ScrollableState>(lists);
      final original = list.position;
      expect(original.pixels, 1204);
      expect(tester.widget<ScrollablePositionedList>(strip).initialScrollIndex, 17);

      if (overlap) {
        reader.jump2ImageIndex(42);
        await tester.pump();
        await tester.pump();
        expect(lists, findsNWidgets(2));
      }
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(622, 680);
      await tester.pump(Duration(milliseconds: overlap ? 99 : 0));
      expect(tester.stateList<ScrollableState>(lists), contains(list));
      expect(list.position, isNot(same(original)));
      if (!overlap) {
        reader.jump2ImageIndex(18);
      }

      final bounds = tester.getRect(strip);
      final start = list.position.pixels;
      binding.handlePointerEvent(PointerScrollEvent(position: bounds.center, scrollDelta: const Offset(-86, 0)));
      await tester.pump();
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(lists, findsOneWidget);
      expect(tester.state<ScrollableState>(lists), same(list));
      expect(list.position.pixels, closeTo(start - 86, .001));
      // The strip opened at index 1. Its first 86 points and the wheel
      // movement cancel, leaving the content offset equal to start.
      final index = (start / 86).ceil();
      final preview = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == state.images[index]));
      expect(preview.hitTestable(), findsOneWidget);
      expect(tester.getRect(preview).left - bounds.left, closeTo(index * 86 - start, .001));
      expect(state.readPageInfo.currentImageIndex, overlap ? 42 : 18);
    });
  }

  for (final direction in [ReadDirection.left2rightSinglePage, ReadDirection.right2leftDoubleColumn, ReadDirection.top2bottomList]) {
    testReader('$direction leaves the strip with the user while a page turn finishes', (tester) async {
      final oldKeys = keyboardShortcutSetting;
      keyboardShortcutSetting = KeyboardShortcutSetting()..resetToDefault();
      addTearDown(() => keyboardShortcutSetting = oldKeys);
      final animated = direction == ReadDirection.left2rightSinglePage;
      readSetting.enablePageTurnAnime.value = animated;
      final reader = await open(tester, direction);
      final state = reader.state;
      final slider = find.byWidgetPredicate((widget) => widget is Slider && widget.max == fixture.pageCount);

      void slide(int index) {
        final control = tester.widget<Slider>(slider);
        control.onChanged!(index + 1.0);
        control.onChangeEnd!(index + 1.0);
      }

      Future<void> settle(int index) async {
        await pumpUntil(tester, () => state.visibleImageIndices.value.contains(index) && state.imageContainerSizes[index] != null);
        for (int i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(state.visibleImageIndices.value, contains(index));
      }

      slide(1);
      await settle(1);
      await toggle(tester, reader);
      void wheel(double delta) {
        final dx = reader.isInRight2LeftDirection ? -delta : delta;
        binding.handlePointerEvent(PointerScrollEvent(position: tester.getCenter(strip), scrollDelta: Offset(dx, 0)));
      }

      final first = reader.getCurrentVisibleThumbnails().first;
      wheel(344 - first.index * 86 + first.itemLeadingEdge * tester.getSize(strip).width);
      await tester.pump();
      expect(reader.getCurrentVisibleThumbnails().first.index, 4);
      if (animated) {
        expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.pageUp), isTrue);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.pageUp);
      } else {
        slide(2);
      }
      wheel(86);
      await settle(animated ? 0 : 2);
      final visible = reader.getCurrentVisibleThumbnails().first;
      expect(visible.index, 5);
      expect(visible.itemLeadingEdge, 0);
      expect(state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value, isFalse);

      // Re-selecting an original in the same visible group is a new request.
      slide(animated ? 0 : 2);
      await settle(animated ? 0 : 2);
      expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), contains(animated ? 0 : 2));
      if (direction == ReadDirection.top2bottomList) {
        slide(17);
        await settle(17);
        expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), contains(17));
      }
    });
  }

  for (final inset in [false, true]) {
    testReader('compact reader actions and slider fit 168 points, safe area=$inset', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = Size(inset ? 1240 : 336, 1360);
      if (inset) {
        tester.view.padding = const FakeViewPadding(left: 452, right: 452);
      }
      readSetting.enableImmersiveMode.value = false;
      readSetting.enableBottomMenu.value = false;
      final direction = inset ? ReadDirection.right2leftSinglePage : ReadDirection.left2rightSinglePage;
      final reader = await open(tester, direction, mode: ReadMode.archive, count: 24);
      await toggle(tester, reader);

      Future<void> animate() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      final more = find.byIcon(Icons.more_vert);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      expect(more.hitTestable(), findsOneWidget);
      expect(find.byIcon(Icons.bookmarks_outlined).hitTestable(), findsOneWidget);
      expect(tester.getSize(strip).width, greaterThanOrEqualTo(80));
      await tester.tap(more);
      await animate();
      expect(find.byIcon(Icons.text_fields), findsOneWidget);
      expect(find.byIcon(Icons.copy_all_outlined), findsOneWidget);
      expect(find.byIcon(Icons.settings), findsOneWidget);
      await tester.tap(find.byIcon(Icons.lock_open));
      await animate();
      expect(reader.singlePageZoom.locked.value, isTrue);
      await tester.tap(more);
      await animate();
      expect(find.byIcon(Icons.check), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await animate();
      expect(reader.state.isMenuOpen, isTrue);
      await tester.tap(find.byType(Slider), kind: PointerDeviceKind.mouse);
      await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(11));
      await animate();
      tester.view.resetPadding();
      tester.view.physicalSize = const Size(1240, 1360);
      await animate();
      expect(more, findsNothing);
      expect(find.byIcon(Icons.copy_all_outlined).hitTestable(), findsOneWidget);
      expect(reader.state.readPageInfo.currentImageIndex, 11);
      expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), contains(11));
    });
  }

  void expectHidden(ReadPageLogic reader) {
    expect(strip, findsNothing);
    expect(previews, findsNothing);
    expect(reader.state.thumbnailsScrollController.isAttached, isFalse);
    expect(reader.getCurrentVisibleThumbnails(), isEmpty);
  }

  void expectCurrent(WidgetTester tester, ReadPageLogic reader) {
    final index = reader.state.readPageInfo.currentImageIndex;
    final visible = reader.getCurrentVisibleThumbnails().map((item) => item.index).toSet();
    final loaded = tester.widgetList<EHImage>(previews).map((widget) => reader.state.images.indexOf(widget.galleryImage)).toSet();
    expect(visible, contains(index));
    expect(loaded, containsAll(visible));
    expect(loaded.length, lessThanOrEqualTo(visible.length + 2));
    expect(tester.widget<ScrollablePositionedList>(strip).reverse, reader.isInRight2LeftDirection);
  }

  for (final direction in [
    ReadDirection.left2rightSinglePage,
    ReadDirection.right2leftList,
    ReadDirection.top2bottomList,
    ReadDirection.right2leftDoubleColumn,
  ]) {
    testReader('$direction opens and reopens thumbnails at the latest original without loading hidden previews', (tester) async {
      final reader = await open(tester, direction);
      expectHidden(reader);
      for (final index in [24, 0]) {
        reader.jump2ImageIndex(index);
        await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == index &&
            reader.state.visibleImageIndices.value.contains(index) && reader.state.imageContainerSizes[index] != null);
        await tester.pump(const Duration(milliseconds: 300));
        expectHidden(reader);
        expect(reader.state.readPageInfo.currentImageIndex, index);
        await toggle(tester, reader);
        expectCurrent(tester, reader);
        await toggle(tester, reader);
      }
      expectHidden(reader);
    });
  }

  testReader('file previews fade during opening, reuse cached pixels and honor no-image mode', (tester) async {
    final previous = advancedSetting;
    advancedSetting = AdvancedSetting();
    addTearDown(() => advancedSetting = previous);
    final reader = await open(tester, ReadDirection.left2rightSinglePage, count: 3);
    await toggle(tester, reader);
    final pixels = inStrip(find.byType(ExtendedRawImage));
    final fades = inStrip(find.byType(FadeIn));
    await pumpUntil(tester, () => pixels.evaluate().length == 3);
    expect(tester.widgetList<FadeIn>(fades), hasLength(3));
    for (final fade in tester.widgetList<FadeIn>(fades)) {
      expect(fade.duration, greaterThan(Duration.zero));
      expect(fade.duration, lessThanOrEqualTo(const Duration(milliseconds: 200)));
    }
    await toggle(tester, reader);
    await toggle(tester, reader);
    expect(pixels, findsNWidgets(3));
    expect(fades, findsNothing);
    await toggle(tester, reader);
    advancedSetting.inNoImageMode.value = true;
    await toggle(tester, reader);
    expect(inStrip(find.byType(ExtendedImage)), findsNothing);
    expect(inStrip(find.text('2')), findsOneWidget);
    await toggle(tester, reader);
    advancedSetting.inNoImageMode.value = false;
    await toggle(tester, reader);
    expect(pixels, findsNWidgets(3));
  });

  testReader('dragging the thumbnail strip loads the newly visible originals and clicking one turns the page', (tester) async {
    final reader = await open(tester, ReadDirection.left2rightSinglePage);
    await toggle(tester, reader);
    final end = reader.getCurrentVisibleThumbnails().last.index;
    final bounds = tester.getRect(strip);
    final drag = await tester.startGesture(bounds.centerRight - const Offset(30, 0), kind: PointerDeviceKind.mouse);
    for (int i = 0; i < 6; i++) {
      await drag.moveBy(const Offset(-75, 0), timeStamp: Duration(milliseconds: 40 * (i + 1)));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await drag.up(timeStamp: const Duration(milliseconds: 440));
    await pumpUntil(tester, () => !reader.state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value);
    final target = reader.getCurrentVisibleThumbnails().lastWhere((item) => item.itemTrailingEdge <= 1).index;
    expect(target, greaterThan(end + 1));
    final preview = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images[target]));
    final image = find.descendant(of: preview, matching: find.byType(ExtendedRawImage));
    await pumpUntil(tester, () => image.evaluate().isNotEmpty && tester.widget<ExtendedRawImage>(image).image != null);
    await tester.tap(preview, kind: PointerDeviceKind.mouse);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(target));
    await tester.pump(const Duration(milliseconds: 350));
  });

  for (final (frames, reverse) in [(6, false), (17, false), (17, true)]) {
    testReader('slider jumps fully reveal their preview after a trackpad takes over at frame $frames, reverse=$reverse', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = Size(reverse ? 1241 : 1240, 1360);
      final direction = reverse ? ReadDirection.right2leftSinglePage : ReadDirection.left2rightSinglePage;
      final reader = await open(tester, direction, count: 24);
      await toggle(tester, reader);
      final bounds = tester.getRect(strip);
      final point = Offset(bounds.right - 50, bounds.top + bounds.height * .38);
      void slide(int index) {
        final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == 24));
        slider.onChanged!(index + 1.0);
        slider.onChangeEnd!(index + 1.0);
      }

      slide(22);
      // The first tick starts the animation. At 120 Hz these two interruptions
      // leave different anchors, one near the start and one near the end.
      for (int i = 0; i < frames; i++) {
        await tester.pump(const Duration(microseconds: 8333));
      }
      final pan = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await pan.panZoomStart(point);
      for (int i = 1; i <= 7; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await pan.panZoomUpdate(point, pan: Offset((reverse ? 60.0 : -60.0) * i, 0), timeStamp: Duration(milliseconds: i * 50));
      }
      await tester.pump(const Duration(milliseconds: 340));
      final position = reader.state.thumbnailsScrollOffsetController.position;
      final held = position.pixels;
      expect(held, greaterThan(0));
      await pan.panZoomEnd(timeStamp: const Duration(milliseconds: 690));
      await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(22) && reader.state.imageContainerSizes[22] != null);
      await tester.pump(const Duration(milliseconds: 720));
      expect(position.pixels, closeTo(held, .5));

      for (final index in [12, 0, 19]) {
        slide(index);
        await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(index) && reader.state.imageContainerSizes[index] != null);
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pump();
        expect(reader.state.readPageInfo.currentImageIndex, index);
        expect(reader.state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value, isFalse);
        final preview = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images[index]));
        expect(preview, findsOneWidget, reason: 'Missing current preview $index');
        final cell = tester.getRect(preview);
        expect(cell.left, greaterThanOrEqualTo(bounds.left));
        expect(cell.right, lessThanOrEqualTo(bounds.right));
        expect(preview.hitTestable(), findsOneWidget);
      }
    });
  }

  for (final direction in [ReadDirection.left2rightSinglePage, ReadDirection.right2leftSinglePage]) {
    testReader('$direction returns to the full first thumbnail when only its separator was cached', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1206, 1360);
      final reader = await open(tester, direction, count: 24);

      Future<void> slide(int index) async {
        final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == 24));
        slider.onChanged!(index + 1.0);
        slider.onChangeEnd!(index + 1.0);
        await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(index) && reader.state.imageContainerSizes[index] != null);
        for (int i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pump();
        expect(reader.state.readPageInfo.currentImageIndex, index);
      }

      await slide(1);
      await toggle(tester, reader);
      final bounds = tester.getRect(strip);
      expect(bounds.width, 603);
      expect(reader.getCurrentVisibleThumbnails().first.index, 1);
      // The cache extends 1206 points back from cell 15, only two points
      // past cell 1. The separator is laid out but cell 0 is not.
      await slide(17);
      expect(reader.getCurrentVisibleThumbnails().first.index, 15);
      await slide(0);
      expect(reader.state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value, isFalse);
      final first = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images.first));
      final cell = tester.getRect(first);
      expect(cell.left, greaterThanOrEqualTo(bounds.left));
      expect(cell.right, lessThanOrEqualTo(bounds.right));
      expect(first.hitTestable(), findsOneWidget);
    });
  }

  for (final input in ['wheel', 'PageUp', 'early wheel', 'late wheels', 'trackpad', 'mouse']) {
    testReader('the visible strip keeps control of a long thumbnail transition for $input', (tester) async {
      final keyboard = input == 'PageUp';
      final width = keyboard ? 603.0 : 606.0;
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = Size(width * 2, 1360);
      final oldKeys = keyboardShortcutSetting;
      keyboardShortcutSetting = KeyboardShortcutSetting()..resetToDefault();
      addTearDown(() => keyboardShortcutSetting = oldKeys);
      readSetting.enablePageTurnAnime.value = false;
      final reader = await open(tester, ReadDirection.left2rightSinglePage, count: 24);
      final state = reader.state;

      void slide(int index) {
        final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == 24));
        slider.onChanged!(index + 1.0);
        slider.onChangeEnd!(index + 1.0);
      }

      Future<void> settle(int index) async {
        await pumpUntil(tester, () => state.visibleImageIndices.value.contains(index) && state.imageContainerSizes[index] != null);
        for (int i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(state.readPageInfo.currentImageIndex, index);
        expect(state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value, isFalse);
      }

      slide(1);
      await pumpUntil(tester, () => state.visibleImageIndices.value.contains(1) && state.imageContainerSizes[1] != null);
      await tester.pump(const Duration(milliseconds: 650));
      await toggle(tester, reader);
      final box = tester.getRect(strip);
      final lists = find.descendant(of: strip, matching: find.byType(Scrollable, skipOffstage: false), skipOffstage: false);
      void wheel(double dx) {
        binding.handlePointerEvent(PointerScrollEvent(position: box.center, scrollDelta: Offset(dx, 0)));
      }

      if (keyboard) {
        wheel(1204);
        await tester.pump();
        expect(state.focusNode.hasPrimaryFocus, isTrue);
        expect(state.readPageInfo.currentImageIndex, 1);
      } else {
        slide(17);
        await settle(17);
      }
      final outgoing = state.thumbnailsScrollOffsetController.position;
      expect(outgoing.pixels, 1204);
      wheel(keyboard ? -2 : 240);
      expect(outgoing.pixels, keyboard ? 1202 : 1366);
      if (keyboard) {
        expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.pageUp), isTrue);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.pageUp);
      } else {
        slide(0);
      }
      // Layout has handed the target to the list, but its second viewport
      // cannot mount until the next frame.
      await tester.pump();
      expect(lists, findsOneWidget);
      final late = input == 'late wheels';
      if (input != 'wheel' && !keyboard) {
        await tester.pump();
        await tester.pump();
        await tester.pump(Duration(milliseconds: late ? 150 : 50));
        expect(lists, findsNWidgets(2));
      }
      final visible = late ? tester.stateList<ScrollableState>(lists).singleWhere((s) => s.position != outgoing).position : outgoing;
      final start = visible.pixels;
      final gesture = input == 'trackpad' || input == 'mouse';
      if (gesture) {
        final pan = input == 'trackpad';
        final drag = await tester.createGesture(kind: pan ? PointerDeviceKind.trackpad : PointerDeviceKind.mouse);
        if (pan) {
          await drag.panZoomStart(box.center);
        } else {
          await drag.down(box.center);
        }
        for (int i = 1; i <= 4; i++) {
          final time = Duration(milliseconds: i * 50);
          if (pan) {
            await drag.panZoomUpdate(box.center, pan: Offset(i * 40.0, 0), timeStamp: time);
          } else {
            await drag.moveBy(const Offset(40, 0), timeStamp: time);
          }
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 340));
        if (pan) {
          await drag.panZoomEnd(timeStamp: const Duration(milliseconds: 540));
        } else {
          await drag.up(timeStamp: const Duration(milliseconds: 540));
        }
      } else {
        wheel(-86);
        if (late) {
          // The formerly visible list may still be mounted until the next build.
          wheel(23);
          wheel(-17);
        }
      }
      final expected = start - (gesture ? 160 : late ? 80 : 86);
      await settle(0);
      expect(lists, findsOneWidget);
      final current = state.thumbnailsScrollOffsetController.position;
      expect(current, same(visible));
      expect(current.pixels, closeTo(expected, .001));

      void checkCell(int index, double left) {
        final preview = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == state.images[index]));
        expect(preview.hitTestable(), findsOneWidget);
        final cell = tester.getRect(preview);
        expect(cell.left - box.left, closeTo(left, .001));
        expect(cell.right, lessThanOrEqualTo(box.right));
        expect(cell.width, 80);
      }

      // The old list opened at 1. The incoming one is anchored to 0.
      final offset = expected + (late ? 0 : 86);
      final firstFull = (offset / 86).ceil();
      checkCell(firstFull, firstFull * 86 - offset);
      slide(0);
      await settle(0);
      checkCell(0, 0);
      slide(4);
      await settle(4);
      checkCell(4, 172);
    });
  }

  testReader('returning to an anchored first preview removes fractional clipping inside and past the cache', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(667, 1360);
    readSetting.enablePageTurnAnime.value = false;
    final reader = await open(tester, ReadDirection.left2rightSinglePage, count: 24);
    await toggle(tester, reader);
    final bounds = tester.getRect(strip);
    final position = reader.state.thumbnailsScrollOffsetController.position;
    final first = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images.first));
    for (final distance in [860.25, .25]) {
      binding.handlePointerEvent(PointerScrollEvent(position: bounds.center, scrollDelta: Offset(distance, 0)));
      await tester.pump();
      expect(position.pixels, distance);
      final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == 24));
      slider.onChanged!(1);
      slider.onChangeEnd!(1);
      for (int i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(reader.state.thumbnailsScrollOffsetController.position.pixels, 0);
      expect(first.hitTestable(), findsOneWidget);
      expect(tester.getRect(first).left, bounds.left);
    }
  });

  for (final action in ['slider jump', 'PageUp', 'continued scrolling', 'opposite wheels', 'repeated jump']) {
    testReader('same-frame thumbnail wheel followed by $action respects the latest input', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1212, 1360);
      final keyboard = action == 'PageUp';
      final oldKeys = keyboardShortcutSetting;
      keyboardShortcutSetting = KeyboardShortcutSetting()..resetToDefault();
      addTearDown(() => keyboardShortcutSetting = oldKeys);
      readSetting.enablePageTurnAnime.value = false;
      final reader = await open(tester, ReadDirection.left2rightSinglePage, count: 24);

      void slide(int index) {
        final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == 24));
        slider.onChanged!(index + 1.0);
        slider.onChangeEnd!(index + 1.0);
      }

      Future<void> settle(int index) async {
        await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(index) && reader.state.imageContainerSizes[index] != null);
        // A layout notification can start the animation. Give it actual
        // ticks during the same 650 ms, including its first zero-time tick.
        for (int tick = 0; tick < 13; tick++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump();
        expect(reader.state.readPageInfo.currentImageIndex, index);
        expect(reader.state.thumbnailsScrollOffsetController.position.isScrollingNotifier.value, isFalse);
      }

      slide(1);
      await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(1) && reader.state.imageContainerSizes[1] != null);
      await toggle(tester, reader);
      final bounds = tester.getRect(strip);
      final position = reader.state.thumbnailsScrollOffsetController.position;
      void wheel(double dx) {
        binding.handlePointerEvent(PointerScrollEvent(position: bounds.center, scrollDelta: Offset(dx, 0)));
      }

      if (keyboard) {
        wheel(1204);
        await tester.pump();
        expect(reader.state.focusNode.hasPrimaryFocus, isTrue);
        expect(reader.state.readPageInfo.currentImageIndex, 1);
      } else {
        slide(17);
        await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(17) && reader.state.imageContainerSizes[17] != null);
      }
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pump();
      expect(position.pixels, 1204);
      expect(reader.getCurrentVisibleThumbnails().first.index, 15);

      // No frame between the last wheel event and the navigation command.
      wheel(-2);
      expect(position.pixels, 1202);
      expect(reader.getCurrentVisibleThumbnails().first.itemLeadingEdge, 0);
      if (keyboard) {
        expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.pageUp), isTrue);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.pageUp);
      } else {
        slide(0);
      }

      if (action == 'repeated jump') {
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(position.isScrollingNotifier.value, isTrue);
        final moving = position.pixels;
        wheel(-2);
        expect(position.pixels, closeTo(moving - 2, .001));
        // A completion from the interrupted scroll must not discard this.
        slide(0);
      }

      if (action == 'continued scrolling' || action == 'opposite wheels') {
        wheel(-86);
        expect(position.pixels, 1116);
        if (action == 'opposite wheels') {
          wheel(86);
          expect(position.pixels, 1202);
        }
        await settle(0);
        expect(position.pixels, action == 'opposite wheels' ? 1202 : 1116);
        // A new explicit request to the same page still takes effect.
        slide(0);
      }
      await settle(0);
      final first = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images.first));
      expect(first, findsOneWidget);
      final cell = tester.getRect(first);
      expect(cell.left, greaterThanOrEqualTo(bounds.left));
      expect(cell.right, lessThanOrEqualTo(bounds.right));
      expect(first.hitTestable(), findsOneWidget);
    });
  }

  testReader('local preview ownership survives original cache churn, detects replacements and releases on pressure and exit', (tester) async {
    final reader = await open(tester, ReadDirection.left2rightSinglePage);
    final cache = PaintingBinding.instance.imageCache;
    Finder cell(int index) => inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage == reader.state.images[index]));
    Future<Object> readyKey(int index, int width) async {
      final pixels = find.descendant(of: cell(index), matching: find.byType(ExtendedRawImage));
      await pumpUntil(tester, () => pixels.evaluate().isNotEmpty && tester.widget<ExtendedRawImage>(pixels).image?.width == width);
      final image = find.descendant(of: cell(index), matching: find.byType(ExtendedImage));
      return tester.widget<ExtendedImage>(image).image.obtainKey(ImageConfiguration.empty);
    }

    await toggle(tester, reader);
    final original = await readyKey(5, 1);
    final neighbor = await readyKey(4, 1);
    await toggle(tester, reader);
    cache.clear();
    await tester.pump();
    expect(cache.statusForKey(original).live, isTrue);
    expect(cache.statusForKey(neighbor).live, isTrue);
    final path = p.join(pathService.tempDir.path, '5.png');
    const wide = 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGNwaGAAIgAFxwGBqQSOFQAAAABJRU5ErkJggg==';
    File('$path.new').writeAsBytesSync(base64Decode(wide));
    File('$path.new').renameSync(path);
    await toggle(tester, reader);
    expect(await readyKey(4, 1), neighbor);
    final changed = await readyKey(5, 2);
    expect(changed, isNot(original));
    await toggle(tester, reader);
    binding.handleMemoryPressure();
    await tester.pump();
    for (final key in [original, neighbor, changed]) {
      expect(cache.statusForKey(key).live, isFalse);
    }
    await toggle(tester, reader);
    final reopened = await readyKey(5, 2);
    await toggle(tester, reader);
    expect(cache.statusForKey(reopened).live, isTrue);
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
    expect(cache.statusForKey(reopened).live, isFalse);
  });

  for (final count in [3, 48]) {
    testReader('the current original and end of a $count-page strip stay reachable after resizing and reopening', (tester) async {
      tester.view.physicalSize = const Size(420, 680);
      final reader = await open(tester, ReadDirection.right2leftSinglePage, count: count, mode: ReadMode.archive);
      for (final target in [count ~/ 2, count - 1]) {
        reader.jump2ImageIndex(target);
        await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == target);
        expectHidden(reader);
        reader.toggleMenu();
        await tester.pump();
        final opened = reader.getCurrentVisibleThumbnails().map((item) => item.index).toList();
        if (target == count - 1) {
          expect(opened, containsAll([count - 3, count - 2, count - 1]));
        }
        await tester.pump(const Duration(milliseconds: 240));
        await tester.pump();
        expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), opened);
        expectCurrent(tester, reader);
        for (final width in [1300.0, 420.0]) {
          tester.view.physicalSize = Size(width, 680);
          for (int i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          final visible = reader.getCurrentVisibleThumbnails();
          expect(visible.map((item) => item.index), contains(target));
          final loaded = tester.widgetList<EHImage>(previews).map((image) => reader.state.images.indexOf(image.galleryImage));
          expect(loaded, containsAll(visible.map((item) => item.index)));
          expect(reader.state.readPageInfo.currentImageIndex, target);
          if (count == 3) {
            expect(visible.length, count);
          }
        }
        await toggle(tester, reader);
      }
    });
  }

  testReader('the visible strip follows the last slider jump, survives a close during a jump and honors the thumbnail preference', (tester) async {
    final reader = await open(tester, ReadDirection.left2rightSinglePage);
    await toggle(tester, reader);
    void slide(int index) {
      final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == fixture.pageCount));
      slider.onChanged!(index + 1.0);
      slider.onChangeEnd!(index + 1.0);
    }

    slide(40);
    await tester.pump();
    slide(16);
    await tester.pump();
    slide(0);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(0));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(reader.getCurrentVisibleThumbnails().map((item) => item.index), contains(0));
    slide(23);
    await tester.pump();
    slide(47);
    await toggle(tester, reader);
    expectHidden(reader);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(47));
    await toggle(tester, reader);
    expectCurrent(tester, reader);
    slide(47);
    await tester.pump();
    expect(reader.state.readPageInfo.currentImageIndex, 47);

    slide(1);
    await tester.pump();
    readSetting.showThumbnails.value = false;
    await tester.pump();
    expectHidden(reader);
    slide(19);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(19));
    await toggle(tester, reader);
    await toggle(tester, reader);
    expectHidden(reader);
    readSetting.showThumbnails.value = true;
    await tester.pump();
    await tester.pump();
    expect(tester.widgetList<EHImage>(previews).map((image) => image.galleryImage), contains(reader.state.images[19]));
    await tester.pump(); // Neighboring file revisions resolve after the first layout.
    expectCurrent(tester, reader);
    slide(44);
    await tester.pump();
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
    expectHidden(reader);
  });

  testReader('a bookmark keeps its keyboard action across menu toggles and still jumps to the saved spread', (tester) async {
    final oldKeys = keyboardShortcutSetting;
    keyboardShortcutSetting = KeyboardShortcutSetting()..resetToDefault();
    addTearDown(() => keyboardShortcutSetting = oldKeys);
    final reader = await open(tester, ReadDirection.right2leftDoubleColumn, mode: ReadMode.archive);
    reader.jump2ImageIndex(20);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 20);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final bookmark = find.byTooltip('bookmarkPage'.trParams({'page': '21'}));
    final button = find.descendant(of: bookmark, matching: find.byType(IconButton));
    await pumpUntil(tester, () => button.evaluate().isNotEmpty && tester.widget<IconButton>(button).onPressed != null);
    Focus.of(tester.element(find.descendant(of: button, matching: find.byIcon(Icons.bookmark_border)))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await pumpUntil(tester, () => find.byTooltip('removePageBookmark'.trParams({'page': '21'})).evaluate().isNotEmpty);
    expect(reader.state.isMenuOpen, isTrue);
    await toggle(tester, reader);
    expect(reader.state.focusNode.hasPrimaryFocus, isTrue);
    reader.jump2ImageIndex(0);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 0);
    await toggle(tester, reader);
    final menu = find.descendant(of: find.byTooltip('pageBookmarks'.tr), matching: find.byType(TextButton));
    await pumpUntil(tester, () => tester.widget<TextButton>(menu).onPressed != null);
    await tester.tap(menu);
    final saved = find.text('readerPageNumber'.trParams({'page': '21'}));
    await pumpUntil(tester, () => saved.hitTestable().evaluate().isNotEmpty);
    Focus.of(tester.element(saved)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(20));
    await tester.pump(const Duration(milliseconds: 350));
  });

  testReader('online thumbnails stay local to the open strip and retry a failed preview without reloading its body', (tester) async {
    final server = (await tester.runAsync(ReaderImageServer.start))!;
    final client = ReaderSocketAccess().createHttpClient(null)..findProxy = (_) => 'DIRECT';
    final previous = debugNetworkImageHttpClientProvider;
    debugNetworkImageHttpClientProvider = () => client;
    try {
      final bytes = File(p.join(pathService.tempDir.path, '0.png')).readAsBytesSync();
      String cached(String path) {
        final url = server.url(path);
        File(p.join(pathService.tempDir.path, cacheImageFolderName, keyToMd5(url))).writeAsBytesSync(bytes);
        return url;
      }

      const target = '/preview.png';
      final preview = server.url(target);
      final reader = await open(tester, ReadDirection.left2rightSinglePage, mode: ReadMode.online, seed: (reader) {
        for (int i = 0; i < fixture.pageCount; i++) {
          reader.state.images[i] = GalleryImage(url: cached('/original-$i.png'));
          // One unknown href in the list's layout cache, outside the visible strip.
          if (i != 12) {
            reader.state.thumbnails[i] = GalleryThumbnail(href: server.url('/page/$i'), isLarge: true, thumbUrl: i == 0 ? preview : cached('/thumb-$i.png'));
          }
        }
      });
      final original = reader.state.images[0];
      await pumpUntil(tester, () => reader.state.imageContainerSizes[1] != null);
      expectHidden(reader);
      expect(server.targets, isEmpty);
      expect(reader.hrefRequests, isEmpty);
      await toggle(tester, reader);
      final retry = inStrip(find.byIcon(Icons.sentiment_very_dissatisfied));
      int failures = 0;
      await pumpUntil(tester, () {
        while (failures < server.requests.length) {
          final request = server.requests[failures++];
          expect(request.target, target);
          request.headers(0, status: '503 Unavailable');
        }
        return retry.evaluate().isNotEmpty;
      });
      expect(failures, greaterThan(0));
      await tester.tap(retry);
      await pumpUntil(tester, () => server.requests.length > failures);
      await pumpOperation(tester, server.requests.last.complete(bytes));
      final image = inStrip(find.byWidgetPredicate((widget) => widget is EHImage && widget.galleryImage.url == preview));
      final pixels = find.descendant(of: image, matching: find.byType(ExtendedRawImage));
      await pumpUntil(tester, () => pixels.evaluate().isNotEmpty && tester.widget<ExtendedRawImage>(pixels).image != null);
      await toggle(tester, reader);
      await toggle(tester, reader);
      await pumpUntil(tester, () => pixels.evaluate().isNotEmpty && tester.widget<ExtendedRawImage>(pixels).image != null);
      expect(server.targets, List.filled(failures + 1, target));
      expect(reader.hrefRequests, isEmpty);
      expect(reader.state.images[0], same(original));
    } finally {
      debugNetworkImageHttpClientProvider = previous;
      client.close(force: true);
      await tester.runAsync(server.close);
    }
  });
}

class _Reader extends ReadPageLogic {
  _Reader(ReadPageInfo info) : super(readPageInfo: info);

  final hrefRequests = <int>[];

  @override
  void beginToParseImageHref(int index) => hrefRequests.add(index);
}
