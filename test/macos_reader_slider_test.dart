import 'dart:io';

import 'package:extended_image/extended_image.dart' show clearMemoryImageCache;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(81, 21);
  setUp(fixture.install);
  final slider = find.byType(Slider);
  const frame = Duration(milliseconds: 16);
  // Sample the reader's one-millisecond indexed scroll, including its cross-fade.
  const tick = Duration(microseconds: 250);

  void testSlider(String name, ReadDirection direction, Future<void> Function(WidgetTester, ReadPageLogic) run,
      {int count = 21, bool online = false, TargetPlatform platform = TargetPlatform.macOS}) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 640);
      addTearDown(tester.view.reset);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      readSetting.readDirection.value = direction;
      readSetting.showThumbnails.value = false;
      readSetting.enablePageTurnByVolumeKeys.value = false;
      readSetting.keepScreenAwakeWhenReading.value = false;
      final oldKeys = keyboardShortcutSetting;
      keyboardShortcutSetting = KeyboardShortcutSetting()..resetToDefault();
      addTearDown(() => keyboardShortcutSetting = oldKeys);
      try {
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: LocaleText(),
          home: const Scaffold(),
          getPages: [
            GetPage(
              name: '/read',
              page: () => const ReadPage(),
              binding: BindingsBuilder(() {
                if (online) {
                  // All originals are already in the fixture's isolated file cache.
                  final reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
                  for (final (index, image) in fixture.images.take(count).indexed) {
                    reader.state.thumbnails[index] = GalleryThumbnail(href: '/page/$index', isLarge: true, thumbUrl: '');
                    reader.state.images[index] = GalleryImage(url: image.url);
                  }
                  Get.put<ReadPageLogic>(reader);
                }
              }),
            ),
          ],
        ));
        Get.toNamed<void>('/read',
            arguments: ReadPageInfo(
              mode: online ? ReadMode.online : ReadMode.local,
              gid: online ? fixture.gid : null,
              token: online ? '0123456789' : null,
              galleryTitle: 'Slider fixture',
              initialIndex: 0,
              pageCount: count,
              images: fixture.images.take(count).toList(),
              readProgressRecordStorageKey: '${fixture.gid}',
              useSuperResolution: false,
            ));
        await tester.pump();
        final reader = Get.find<ReadPageLogic>();
        await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && reader.state.visibleImageIndices.value.contains(0));
        await tester.pump(const Duration(milliseconds: 400));
        reader.toggleMenu();
        await tester.pumpAndSettle();
        await run(tester, reader);
        expect(tester.takeException(), isNull);
      } finally {
        await fixture.close(tester);
        clearMemoryImageCache();
      }
    }, variant: TargetPlatformVariant.only(platform), skip: !Platform.isMacOS);
  }

  double displayed(WidgetTester tester) {
    final control = tester.widget<Slider>(slider);
    final page = control.value.toInt();
    expect(find.text('$page'), findsWidgets);
    expect(find.text('$page/${control.max.toInt()}'), findsOneWidget);
    return control.value;
  }

  Future<TestGesture> press(WidgetTester tester) async {
    final drag = await tester.startGesture(tester.getCenter(slider), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 120));
    return drag;
  }

  Future<void> checkpoint(WidgetTester tester, int expected) async {
    final original = find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == expected);
    final decoded = find.descendant(of: original, matching: find.byType(DecodedReaderImage));
    await pumpUntil(tester, () => decoded.evaluate().isNotEmpty && !tester.binding.hasScheduledFrame);
    await tester.pump(const Duration(seconds: 5));
    final stored = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '${fixture.gid}'));
    expect(stored, '$expected');
  }

  for (final direction in [
    ReadDirection.left2rightList,
    ReadDirection.top2bottomList,
    ReadDirection.right2leftList,
    ReadDirection.left2rightSinglePage,
    ReadDirection.right2leftDoubleColumn,
  ]) {
    testSlider('$direction previews each drag frame independently of the painted original', direction, (tester, reader) async {
      final state = reader.state;
      final before = state.visibleImageIndices.value;
      final drag = await press(tester);
      var value = displayed(tester);
      expect(value, closeTo(11, 0.01));
      for (final dx in [25, 65, 140, -140]) {
        await drag.moveBy(Offset(reader.isInRight2LeftDirection ? -dx.toDouble() : dx.toDouble(), 0));
        await tester.pump(frame);
        final moved = displayed(tester);
        expect(moved, dx > 0 ? greaterThan(value) : lessThan(value));
        await tester.pump(frame);
        expect(displayed(tester), moved);
        expect(state.readPageInfo.currentImageIndex, 0);
        expect(state.visibleImageIndices.value, before);
        value = moved;
      }
      await checkpoint(tester, 0);
      expect(displayed(tester), value);
      final index = value.toInt() - 1;
      await drag.up();
      for (var i = 0; i < 8; i++) {
        await tester.pump(frame);
        expect(displayed(tester), index + 1);
      }
      await pumpUntil(tester, () => state.visibleImageIndices.value.contains(index) && state.imageContainerSizes[index] != null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(state.readPageInfo.currentImageIndex, index);
      await checkpoint(tester, index);
    });
  }

  for (final repeat in [false, true]) {
    testSlider('a distant list jump keeps its destination through overlapping frames, repeat=$repeat', ReadDirection.top2bottomList, (tester, reader) async {
      final state = reader.state;
      final drag = await press(tester);
      await drag.moveBy(const Offset(160, 0));
      await tester.pump(frame);
      final first = displayed(tester).toInt();
      await drag.up();
      await tester.pump(tick);
      expect(displayed(tester), first);
      expect(state.visibleImageIndices.value, [0]);
      int page = first;
      if (repeat) {
        final second = await tester.startGesture(tester.getCenter(slider), kind: PointerDeviceKind.mouse);
        await second.moveBy(const Offset(-90, 0));
        await tester.pump(tick);
        page = displayed(tester).toInt();
        expect(page, inExclusiveRange(1, first));
        await second.up();
      }
      bool overlap = false;
      for (int i = 0; i < 20; i++) {
        await tester.pump(tick);
        final visible = state.visibleImageIndices.value;
        overlap |= visible.isNotEmpty && visible.last - visible.first > 1;
        expect(displayed(tester), page);
        expect(state.readPageInfo.currentImageIndex, anyOf(0, page - 1));
      }
      expect(overlap, isTrue);
      expect(state.visibleImageIndices.value, contains(page - 1));
      await pumpUntil(tester, () => state.imageContainerSizes[page - 1] != null);
      await tester.pump(const Duration(milliseconds: 400));
      await checkpoint(tester, page - 1);
    }, online: true);
  }

  testSlider('a nearby target uses the decoded offset and keeps the existing animation', ReadDirection.left2rightList, (tester, reader) async {
    final position = (reader.layoutLogic as ListLayoutLogicMixin).scrollOffsetController.position;
    final drag = await press(tester);
    await drag.moveBy(const Offset(-175, 0));
    await tester.pump(frame);
    expect(displayed(tester).toInt(), 2);
    await drag.up();
    await tester.pump(tick);
    await tester.pump(tick);
    expect(position.isScrollingNotifier.value, isTrue);
    expect(position.pixels, inExclusiveRange(0, position.viewportDimension));
    for (var i = 0; i < 8; i++) {
      await tester.pump(tick);
      expect(displayed(tester), 2);
    }
    expect(reader.state.visibleImageIndices.value, [1]);
    expect(reader.state.readPageInfo.currentImageIndex, 1);
  }, online: true);

  testSlider('cancelling a short book drag restores the original and a new drag can reach the last page', ReadDirection.right2leftSinglePage,
      (tester, reader) async {
    final drag = await press(tester);
    await drag.moveBy(const Offset(-70, 0));
    await tester.pump(frame);
    expect(displayed(tester), inExclusiveRange(1, 2));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(displayed(tester), 1);
    expect(reader.state.visibleImageIndices.value, [0]);
    final again = await press(tester);
    await again.moveBy(const Offset(-300, 0));
    await tester.pump(frame);
    expect(displayed(tester), 2);
    await again.up();
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 0);
    await tester.pumpAndSettle();
    expect(displayed(tester), 1);
  }, count: 2);

  testSlider('a body press before the destination mounts releases the pending jump', ReadDirection.top2bottomList, (tester, reader) async {
    final drag = await press(tester);
    await drag.up();
    final pressBody = await tester.startGesture(const Offset(320, 300), kind: PointerDeviceKind.mouse);
    await tester.pump(frame);
    await pressBody.cancel();
    await tester.pump(frame);
    expect(displayed(tester), 1);
    binding.handlePointerEvent(const PointerScrollEvent(position: Offset(320, 300), scrollDelta: Offset(0, 155)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(frame);
    expect(reader.state.readPageInfo.currentImageIndex, 1);
    expect(displayed(tester), 2);
  }, online: true);

  testSlider('switching layouts and leaving discard the outstanding gesture', ReadDirection.top2bottomList, (tester, reader) async {
    final drag = await press(tester);
    expect(displayed(tester), greaterThan(1));
    readSetting.readDirection.value = ReadDirection.right2leftSinglePage;
    await pumpUntil(tester, () => reader.state.imageContainerSizes[0] != null && !tester.binding.hasScheduledFrame);
    await drag.moveBy(const Offset(120, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(displayed(tester), 1);
    final next = await press(tester);
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
    await next.up();
    await tester.pump(frame);
    expect(reader.state.readPageInfo.currentImageIndex, 0);
  });

  for (final action in ['wheel', 'keyboard', 'trackpad']) {
    testSlider('a $action turn interrupts the incoming list before mount', ReadDirection.top2bottomList, (tester, reader) async {
      final drag = await press(tester);
      await drag.up();
      readSetting.turnPageMode.value = TurnPageMode.screen;
      if (action == 'wheel') {
        binding.handlePointerEvent(const PointerScrollEvent(position: Offset(320, 300), scrollDelta: Offset(0, 155)));
      } else if (action == 'trackpad') {
        const point = Offset(320, 300);
        final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
        await pad.panZoomStart(point);
        for (int i = 1; i <= 8; i++) {
          await pad.panZoomUpdate(point, pan: Offset(0, -110.0 * i), timeStamp: Duration(milliseconds: i * 50));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await pad.panZoomEnd(timeStamp: const Duration(milliseconds: 800));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      }
      for (int i = 0; i < 20; i++) {
        await tester.pump(frame);
        expect(displayed(tester), lessThanOrEqualTo(2));
      }
      expect(reader.state.visibleImageIndices.value, contains(1));
      expect(displayed(tester), 2);
    }, online: true);
  }

  testSlider('leaving during a cross-fade saves only the last settled original', ReadDirection.top2bottomList, (tester, reader) async {
    final drag = await press(tester);
    await drag.up();
    for (int i = 0; i < 4; i++) {
      await tester.pump(tick);
    }
    expect(reader.state.readPageInfo.currentImageIndex, 0);
    Get.back<void>();
    await pumpUntil(tester, () => !Get.isRegistered<ReadPageLogic>());
    final stored = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: '${fixture.gid}'));
    expect(stored, '0');
  }, online: true);

  testSlider('a one-page book ignores slider drags', ReadDirection.top2bottomList, (tester, reader) async {
    final drag = await press(tester);
    await drag.moveBy(const Offset(80, 0));
    await drag.up();
    await tester.pump(frame);
    expect(displayed(tester), 1);
    expect(reader.state.visibleImageIndices.value, [0]);
  }, count: 1);

  testSlider('other platforms retain the original integral slider callback', ReadDirection.left2rightList, (tester, reader) async {
    final control = tester.widget<Slider>(slider);
    expect(control.onChangeStart, isNull);
    control.onChanged!(4.75);
    expect(reader.state.readPageInfo.currentImageIndex, 3);
    expect(reader.sliderValue, 4);
  }, platform: TargetPlatform.linux);
}
