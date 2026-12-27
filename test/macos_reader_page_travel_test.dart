import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';
import 'package:jhentai/src/pages/setting/read/setting_read_page.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
// ignore: implementation_imports
import 'package:photo_view/src/core/photo_view_core.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_file_channel.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(52, 4);
  setUp(fixture.install);

  Finder frame(int page) => find.descendant(
        of: find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == page),
        matching: find.byType(DecodedReaderImage),
      );
  PhotoViewCoreState photo(WidgetTester tester, int page) => tester.element(frame(page).first).findAncestorStateOfType<PhotoViewCoreState>()!;

  Future<void> shown(WidgetTester tester, int page) async {
    await pumpUntil(
        tester,
        () =>
            frame(page).evaluate().isNotEmpty && Get.find<ReadPageLogic>().state.visibleImageIndices.value.contains(page) && !tester.binding.hasScheduledFrame);
  }

  Future<ReadPageLogic> book(WidgetTester tester, [String name = 'Travel fixture']) async {
    Get.toNamed<void>('/reader',
        arguments: ReadPageInfo(
          mode: ReadMode.local,
          galleryTitle: name,
          initialIndex: 0,
          pageCount: fixture.pageCount,
          images: fixture.images,
          readProgressRecordStorageKey: name,
          useSuperResolution: false,
        ));
    await shown(tester, 0);
    return Get.find<ReadPageLogic>();
  }

  Future<ReadPageLogic> open(WidgetTester tester, ReadDirection direction) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 520);
    addTearDown(tester.view.reset);
    final layout = styleSetting.actualLayout;
    styleSetting.actualLayout = LayoutMode.desktop;
    addTearDown(() => styleSetting.actualLayout = layout);
    readSetting.readDirection.value = direction;
    readSetting.showThumbnails.value = false;
    await tester.runAsync(() async {
      for (final (index, size) in [(800, 320), (240, 720), (520, 520), (400, 300)].indexed) {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(size.$1, size.$2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${pathService.tempDir.path}/$index.png').writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
        picture.dispose();
      }
    });
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [GetPage(name: '/reader', page: () => const ReadPage())],
    ));
    return book(tester);
  }

  Future<void> toggleLock(WidgetTester tester, ReadPageLogic reader, {required bool unlock}) async {
    reader.toggleMenu();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip((unlock ? 'unlockSinglePageZoom' : 'lockSinglePageZoom').tr));
    await tester.pumpAndSettle();
    reader.toggleMenu();
    await tester.pumpAndSettle();
  }

  for (final direction in [ReadDirection.left2rightList, ReadDirection.right2leftList, ReadDirection.top2bottomList]) {
    testWidgets('$direction keeps the reading position when the local preload distance changes', (tester) async {
      try {
        final reader = await open(tester, direction);
        ScrollablePositionedList list() => tester.widget(find.byType(ScrollablePositionedList));
        final controller = list().scrollOffsetController!;
        final axis = controller.position.axisDirection;
        expect(list().physics, same(const ClampingScrollPhysics()));
        final unit = list().minCacheExtent! / readSetting.preloadDistanceLocal.value;
        controller.jumpTo(value: 100);
        await shown(tester, 0);
        final visible = reader.state.visibleImageIndices.value;
        expect(visible, contains(0));

        for (final distance in [2, 0, 1, 3, 8, 10]) {
          readSetting.preloadDistanceLocal.value = distance;
          // Growing the cache can start real asynchronous file reads.
          await shown(tester, 0);
          expect(list().minCacheExtent, distance * unit);
          expect(controller.position.physics.runtimeType == ClampingScrollPhysics, distance > 2);
          expect(controller.position.pixels, 100);
          expect(controller.position.axisDirection, axis);
          expect(reader.state.visibleImageIndices.value, visible);
          expect(frame(0), findsOneWidget);
        }
        // Let ScrollStatusListener clear the scroll flag set by jumpTo.
        await tester.pump(const Duration(milliseconds: 300));
        expect(reader.state.isScrolling, isFalse);
      } finally {
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  testWidgets('the reader carries the normal fitted ratio on turns and jumps, and unlocks cached pages', (tester) async {
    try {
      readSetting.preloadPageCountLocal.value = 1;
      readSetting.holdToZoom.value = true;
      final reader = await open(tester, ReadDirection.left2rightSinglePage);
      final first = photo(tester, 0);
      first.controller.updateMultiple(scale: 1.5, position: const Offset(23, -9));
      await tester.pumpAndSettle();
      await toggleLock(tester, reader, unlock: false);
      expect(first.position, const Offset(23, -9));
      final hold = await tester.startGesture(const Offset(320, 260), kind: PointerDeviceKind.mouse);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 5));
      expect(first.scale, 2.5);
      final held = first.position;
      expect(reader.panZoomedPage(AxisDirection.left), isTrue);
      expect(first.position.dx, greaterThan(held.dx));
      reader.toNext();
      await shown(tester, 1);
      await hold.up();
      final tall = photo(tester, 1);
      expect(tall.scale, 1.5);
      expect(tall.position, Offset.zero);
      tall.controller.updateMultiple(scale: 1.8, position: const Offset(15, 70));
      await tester.pumpAndSettle();
      reader.toPrev();
      await shown(tester, 0);
      expect(photo(tester, 0).scale, 1.8);
      expect(photo(tester, 0).position, Offset.zero);
      expect(reader.state.imageContainerSizes[3], isNull);
      reader.jump2ImageIndex(3);
      await shown(tester, 3);
      final last = photo(tester, 3);
      expect(last.scale, 1.8);
      expect(last.position, Offset.zero);
      last.controller.scale = 3.2; // A pinch can briefly overshoot before settling.
      reader.jump2ImageIndex(2);
      await shown(tester, 2);
      expect(photo(tester, 2).scale, 2.5);
      await toggleLock(tester, reader, unlock: true);
      expect(photo(tester, 2).scale, 1);
      reader.jump2ImageIndex(3);
      await shown(tester, 3);
      expect(photo(tester, 3), same(last));
      expect(last.scale, 1);
      expect(last.position, Offset.zero);
      last.controller.scale = 1.7;
      await toggleLock(tester, reader, unlock: false);
      Get.back<void>();
      await tester.pumpAndSettle();
      final next = await book(tester, 'Another book');
      expect(next.singlePageZoom.locked.value, isFalse);
      expect(photo(tester, 0).scale, 1);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('physical corners use the decoded crop and the fit-width scroll range through resize and RTL turns', (tester) async {
    final crop = Completer<Map<String, Object>>();
    int cropRequests = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(macosReaderPageOperations, (call) async {
      if (call.method != 'detectWhiteMargins') {
        return readerFileOperation(call);
      }
      if ((call.arguments['path'] as String).endsWith('/1.png')) {
        cropRequests++;
        return crop.future;
      }
      return {'status': 'unchanged'};
    });
    try {
      readSetting.trimReaderMargins.value = true;
      readSetting.enableDoubleTapToScaleUp.value = true;
      readSetting.doubleTapZoomFactor.value = 1.5;
      final reader = await open(tester, ReadDirection.right2leftSinglePageFitWidth);
      final old = jsonDecode(readSetting.toConfigString()) as Map..remove('singlePageStartCorner');
      expect((ReadSetting()..applyBeanConfig(jsonEncode(old))).singlePageStartCorner.value, ReaderStartCorner.automatic);
      final settings = reader.openReadSetting(tester.element(find.byType(ReadPage)));
      await tester.pumpAndSettle();
      final dropdown = find.byType(DropdownButton<ReaderStartCorner>);
      await tester.scrollUntilVisible(dropdown, 170, scrollable: find.descendant(of: find.byType(SettingReadPage), matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('readerBottomRight'.tr).last);
      await tester.pumpAndSettle();
      expect((ReadSetting()..applyBeanConfig(readSetting.toConfigString())).singlePageStartCorner.value, ReaderStartCorner.bottomRight);
      await tester.tapAt(const Offset(12, 260));
      await tester.pumpAndSettle();
      await settings;

      await tester.tapAt(const Offset(220, 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(220, 200));
      await tester.pumpAndSettle();
      Rect rect(int page) {
        final image = tester.renderObject<RenderBox>(frame(page).first);
        return Rect.fromPoints(image.localToGlobal(Offset.zero), image.localToGlobal(image.size.bottomRight(Offset.zero)));
      }

      final wide = rect(0);
      expect(photo(tester, 0).scale, 1.5);
      expect(wide.right, closeTo(640, 0.01));
      expect(wide.center.dy, closeTo(260, 0.01));
      tester.view.physicalSize = const Size(640, 340);
      await shown(tester, 0);
      expect((rect(0).bottomRight - const Offset(640, 340)).distance, lessThan(0.01));
      tester.view.physicalSize = const Size(640, 520);
      await shown(tester, 0);
      expect(rect(0).center.dy, closeTo(260, 0.01));
      await toggleLock(tester, reader, unlock: false);
      reader.toNext();
      await shown(tester, 1);
      expect(rect(1).bottomRight, const Offset(640, 520));
      await pumpUntil(tester, () => cropRequests == 1);
      ({Rect image, double scale, Offset pan, double scroll, double extent}) viewport() {
        final view = photo(tester, 1);
        final scroll = Scrollable.of(tester.element(frame(1).first)).position;
        return (image: rect(1), scale: view.scale, pan: view.position, scroll: scroll.pixels, extent: scroll.maxScrollExtent);
      }

      final beforeMenu = viewport();
      expect(beforeMenu.scroll, 1400);
      await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await tester.pump();
      expect(viewport(), beforeMenu);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsOneWidget);
      expect(viewport(), beforeMenu);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsNothing);
      expect(viewport(), beforeMenu);

      crop.complete({
        'status': 'cropped',
        'bounds': [0.25, 0.125, 0.75, 0.875],
        'width': 240,
        'height': 720
      });
      final cropped = find.descendant(of: frame(1), matching: find.byWidgetPredicate((w) => w is ExtendedRawImage && w.sourceRect != null));
      await pumpUntil(tester, () => cropped.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(rect(1).height / rect(1).width, closeTo(540 / 120, 0.001));
      expect((rect(1).bottomRight - const Offset(640, 520)).distance, lessThan(0.01));
      for (final corner in [ReaderStartCorner.bottomLeft, ReaderStartCorner.topLeft, ReaderStartCorner.topRight]) {
        readSetting.singlePageStartCorner.value = corner;
        await tester.pumpAndSettle();
        final target = corner.alignment!;
        expect((target.withinRect(rect(1)) - target.alongSize(const Size(640, 520))).distance, lessThan(0.01));
      }
      tester.view.physicalSize = const Size(420, 400);
      await shown(tester, 1);
      expect((rect(1).topRight - const Offset(420, 0)).distance, lessThan(0.01));
      for (int i = 0; i < 12; i++) {
        expect(reader.panZoomedPage(AxisDirection.down), isTrue);
      }
      await tester.pumpAndSettle();
      final afterPan = rect(1);
      expect(afterPan.top, lessThan(-700));
      final middle = viewport();
      expect(middle.scroll, inExclusiveRange(0, middle.extent));
      final drawer = reader.openReadSetting(tester.element(find.byType(ReadPage)));
      await tester.pumpAndSettle();
      expect(find.byType(SettingReadPage), findsOneWidget);
      expect(viewport(), middle);
      await tester.tapAt(const Offset(12, 250));
      await tester.pumpAndSettle();
      await drawer;
      expect(viewport(), middle);
      expect(cropRequests, 1);
      final requests = cropRequests;
      readSetting.readerImageBrightness.value = 80;
      await tester.pumpAndSettle();
      expect(rect(1), afterPan);
      expect(cropRequests, requests);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    } finally {
      messenger.setMockMethodCallHandler(macosReaderPageOperations, null);
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('a shared key pans the painted target, repeats at its edge and yields to editing and window focus', (tester) async {
    final old = keyboardShortcutSetting;
    const j = LogicalKeyboardKey.keyJ;
    keyboardShortcutSetting = KeyboardShortcutSetting()
      ..applyBeanConfig(jsonEncode({
        'toRight': {'type': 'keyboard', 'keyId': j.keyId},
        'back': {'type': 'mouseButton5'},
        'toNext': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.pageDown.keyId},
          {'type': 'mouseButton4'}
        ],
        'panLeft': [
          {'type': 'mouseButton4'},
          null
        ],
        'panDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId},
          null
        ],
      }));
    addTearDown(() => keyboardShortcutSetting = old);
    try {
      final reader = await open(tester, ReadDirection.right2leftSinglePage);
      reader.jump2ImageIndex(1);
      await shown(tester, 1);
      final settings = reader.openReadSetting(tester.element(find.byType(ReadPage)));
      await tester.pumpAndSettle();
      Finder list(Type type) => find.descendant(of: find.byType(type), matching: find.byType(Scrollable)).first;
      final shortcuts = find.text('keyboardShortcuts'.tr);
      await tester.scrollUntilVisible(shortcuts, 240, scrollable: list(SettingReadPage));
      await tester.pumpAndSettle();
      await tester.ensureVisible(shortcuts);
      await tester.tap(shortcuts);
      await tester.pumpAndSettle();
      final backRow = find.byKey(const ValueKey(ReadAction.back));
      await tester.scrollUntilVisible(backRow, 120, scrollable: list(SettingKeyboardShortcutsPage));
      expect(find.descendant(of: backRow, matching: find.text('mouseButton5Name'.tr)), findsOneWidget);
      final row = find.byKey(const ValueKey(ReadAction.panRight));
      await tester.scrollUntilVisible(row, 200, scrollable: list(SettingKeyboardShortcutsPage));
      final key = find.descendant(of: row, matching: find.text('+')).first;
      await tester.pumpAndSettle();
      await tester.ensureVisible(key);
      await tester.tap(key);
      await tester.pump();
      await tester.sendKeyEvent(j);
      await tester.pumpAndSettle();
      final stored = KeyboardShortcutSetting()..applyBeanConfig(keyboardShortcutSetting.toConfigString());
      expect(stored.bindingsFor(ReadAction.panRight).first, ReadActionBinding.keyboard(j.keyId));
      expect(stored.bindingsFor(ReadAction.toRight).first, ReadActionBinding.keyboard(j.keyId));
      expect(stored.bindingsFor(ReadAction.back).first, const ReadActionBinding.mouseButton5());
      expect(stored.isBindingConflictingWithSlot(ReadActionBinding.keyboard(j.keyId), ReadAction.panLeft, 0), isTrue);
      expect(stored.isBindingConflictingWithSlot(const ReadActionBinding.mouseButton5(), ReadAction.panLeft, 0), isTrue);
      await tester.sendKeyEvent(j);
      expect(reader.state.readPageInfo.currentImageIndex, 1);
      await tester.tapAt(const Offset(12, 250));
      await tester.pumpAndSettle();
      await settings;
      await tester.sendKeyEvent(j);
      await shown(tester, 0);
      reader.jump2ImageIndex(2);
      await shown(tester, 2);
      final square = photo(tester, 2);
      square.controller.scale = 1.8;
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(j);
      expect(square.position.dx, -128);
      for (int i = 0; i < 6; i++) {
        await tester.sendKeyRepeatEvent(j);
      }
      await tester.sendKeyUpEvent(j);
      expect(square.position.dx, closeTo(-(520 * 1.8 - 640) / 2, 0.01));
      expect(reader.state.readPageInfo.currentImageIndex, 2);
      await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse, buttons: kForwardMouseButton);
      expect(square.position.dx, closeTo(-20, 0.01));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(square.position.dy, -104);
      square.controller.position = Offset.zero;
      await tester.pumpAndSettle();
      reader.state.showTapZoneGuide = true;
      await tester.sendKeyEvent(j);
      reader.state.showTapZoneGuide = false;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.sendKeyEvent(j);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final onViewFocus = tester.platformDispatcher.onViewFocusChange!;
      onViewFocus(ui.ViewFocusEvent(viewId: tester.view.viewId, state: ui.ViewFocusState.unfocused, direction: ui.ViewFocusDirection.undefined));
      await tester.sendKeyEvent(j);
      expect(square.position, Offset.zero);
      onViewFocus(ui.ViewFocusEvent(viewId: tester.view.viewId, state: ui.ViewFocusState.focused, direction: ui.ViewFocusDirection.undefined));
      final modal = showDialog<void>(context: tester.element(find.byType(ReadPage)), builder: (_) => const AlertDialog(content: TextField(autofocus: true)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'jj');
      await tester.sendKeyEvent(j);
      expect(find.text('jj'), findsOneWidget);
      expect(square.position, Offset.zero);
      Get.back<void>();
      await tester.pumpAndSettle();
      await modal;
      reader.state.focusNode.requestFocus();
      await tester.pump();
      reader.openPageText(2);
      await tester.pumpAndSettle();
      final close = find.byIcon(Icons.close).hitTestable().last;
      Focus.of(tester.element(close)).requestFocus();
      await tester.pump();
      expect(reader.state.focusNode.hasPrimaryFocus, isFalse);
      await tester.sendKeyEvent(j);
      expect(square.position, Offset.zero);
      await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse, buttons: kBackMouseButton);
      await tester.pumpAndSettle();
      expect(reader.pageText, isNull);
      expect(find.byType(ReadPage), findsOneWidget);
      readSetting.readDirection.value = ReadDirection.top2bottomList;
      await shown(tester, 2);
      final strip = photo(tester, 2);
      final listPosition = Get.find<VerticalListLayoutLogic>().state.scrollOffsetController.position;
      final beforeScroll = listPosition.pixels;
      strip.controller.scale = 1.5;
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(j);
      expect(strip.position.dx, -128);
      expect(listPosition.pixels, beforeScroll);
      readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
      await shown(tester, 2);
      final spread = photo(tester, 2);
      expect(photo(tester, 1), same(spread));
      spread.controller.scale = 1.5;
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(j);
      expect(spread.position.dx, -128);
      await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse, buttons: kBackMouseButton);
      await tester.pumpAndSettle();
      expect(find.byType(ReadPage), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}
