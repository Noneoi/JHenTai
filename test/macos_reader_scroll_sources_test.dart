import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/setting/read_setting.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(75, 4);
  setUp(fixture.install);

  void testReader(String name, ReadDirection direction, Future<void> Function(WidgetTester, ReadPageLogic) body) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 520);
      addTearDown(tester.view.reset);
      readSetting.readDirection.value = direction;
      readSetting.showThumbnails.value = false;
      try {
        await tester.pumpWidget(GetMaterialApp(
          home: const Scaffold(),
          getPages: [GetPage(name: '/reader', page: () => const ReadPage())],
        ));
        Get.toNamed<void>('/reader',
            arguments: ReadPageInfo(
              mode: ReadMode.local,
              galleryTitle: 'Scroll sources',
              initialIndex: 0,
              pageCount: fixture.pageCount,
              images: fixture.images,
              readProgressRecordStorageKey: 'scroll-sources',
              useSuperResolution: false,
            ));
        await pumpUntil(tester, () => find.byType(DecodedReaderImage).hitTestable().evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        final reader = Get.find<ReadPageLogic>();
        expect(reader.state.isScrolling, isFalse);
        await body(tester, reader);
      } finally {
        await fixture.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  Future<void> checkDeadline(WidgetTester tester, ReadPageLogic reader) async {
    await tester.pump(const Duration(milliseconds: 299));
    expect(reader.state.isScrolling, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reader.state.isScrolling, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(const Offset(320, 260));
    await tester.pump();
    expect(reader.state.isMenuOpen, isTrue);
  }

  for (final last in [Axis.horizontal, Axis.vertical]) {
    testReader('an early end cannot release taps during a long $last scroll', ReadDirection.left2rightSinglePageFitWidth, (tester, reader) async {
      final image = tester.element(find.byType(DecodedReaderImage).hitTestable().first);
      final inner = Scrollable.of(image, axis: Axis.vertical).position;
      final pages = (reader.layoutLogic as HorizontalPageLayoutLogic).pageController;
      final moving = last == Axis.horizontal ? pages.position : inner;
      const duration = Duration(milliseconds: 1300);
      final motion = last == Axis.horizontal
          ? pages.animateToPage(1, duration: duration, curve: Curves.linear)
          : inner.animateTo(80, duration: duration, curve: Curves.linear);
      await tester.pump();
      if (last == Axis.horizontal) {
        inner.jumpTo(80);
      } else {
        pages.jumpToPage(1);
      }
      for (final step in [300, 701]) {
        await tester.pump(Duration(milliseconds: step));
        expect(moving.isScrollingNotifier.value, isTrue);
        expect(reader.state.isScrolling, isTrue);
      }
      // Measure the guard from the frame where the real position stops.
      await tester.pump(const Duration(milliseconds: 300));
      expect(moving.isScrollingNotifier.value, isFalse);
      await motion;
      expect(pages.page, 1);
      expect(inner.pixels, 80);
      await checkDeadline(tester, reader);
    });
  }

  testReader('removing a moving strip releases the tap guard without a scroll end', ReadDirection.top2bottomList, (tester, reader) async {
    final position = (reader.layoutLogic as ListLayoutLogicMixin).scrollOffsetController.position;
    final source = position.context.notificationContext!;
    final move = position.animateTo(200, duration: const Duration(seconds: 2), curve: Curves.linear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(position.isScrollingNotifier.value, isTrue);
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    await tester.pump();
    await tester.pump();
    expect(source.mounted, isFalse);
    await move;
    expect(reader.layoutLogic, isA<HorizontalPageLayoutLogic>());
    await checkDeadline(tester, reader);
  });

  for (final end in [true, false]) {
    testReader('an unverified scroll start cannot lock the menu indefinitely (end: $end)', ReadDirection.left2rightSinglePage, (tester, reader) async {
      final position = (reader.layoutLogic as HorizontalPageLayoutLogic).pageController.position;
      final dispatch = position.context.notificationContext!;
      final source = tester.element(find.byType(ReadPage));
      expect(source.findAncestorStateOfType<ScrollableState>(), isNull);
      ScrollStartNotification(metrics: position.copyWith(), context: source).dispatch(dispatch);
      expect(reader.state.isScrolling, isTrue);
      if (end) {
        await tester.pump(const Duration(milliseconds: 100));
        ScrollEndNotification(metrics: position.copyWith(), context: dispatch).dispatch(dispatch);
      }
      await checkDeadline(tester, reader);
    });
  }
}
