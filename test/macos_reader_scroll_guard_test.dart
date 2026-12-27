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
  final fixture = ReaderWorkflowFixture(74, 4);
  setUp(fixture.install);

  ReadPageInfo book(String name) => ReadPageInfo(
        mode: ReadMode.local,
        galleryTitle: name,
        initialIndex: 0,
        pageCount: fixture.pageCount,
        images: fixture.images,
        readProgressRecordStorageKey: name,
        useSuperResolution: false,
      );

  void testReader(String description, ReadDirection direction, Future<void> Function(WidgetTester, ReadPageLogic) body) {
    testWidgets(description, (tester) async {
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
        Get.toNamed<void>('/reader', arguments: book('First'));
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

  for (final direction in [ReadDirection.left2rightList, ReadDirection.right2leftList, ReadDirection.top2bottomList]) {
    testReader('$direction releases the tap guard on immediate exit after a jump', direction, (tester, reader) async {
      final list = reader.layoutLogic as ListLayoutLogicMixin;
      list.scrollOffsetController.jumpTo(value: 100);
      expect(list.scrollOffsetController.position.pixels, 100);
      expect(reader.state.isScrolling, isTrue);
      // Do not advance the clock to drain the guard before unmounting.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(reader.state.isScrolling, isFalse);
    });
  }

  void repeatEnd(ScrollPosition position) {
    final source = position.context.notificationContext!;
    ScrollEndNotification(metrics: position.copyWith(), context: source).dispatch(source);
  }

  testReader('a repeat end protects the menu through 299 ms after the last end', ReadDirection.left2rightSinglePage, (tester, reader) async {
    reader.jump2ImageIndex(1);
    await tester.pump(const Duration(milliseconds: 100));
    repeatEnd((reader.layoutLogic as HorizontalPageLayoutLogic).pageController.position);
    await tester.pump(const Duration(milliseconds: 299));
    expect(reader.state.isScrolling, isTrue);
    const center = Offset(320, 260);
    await tester.tapAt(center);
    await tester.pump();
    expect(reader.state.isMenuOpen, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reader.state.isScrolling, isFalse);
    await tester.tapAt(center);
    await tester.pump();
    expect(reader.state.isMenuOpen, isTrue);
  });

  testReader('a restarted scroll outlives both previous ends', ReadDirection.right2leftList, (tester, reader) async {
    final position = (reader.layoutLogic as ListLayoutLogicMixin).scrollOffsetController.position;
    position.jumpTo(100);
    await tester.pump(const Duration(milliseconds: 50));
    repeatEnd(position);
    await tester.pump(const Duration(milliseconds: 50));
    final move = position.animateTo(200, duration: const Duration(milliseconds: 600), curve: Curves.linear);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(position.isScrollingNotifier.value, isTrue);
    expect(reader.state.isScrolling, isTrue);
    position.jumpTo(position.pixels);
    await move;
    await tester.pump(const Duration(milliseconds: 299));
    expect(reader.state.isScrolling, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reader.state.isScrolling, isFalse);
  });

  for (final last in [Axis.horizontal, Axis.vertical]) {
    testReader('overlapping fit-width scrolls protect taps until 300 ms after $last stops', ReadDirection.left2rightSinglePageFitWidth, (tester, reader) async {
      final image = tester.element(find.byType(DecodedReaderImage).hitTestable().first);
      final inner = Scrollable.of(image, axis: Axis.vertical).position;
      final pages = (reader.layoutLogic as HorizontalPageLayoutLogic).pageController;
      final moving = last == Axis.horizontal ? pages.position : inner;
      if (last == Axis.horizontal) {
        reader.toNext();
      } else {
        inner.animateTo(80, duration: const Duration(milliseconds: 200), curve: Curves.ease);
      }
      await tester.pump();
      if (last == Axis.horizontal) {
        inner.jumpTo(80);
      } else {
        reader.jump2ImageIndex(1);
      }
      expect(moving.isScrollingNotifier.value, isTrue);
      // The first frame past the 200 ms animation issues the second end.
      await tester.pump(const Duration(milliseconds: 201));
      expect(moving.isScrollingNotifier.value, isFalse);
      expect(pages.page, 1);
      expect(inner.pixels, 80);
      await tester.pump(const Duration(milliseconds: 299));
      expect(reader.state.isScrolling, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(reader.state.isScrolling, isFalse);
    });
  }

  testReader('replacing a strip after a jump preserves its pending deadline', ReadDirection.top2bottomList, (tester, reader) async {
    final position = (reader.layoutLogic as ListLayoutLogicMixin).scrollOffsetController.position;
    final source = position.context.notificationContext!;
    position.jumpTo(100);
    await tester.pump(const Duration(milliseconds: 50));
    expect(reader.state.isScrolling, isTrue);
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    await tester.pump();
    await tester.pump();
    expect(source.mounted, isFalse);
    expect(reader.layoutLogic, isA<HorizontalPageLayoutLogic>());
    await tester.pump(const Duration(milliseconds: 249));
    expect(reader.state.isScrolling, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reader.state.isScrolling, isFalse);
  });

  testReader('covering the reader preserves the original tap deadline', ReadDirection.right2leftSinglePage, (tester, reader) async {
    final route = ModalRoute.of(tester.element(find.byType(ReadPage)))!;
    final navigator = route.navigator!;
    reader.jump2ImageIndex(1);
    navigator.push(PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => const Scaffold(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(route.isCurrent, isFalse);
    expect(reader.state.isScrolling, isTrue);
    navigator.pop();
    await tester.pump(const Duration(milliseconds: 99));
    expect(route.isCurrent, isTrue);
    expect(reader.state.isScrolling, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reader.state.isScrolling, isFalse);
  });

  testReader('switching books releases the old guard while keeping the route', ReadDirection.left2rightSinglePage, (tester, reader) async {
    final host = tester.state(find.byType(ReadPage));
    reader.jump2ImageIndex(1);
    expect(reader.state.isScrolling, isTrue);
    // Start at the handoff after the adjacent book has loaded.
    reader.isSwitchingGallery = true;
    reader.switchGalleryHandler!(book('Next'));
    await tester.pump();
    expect(reader.isClosed, isTrue);
    expect(reader.state.isScrolling, isFalse);
    await tester.pump();
    final next = Get.find<ReadPageLogic>();
    expect(tester.state(find.byType(ReadPage)), same(host));
    expect(next.state.readPageInfo.galleryTitle, 'Next');
    expect(next.state.isScrolling, isFalse);
    await pumpUntil(tester, () => find.byType(DecodedReaderImage).hitTestable().evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  });
}
