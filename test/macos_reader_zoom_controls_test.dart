import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:photo_view/src/core/photo_view_core.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(42, 3);
  setUp(fixture.install);

  Future<ReadPageLogic> open(WidgetTester tester, ReadDirection direction) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 520);
    addTearDown(tester.view.reset);
    readSetting.readDirection.value = direction;
    readSetting.showThumbnails.value = false;
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [GetPage(name: '/reader', page: () => const ReadPage())],
    ));
    Get.toNamed<void>('/reader', arguments: ReadPageInfo(
      mode: ReadMode.local, galleryTitle: 'Zoom fixture', initialIndex: 0,
      pageCount: fixture.pageCount, images: fixture.images,
      readProgressRecordStorageKey: 'zoom-fixture', useSuperResolution: false,
    ));
    await pumpUntil(tester, () => find.byType(DecodedReaderImage).hitTestable().evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    return Get.find<ReadPageLogic>();
  }

  testWidgets('double tap toggles the fitted view in all four layouts and keeps tap-drag zoom', (tester) async {
    try {
      final legacy = jsonDecode(readSetting.toConfigString()) as Map<String, dynamic>;
      legacy.remove('doubleTapZoomFactor');
      legacy['enableDoubleTapToScaleUp'] = true;
      readSetting.applyBeanConfig(jsonEncode(legacy));
      expect(readSetting.doubleTapZoomFactor.value, 2.5);
      readSetting.doubleTapZoomFactor.value = 1.5;
      readSetting.enableTapDragToScaleUp.value = true;
      await open(tester, ReadDirection.left2rightSinglePage);

      Future<void> doubleTap(Offset point) async {
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
      }

      for (final direction in [
        ReadDirection.left2rightSinglePage, ReadDirection.right2leftDoubleColumn,
        ReadDirection.right2leftList, ReadDirection.top2bottomList,
      ]) {
        readSetting.readDirection.value = direction;
        await tester.pump();
        final visible = find.byType(DecodedReaderImage).hitTestable();
        await pumpUntil(tester, () => visible.evaluate().isNotEmpty);
        final image = visible.first;
        await tester.pumpAndSettle();
        final box = tester.renderObject<RenderBox>(image);
        final photo = tester.element(image).findAncestorStateOfType<PhotoViewCoreState>()!;
        final point = tester.getCenter(image).translate(10, -15);
        final original = box.globalToLocal(point);
        await doubleTap(point);
        expect(photo.scale, closeTo(1.5, 0.0001), reason: direction.name);
        expect((box.globalToLocal(point) - original).distance, lessThan(0.01), reason: direction.name);
        await doubleTap(point);
        expect(photo.scale, 1, reason: direction.name);
        expect(photo.position, Offset.zero, reason: direction.name);
      }

      const point = Offset(320, 230);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 60));
      final drag = await tester.startGesture(point);
      await drag.moveBy(const Offset(0, 60));
      await drag.up();
      await tester.pumpAndSettle();
      final photo = tester.element(find.byType(DecodedReaderImage).hitTestable().first).findAncestorStateOfType<PhotoViewCoreState>()!;
      expect(photo.scale, greaterThan(1.5));
      await tester.pump(const Duration(milliseconds: 350));
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('mouse hold follows the original decoded point and restores the hand-adjusted page', (tester) async {
    try {
      readSetting.holdToZoom.value = true;
      final reader = await open(tester, ReadDirection.left2rightSinglePage);
      final image = find.byType(DecodedReaderImage).hitTestable().first;
      final box = tester.renderObject<RenderBox>(image);
      final photo = tester.element(image).findAncestorStateOfType<PhotoViewCoreState>()!;
      photo.controller.updateMultiple(scale: 1.2, position: const Offset(14, -9));
      await tester.pumpAndSettle();
      final before = photo.controller.value;
      final oldState = photo.scaleStateController.scaleState;
      const start = Offset(300, 230);
      const end = Offset(390, 285);
      final firstPoint = box.globalToLocal(start);
      final secondPoint = box.globalToLocal(end);

      Future<TestGesture> hold() async {
        final mouse = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
        await tester.pump();
        expect(photo.scale, closeTo(2.4, 0.0001));
        return mouse;
      }

      final mouse = await hold();
      expect((box.globalToLocal(start) - firstPoint).distance, lessThan(0.01));
      await mouse.moveTo(end);
      await tester.pump();
      expect((box.globalToLocal(end) - secondPoint).distance, lessThan(0.01));
      await mouse.up();
      await tester.pump();
      expect(photo.controller.value, before);
      expect(photo.scaleStateController.scaleState, oldState);

      await (await hold()).cancel();
      await tester.pump();
      expect(photo.controller.value, before);

      final interrupted = await hold();
      reader.state.focusNode.unfocus();
      await tester.pump();
      expect(photo.controller.value, before);
      await interrupted.moveTo(end);
      await interrupted.up();
      reader.state.focusNode.requestFocus();
      await tester.pump();

      final previousPage = await hold();
      reader.jump2ImageIndex(1);
      await tester.pumpAndSettle();
      expect(photo.controller.value, before);
      await previousPage.moveTo(end);
      await previousPage.up();
      final next = tester.element(image).findAncestorStateOfType<PhotoViewCoreState>()!;
      expect(next, isNot(same(photo)));
      expect(next.scale, 1.0);
      expect(next.position, Offset.zero);

      await tester.tapAt(start, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsOneWidget);
      Get.back<void>();
      await tester.pumpAndSettle();
      readSetting.holdToZoom.value = false;
      await tester.pump();
      await tester.longPressAt(start, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}
