import 'dart:io';

import 'package:extended_image/extended_image.dart' show clearMemoryImageCache;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/read_page_thumbnails.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(73, 96);
  setUp(fixture.install);

  final strip = find.descendant(of: find.byType(ReadPageThumbnails), matching: find.byType(ScrollablePositionedList));
  final lists = find.descendant(of: strip, matching: find.byType(Scrollable, skipOffstage: false), skipOffstage: false);
  const frame = Duration(milliseconds: 16);

  ReadPageInfo book(String title) => ReadPageInfo(
        mode: ReadMode.local,
        galleryTitle: title,
        initialIndex: 0,
        pageCount: fixture.pageCount,
        images: fixture.images,
        readProgressRecordStorageKey: title,
        useSuperResolution: false,
      );

  Future<void> toggle(WidgetTester tester, ReadPageLogic reader) async {
    reader.toggleMenu();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pump();
  }

  List<int> visible(ReadPageLogic reader) => reader.getCurrentVisibleThumbnails().map((item) => item.index).toList();

  void slide(WidgetTester tester, int index) {
    final slider = tester.widget<Slider>(find.byWidgetPredicate((widget) => widget is Slider && widget.max == fixture.pageCount));
    slider.onChanged!(index + 1.0);
    slider.onChangeEnd!(index + 1.0);
  }

  Future<void> settleBody(WidgetTester tester, ReadPageLogic reader, int index) async {
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(index) && reader.state.imageContainerSizes[index] != null);
    // Allow both a pending animation and its latest replacement to finish.
    for (int tick = 0; tick < 40; tick++) {
      await tester.pump(frame);
    }
    expect(reader.state.readPageInfo.currentImageIndex, index);
    expect(reader.state.isMenuOpen, isTrue);
    expect(reader.state.thumbnailsScrollController.isAttached, isTrue);
    expect(tester.takeException(), isNull);
  }

  Future<void> expectFollow(WidgetTester tester, ReadPageLogic reader, int index) async {
    expect(visible(reader), isNot(contains(index)), reason: 'The next jump must leave the old strip.');
    slide(tester, index);
    await settleBody(tester, reader, index);
    expect(visible(reader), contains(index), reason: 'The open strip must follow the next jump without a menu reset.');
  }

  void testReader(String description, Future<void> Function(WidgetTester, ReadPageLogic) run) {
    testWidgets(description, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(620, 680);
      addTearDown(tester.view.reset);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, readerFileOperation);
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(macosReaderPageOperations, null));
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      readSetting.showThumbnails.value = true;
      readSetting.enablePageTurnByVolumeKeys.value = false;
      readSetting.keepScreenAwakeWhenReading.value = false;
      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          home: const Scaffold(),
          getPages: [GetPage(name: '/read', page: () => const ReadPage())],
        ));
        Get.toNamed<void>('/read', arguments: book('First'));
        await tester.pump();
        final reader = Get.find<ReadPageLogic>();
        await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.visibleImageIndices.value.contains(0));
        await tester.pump(const Duration(milliseconds: 400));
        await toggle(tester, reader);
        expect(strip, findsOneWidget);
        expect(lists, findsOneWidget);
        expect(visible(reader), contains(0));
        await run(tester, reader);
        expect(tester.takeException(), isNull);
      } finally {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await fixture.close(tester);
        clearMemoryImageCache();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  testReader('an uninterrupted long jump mounts both lists and finishes on the target', (tester, reader) async {
    slide(tester, 72);
    await tester.pump(frame);
    expect(lists, findsNWidgets(2));
    await settleBody(tester, reader, 72);
    expect(visible(reader), contains(72));
    expect(lists, findsOneWidget);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testReader('$kind interrupts a long thumbnail jump before the incoming list mounts', (tester, reader) async {
      final point = tester.getCenter(strip);
      slide(tester, 72);
      // No frame between the slider release and a real down on the old strip.
      final gesture = await tester.startGesture(point, kind: kind);
      expect(lists, findsOneWidget);
      await tester.pump(frame);
      expect(lists, findsOneWidget);
      await gesture.cancel();
      await settleBody(tester, reader, 72);
      await expectFollow(tester, reader, 36);
      await expectFollow(tester, reader, 84);
    });
  }

  testReader('the body does not take a drag away from the user after an interrupted jump', (tester, reader) async {
    final point = tester.getRect(strip).centerRight - const Offset(42, 0);
    slide(tester, 72);
    final gesture = await tester.startGesture(point, kind: PointerDeviceKind.mouse);
    for (int i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-70, 0), timeStamp: Duration(milliseconds: 40 * (i + 1)));
      await tester.pump(const Duration(milliseconds: 40));
    }
    final position = reader.state.thumbnailsScrollOffsetController.position;
    expect(position.isScrollingNotifier.value, isTrue);
    expect(position.pixels, greaterThan(120));
    expect(lists, findsOneWidget);
    expect(visible(reader).last, lessThan(36));
    await gesture.up(timeStamp: const Duration(milliseconds: 500));
    await pumpUntil(tester, () => !position.isScrollingNotifier.value);
    await settleBody(tester, reader, 72);
    expect(visible(reader).last, lessThan(36));
    await expectFollow(tester, reader, 36);
  });

  testReader('a cancelled running transition cannot consume the next target before its old list detaches', (tester, reader) async {
    slide(tester, 72);
    await tester.pump(frame);
    await tester.pump(const Duration(milliseconds: 48));
    expect(lists, findsNWidgets(2));
    final gesture = await tester.startGesture(tester.getCenter(strip));
    await gesture.cancel();
    slide(tester, 36);
    await tester.pump(frame);
    slide(tester, 88);
    await settleBody(tester, reader, 88);
    expect(visible(reader), contains(88));
    await expectFollow(tester, reader, 24);
  });

  testReader('closing before mount and reopening discards the old pending jump', (tester, reader) async {
    slide(tester, 72);
    await toggle(tester, reader);
    expect(reader.state.isMenuOpen, isFalse);
    await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(72));
    await toggle(tester, reader);
    await settleBody(tester, reader, 72);
    expect(visible(reader), contains(72));
    await expectFollow(tester, reader, 36);
  });

  testReader('a resize correction before mount leaves the strip able to follow the next long jump', (tester, reader) async {
    expect(visible(reader), contains(6));
    // Two targets arrive before the narrowed strip publishes its new positions.
    // The second was in the old preview window and falls beyond the new edge.
    binding.addPostFrameCallback((_) {
      slide(tester, 72);
      slide(tester, 6);
    });
    tester.view.physicalSize = const Size(420, 680);
    await tester.pump();
    await settleBody(tester, reader, 6);
    expect(visible(reader), contains(6));
    await expectFollow(tester, reader, 72);
  });

  testReader('a temporary app hide after a cancelled down leaves subsequent navigation available', (tester, reader) async {
    final point = tester.getCenter(strip);
    slide(tester, 72);
    final gesture = await tester.startGesture(point);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await gesture.cancel();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleBody(tester, reader, 72);
    await expectFollow(tester, reader, 36);
  });

  testReader('switching books before mount cannot leave the new strip waiting for the old one', (tester, reader) async {
    slide(tester, 72);
    reader.isSwitchingGallery = true;
    reader.switchGalleryHandler!(book('Second'));
    await tester.pump();
    expect(reader.isClosed, isTrue);
    await tester.pump();
    final next = Get.find<ReadPageLogic>();
    expect(next, isNot(same(reader)));
    await pumpUntil(tester, () => next.state.imageContainerSizes[0] != null && next.state.visibleImageIndices.value.contains(0));
    await tester.pump(const Duration(milliseconds: 400));
    await toggle(tester, next);
    expect(visible(next), contains(0));
    await expectFollow(tester, next, 36);
  });

  testReader('releasing one pointer does not steal a second drag or block the next explicit jump', (tester, reader) async {
    final point = tester.getCenter(strip);
    slide(tester, 72);
    final first = await tester.startGesture(point - const Offset(60, 0), pointer: 11);
    final second = await tester.startGesture(point + const Offset(60, 0), pointer: 12);
    await first.cancel();
    await tester.pump(frame);
    slide(tester, 64);
    await second.moveBy(const Offset(-70, 0), timeStamp: const Duration(milliseconds: 30));
    await tester.pump(frame);
    await second.moveBy(const Offset(-80, 0), timeStamp: const Duration(milliseconds: 50));
    await tester.pump(frame);
    await settleBody(tester, reader, 64);
    expect(visible(reader).last, lessThan(36));
    expect(reader.state.thumbnailsScrollOffsetController.position.pixels, greaterThan(0));
    await second.cancel();
    await expectFollow(tester, reader, 36);
  });

  for (final reset in ['menu', 'preference', 'book']) {
    testReader('a missing up cannot block the replacement strip after a $reset change', (tester, old) async {
      final point = tester.getCenter(strip);
      slide(tester, 72);
      final down = await tester.startGesture(point);
      ReadPageLogic reader = old;
      if (reset == 'menu') {
        await toggle(tester, reader);
        await toggle(tester, reader);
      } else if (reset == 'preference') {
        readSetting.showThumbnails.value = false;
        await tester.pump(frame);
        expect(old.state.thumbnailsScrollController.isAttached, isFalse);
        readSetting.showThumbnails.value = true;
        await tester.pump(frame);
      } else {
        reader.isSwitchingGallery = true;
        reader.switchGalleryHandler!(book('Next'));
        await tester.pump();
        await tester.pump();
        reader = Get.find<ReadPageLogic>();
        expect(reader, isNot(same(old)));
        await pumpUntil(tester, () => reader.state.visibleImageIndices.value.contains(0));
        await toggle(tester, reader);
      }
      await expectFollow(tester, reader, 36);
      await down.cancel();
      await expectFollow(tester, reader, 84);
    });
  }

  for (final interrupt in [false, true]) {
    testReader('trackpad pan owns the thumbnail strip, interrupt=$interrupt', (tester, reader) async {
      final point = tester.getCenter(strip);
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      if (interrupt) {
        slide(tester, 72);
      }
      await pad.panZoomStart(point);
      for (int i = 1; i <= 7; i++) {
        await pad.panZoomUpdate(point, pan: Offset(-60.0 * i, 0), timeStamp: Duration(milliseconds: i * 50));
        await tester.pump(const Duration(milliseconds: 50));
      }
      final position = reader.state.thumbnailsScrollOffsetController.position;
      expect(position.isScrollingNotifier.value, isTrue);
      expect(position.pixels, greaterThan(120));
      expect(visible(reader).last, lessThan(36));
      await pad.panZoomEnd(timeStamp: const Duration(milliseconds: 750));
      await pumpUntil(tester, () => !position.isScrollingNotifier.value);
      await settleBody(tester, reader, interrupt ? 72 : 0);
      expect(visible(reader).last, lessThan(36));
      await expectFollow(tester, reader, 36);
    });
  }

  testReader('a touch still selects a preview after an interruption', (tester, reader) async {
    final point = tester.getCenter(strip);
    slide(tester, 72);
    final down = await tester.startGesture(point);
    await tester.pump(frame);
    await down.cancel();
    await settleBody(tester, reader, 72);
    final target = visible(reader)[2];
    final page = find.descendant(of: strip, matching: find.text('${target + 1}'));
    final p = tester.getCenter(page).translate(0, -45);
    await tester.tapAt(p, kind: PointerDeviceKind.touch);
    await settleBody(tester, reader, target);
    expect(visible(reader), contains(target));
    await expectFollow(tester, reader, 36);
  });
}
