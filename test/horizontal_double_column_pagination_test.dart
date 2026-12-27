import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _SpreadCache cache;

  HorizontalDoubleColumnLayoutLogic layoutFor(int count) {
    final previous = localConfigService;
    cache = _SpreadCache();
    localConfigService = cache;
    final reader = Get.put<ReadPageLogic>(_Reader(count));
    reader.state.displayFirstPageAlone = false;
    final layout = HorizontalDoubleColumnLayoutLogic();
    addTearDown(() async {
      layout.onDelete();
      await Get.delete<ReadPageLogic>(force: true);
      localConfigService = previous;
    });
    return layout;
  }

  for (var count = 0; count <= 8; count++) {
    test('both directions agree with portrait runs for every arrangement of $count originals', () async {
      final layout = layoutFor(count);
      await layout.onInit();
      final wide = List.filled(count, false);
      for (final firstAlone in [false, true]) {
        layout.readPageState.displayFirstPageAlone = firstAlone;
        await layout.toggleDisplayFirstPageAlone();
        for (var mask = 0; mask < (1 << count); mask++) {
          for (var image = 0; image < count; image++) {
            final landscape = (mask & (1 << image)) != 0;
            if (wide[image] != landscape) {
              wide[image] = landscape;
              await layout.updateSpreadPage(image, isSpread: landscape);
            }
          }

          final expected = _portraitRuns(wide, firstAlone);
          final reason = 'wide=$wide, firstAlone=$firstAlone';
          expect(layout.state.pageCount, expected.length, reason: reason);
          expect(List.generate(layout.computePageCount(), layout.computeImagesInPageIndex), expected, reason: reason);
          for (var page = 0; page < expected.length; page++) {
            for (final image in expected[page]) {
              expect(layout.computePageIndexOfImage(image), page, reason: reason);
            }
          }
        }
      }
      expect(layout.computeImagesInPageIndex(-1), isEmpty);
      expect(layout.computeImagesInPageIndex(layout.state.pageCount), isEmpty);
      expect(layout.computePageIndexOfImage(-1), 0);
      expect(layout.computePageIndexOfImage(count), count == 0 ? 0 : layout.state.pageCount - 1);
    });
  }

  for (final (encoded, flags) in [
    ('[1,0', [false, false, false]),
    ('{"0":1}', [false, false, false]),
    ('null', [false, false, false]),
    ('[1]', [true, false, false]),
    ('[0,1,0,1]', [false, true, false]),
    ('[true,"1",1]', [false, false, true]),
  ]) {
    test('reads usable landscape flags from $encoded without rewriting the cache', () async {
      final layout = layoutFor(3);
      cache.initial = Future.value(encoded);
      await layout.onInit();
      expect(layout.state.isSpreadPage, flags);
      expect(List.generate(layout.state.pageCount, layout.computeImagesInPageIndex), _portraitRuns(flags, false));
      expect(cache.writes, isEmpty);
    });
  }

  test('a failed cache read still initializes the controller and releases queued work', () async {
    final layout = layoutFor(4);
    cache.initial = Future.error(StateError('unreadable cache'));
    final request = layout.jump2ImageIndex(3);
    await layout.onInit();
    expect(layout.initCompleter.isCompleted, isTrue);
    await request;
    expect(layout.state.isSpreadPage, [false, false, false, false]);
    expect(layout.state.pageController.initialPage, 0);
    expect(layout.computeImagesInPageIndex(1), [2, 3]);
    await layout.updateSpreadPage(1);
    expect(layout.computeImagesInPageIndex(2), [2, 3]);
    expect(cache.writes, isEmpty);
  });

  test('a failed cache write leaves subsequent reflows usable in memory', () async {
    final layout = layoutFor(4);
    cache.failWrites = true;
    await layout.onInit();
    await layout.updateSpreadPage(1);
    await layout.updateSpreadPage(3);
    expect(layout.state.pageCount, 4);
    expect(layout.computeImagesInPageIndex(3), [3]);
    expect(cache.writes, ['[0,1,0,0]']);
  });

  testWidgets('a selection and cover change during initialization survive attach and reflow', (tester) async {
    final layout = layoutFor(6);
    final held = Completer<String?>();
    cache.initial = held.future;
    final loading = layout.onInit();
    final jump = layout.jump2ImageIndex(5);
    layout.readPageState.displayFirstPageAlone = true;
    final toggle = layout.toggleDisplayFirstPageAlone();
    held.complete('[0,0,1,0,0,0]');
    await Future.wait([loading, jump, toggle]);

    final controller = layout.state.pageController;
    Future<void> showPages() => tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: PageView.builder(
            controller: controller,
            itemCount: layout.computePageCount(),
            itemBuilder: (_, index) => SizedBox(key: ValueKey(index)),
          ),
        ));

    await showPages();
    expect(controller.page, 4);
    expect(layout.computeImagesInPageIndex(4), [4, 5]);
    layout.readPageState.displayFirstPageAlone = false;
    await layout.toggleDisplayFirstPageAlone();
    await showPages();
    expect(controller.page, 3);
    expect(layout.computeImagesInPageIndex(3), [5]);

    layout.readPageState.displayFirstPageAlone = true;
    await layout.toggleDisplayFirstPageAlone();
    await tester.pumpWidget(const SizedBox.shrink());
    layout.readPageState.readPageInfo.currentImageIndex = 1;
    await showPages();
    expect(controller.page, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('detached navigation and RTL display leave the original order and cached flags intact', () async {
    final layout = layoutFor(5);
    layout.toNext();
    await layout.onInit();
    layout.toPrev();
    layout.toNext();
    await layout.jump2ImageIndex(3);
    await layout.scroll2ImageIndex(4);
    await layout.updateSpreadPage(-1);
    await layout.updateSpreadPage(5);
    final rtl = layout.computeImagesInPageIndex(1)..reverseRange(0, 2);
    expect(rtl, [3, 2]);
    expect(layout.computeImagesInPageIndex(1), [2, 3]);

    await layout.updateSpreadPage(3);
    await layout.updateSpreadPage(3);
    expect(layout.computeImagesInPageIndex(2), [3]);
    expect(cache.writes, ['[0,0,0,1,0]']);
    await layout.updateSpreadPage(3, isSpread: false);
    expect(layout.computeImagesInPageIndex(1), [2, 3]);
    expect(layout.computeImagesInPageIndex(3), isEmpty);
    expect(cache.writes.last, '[0,0,0,0,0]');
  });

  test('closing during a cache read releases pending requests and ignores the late result', () async {
    final layout = layoutFor(3);
    final held = Completer<String?>();
    cache.initial = held.future;
    final loading = layout.onInit();
    final pending = [layout.jump2ImageIndex(2), layout.scroll2ImageIndex(1), layout.updateSpreadPage(0), layout.toggleDisplayFirstPageAlone()];
    layout.onDelete();
    expect(layout.initCompleter.isCompleted, isTrue);
    held.complete('[1,1,1]');
    await loading;
    await Future.wait(pending);
    layout.toNext();
    expect(layout.state.pageCount, 0);
    expect(cache.writes, isEmpty);
  });
}

// Split at landscape images, then paginate each independent run of portrait images.
List<List<int>> _portraitRuns(List<bool> wide, bool firstAlone) {
  final pages = <List<int>>[];
  var start = 0;
  for (var end = 0; end <= wide.length; end++) {
    if (end < wide.length && !wide[end]) {
      continue;
    }
    final run = [for (var i = start; i < end; i++) i];
    if (firstAlone && run.isNotEmpty) {
      pages.add([run.removeAt(0)]);
    }
    pages.addAll(run.slices(2));
    if (end < wide.length) {
      pages.add([end]);
    }
    start = end + 1;
  }
  return pages;
}

class _SpreadCache extends LocalConfigService {
  Future<String?> initial = Future.value();
  final writes = <String>[];
  bool failWrites = false;

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) => initial;

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    expect(configKey, ConfigEnum.isSpreadPage);
    expect(subConfigKey, 'spread-fixture');
    writes.add(value);
    if (failWrites) {
      throw StateError('read-only cache');
    }
    return 1;
  }
}

class _Reader extends ReadPageLogic {
  _Reader(int count)
      : super(
          readPageInfo: ReadPageInfo(
            mode: ReadMode.local,
            galleryTitle: 'Spread fixture',
            initialIndex: 0,
            pageCount: count,
            images: const [],
            readProgressRecordStorageKey: 'spread-fixture',
            useSuperResolution: false,
          ),
        );

  @override
  void onReady() {}

  @override
  void onClose() {
    executor.close();
    state.dispose();
  }
}
