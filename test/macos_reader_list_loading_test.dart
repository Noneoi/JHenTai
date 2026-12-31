import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart' show ExtendedImage;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_list_physics.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

  ReadPageState reader([ReadMode mode = ReadMode.local]) {
    final state = ReadPageState(ReadPageInfo(
      mode: mode,
      gid: mode == ReadMode.local ? null : 1,
      galleryTitle: 'List loading fixture',
      initialIndex: 0,
      pageCount: 20,
      images: const [],
      readProgressRecordStorageKey: 'list-loading',
      useSuperResolution: false,
    ));
    addTearDown(state.dispose);
    return state;
  }

  setUp(() {
    final previous = readSetting;
    readSetting = ReadSetting();
    readSetting.preloadDistanceLocal.value = 2;
    addTearDown(() => readSetting = previous);
  });

  testWidgets('sources without an active online window keep the original clamping physics', (tester) async {
    for (final mode in [ReadMode.online, ReadMode.archive, ReadMode.downloaded]) {
      expect(readerListPhysics(reader(mode)), same(const ClampingScrollPhysics()));
    }
  }, variant: macOS);

  testWidgets('other platforms keep the original local list physics', (tester) async {
    expect(readerListPhysics(reader()), same(const ClampingScrollPhysics()));
    expect(readerListPhysics(reader(ReadMode.online), onlineWindow: (_) => true), same(const ClampingScrollPhysics()));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('longer local preloads keep the stock physics when the preference changes', (tester) async {
    final state = reader();
    for (final distance in [8, 10, 5, 3]) {
      readSetting.preloadDistanceLocal.value = distance;
      expect(readerListPhysics(state), same(const ClampingScrollPhysics()));
    }
    for (final distance in [0, 1, 2]) {
      readSetting.preloadDistanceLocal.value = distance;
      expect(readerListPhysics(state), isNot(same(const ClampingScrollPhysics())));
    }
    readSetting.preloadDistanceLocal.value = 8;
    expect(readerListPhysics(state), same(const ClampingScrollPhysics()));
  }, variant: macOS);

  testWidgets('a fast fling still defers when its last tick falls below the viewport speed limit', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    final state = reader()..updateVisibleImageIndices([5, 6]);
    final viewport = ReaderViewport(pageCount: state.readPageInfo.pageCount, onChanged: (_, __) {});
    addTearDown(viewport.dispose);
    const page = Key('original');
    await tester.pumpWidget(ReaderPageRegion(viewport: viewport, index: 6, rightToLeft: false, child: const SizedBox(key: page)));
    final context = tester.element(find.byKey(page));
    final physics = readerListPhysics(state).applyTo(const AlwaysScrollableScrollPhysics());
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 12000,
      pixels: 1500,
      viewportDimension: 600,
      axisDirection: AxisDirection.right,
      devicePixelRatio: 2,
    );
    bool deferred(double velocity) => physics.recommendDeferredLoading(velocity, metrics, context);

    // At 2x, traversing the visible viewport and two cached viewports at
    // Flutter's threshold gives a tighter limit than the long-jump guard.
    final limit = tester.view.physicalSize.longestSide * 3;
    expect(deferred(limit), isFalse);
    expect(deferred(limit + 1), isTrue);
    expect(deferred(-limit - 1), isTrue);
    state.updateVisibleImageIndices([4, 5]);
    expect(deferred(limit + 1), isTrue);
    expect(deferred(0), isFalse);
  }, variant: macOS);

  testWidgets('only nearby originals qualify during fast scrolling and jumps still defer', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1600, 1200);
    addTearDown(tester.view.reset);
    final state = reader();
    final viewport = ReaderViewport(pageCount: state.readPageInfo.pageCount, onChanged: (_, __) {});
    addTearDown(viewport.dispose);
    const page = Key('original');
    await tester.pumpWidget(ReaderPageRegion(viewport: viewport, index: 5, rightToLeft: false, child: const SizedBox(key: page)));
    final context = tester.element(find.byKey(page));
    final physics = readerListPhysics(state).applyTo(const AlwaysScrollableScrollPhysics());
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 12000,
      pixels: 1500,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 2,
    );
    bool deferred(double velocity) => physics.recommendDeferredLoading(velocity, metrics, context);

    expect(deferred(0), isFalse);
    expect(deferred(1600), isFalse);
    expect(deferred(3000), isTrue);
    state.updateVisibleImageIndices([2, 8]);
    expect(deferred(3000), isTrue); // Two lists can be visible during a cross-fade.
    state.updateVisibleImageIndices([3, 4]);
    expect(deferred(3000), isFalse);
    expect(deferred(-3000), isTrue);
    expect(physics.recommendDeferredLoading(3000, metrics, tester.element(find.byType(ReaderPageRegion))), isTrue);
    readSetting.preloadDistanceLocal.value = 0;
    expect(deferred(3000), isTrue);
    state.updateVisibleImageIndices([5]);
    expect(deferred(-3000), isFalse);
    expect(deferred(4800), isFalse);
    expect(deferred(4801), isTrue);
    expect(deferred(6000), isTrue);
    expect(deferred(-6000), isTrue);
    expect(physics.applyBoundaryConditions(metrics, -10), -10);
    expect(physics.applyBoundaryConditions(metrics, 12010), 10);

    final online = reader(ReadMode.online)..updateVisibleImageIndices([3, 4]);
    final allowed = <int>{};
    final active = readerListPhysics(online, onlineWindow: allowed.contains).applyTo(const AlwaysScrollableScrollPhysics());
    bool wait(double velocity) => active.recommendDeferredLoading(velocity, metrics, context);
    expect(wait(3000), isTrue);
    allowed.add(5);
    expect(wait(3000), isFalse);
    expect(wait(-3000), isTrue);
    online.updateVisibleImageIndices([5, 6]);
    expect(wait(-3000), isFalse);
    expect(wait(6000), isTrue);
    online.updateVisibleImageIndices([5, 12]);
    expect(wait(3000), isTrue);
    for (final distance in [2, 3, 5, 8, 10]) {
      readSetting.preloadDistance.value = distance;
      expect(readerListPhysics(online, onlineWindow: allowed.contains), same(const ClampingScrollPhysics()));
    }
  }, variant: macOS);

  for (final (axis, reverse) in [(Axis.horizontal, false), (Axis.horizontal, true), (Axis.vertical, false)]) {
    testWidgets('$axis reversed=$reverse resolves deferred originals before the strip stops, in both directions', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(800, 800);
      addTearDown(tester.view.reset);
      final state = reader();
      final viewport = ReaderViewport(pageCount: state.readPageInfo.pageCount, onChanged: (visible, _) => state.updateVisibleImageIndices(visible));
      addTearDown(viewport.dispose);
      final pixel = (await tester.runAsync(createTestImage))!;
      addTearDown(pixel.dispose);
      final loaded = <int>[];
      final pages = List.generate(viewport.pageCount, (i) => _PageImage(pixel, () => loaded.add(i)));
      final controller = ScrollOffsetController();
      final list = ScrollablePositionedList.separated(
        scrollDirection: axis,
        reverse: reverse,
        physics: readerListPhysics(state),
        minCacheExtent: 800,
        scrollOffsetController: controller,
        itemCount: pages.length,
        separatorBuilder: (_, __) => const SizedBox.shrink(),
        itemBuilder: (_, i) => ReaderPageRegion(
          viewport: viewport,
          index: i,
          rightToLeft: reverse,
          child: SizedBox.square(dimension: 200, child: ExtendedImage(image: pages[i], clearMemoryCacheWhenDispose: true)),
        ),
      );
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: PageStorage(bucket: PageStorageBucket(), child: KeyedSubtree(key: viewport.key, child: list)),
      ));
      await tester.pumpAndSettle();
      expect(state.visibleImageIndices.value, [0, 1]);
      expect(loaded, isNot(contains(7)));

      // Move five viewports per second. Give the provider one frame to retry
      // after composition has reported the newly visible placeholders.
      for (final forward in [true, false]) {
        loaded.clear();
        final movement = controller.animateScroll(offset: forward ? 2000 : -2000, duration: const Duration(seconds: 1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        await tester.pump(const Duration(milliseconds: 10));
        expect(controller.position.pixels, closeTo(forward ? 1120 : 880, 0.01));
        expect(state.visibleImageIndices.value, forward ? [5, 6, 7] : [4, 5, 6]);
        expect(loaded, containsAll(forward ? [7, 8] : [4, 3]));
        final distant = forward ? 9 : 2;
        expect(find.byWidgetPredicate((w) => w is ExtendedImage && w.image == pages[distant], skipOffstage: false), findsOneWidget);
        expect(loaded, isNot(contains(distant)));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 10));
        expect(controller.position.isScrollingNotifier.value, isTrue);
        expect(loaded, contains(distant));
        await tester.pumpAndSettle();
        await movement;
        expect(controller.position.pixels, forward ? 2000 : 0);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }, variant: macOS);
  }
}

class _PageImage extends ImageProvider<_PageImage> {
  const _PageImage(this.pixel, this.onLoad);

  final ui.Image pixel;
  final VoidCallback onLoad;

  @override
  Future<_PageImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_PageImage key, ImageDecoderCallback decode) {
    onLoad();
    return OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: pixel.clone())));
  }
}
