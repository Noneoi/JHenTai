import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_original_pages.dart';
import 'package:jhentai/src/pages/read/reader_copy_pages_dialog.dart';

void main() {
  tearDown(Get.reset);

  testWidgets('a long book keeps checked original pages across scrolling and copies them in page order', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pages = _Pages()..missing.add(2);
    final results = <ReaderPageCopyResult?>[];
    await _mount(tester, pages, results, pageCount: 2000, initialIndex: 1000);
    await _open(tester);
    expect(pages.checked, contains(1000));
    expect(pages.checked, isNot(contains(0)));
    expect(pages.checked.length, lessThan(64));
    await tester.tap(find.text('Page 1001'));
    await _scrollTo(tester, 0);
    expect(_row(tester, 3).onChanged, isNull);
    await tester.tap(find.text('Page 2'));
    await tester.tap(find.text('Page 1'));
    await _scrollTo(tester, 1000);
    expect(_row(tester, 1001).value, isTrue);

    pages.missing.add(1000);
    await tester.tap(find.text('Copy (3)'));
    await tester.pumpAndSettle();
    expect(find.text('readerCopyLostPage'.trParams({'page': '1001'})), findsOneWidget);
    expect(pages.clipboard, [42]);
    expect(_row(tester, 1001).value, isFalse);
    await tester.tap(find.text('Copy (2)'));
    await tester.pumpAndSettle();
    expect(pages.clipboard, [0, 1]);
    expect(results.single!.status, ReaderPageCopyStatus.copied);
    expect(results.single!.copiedCount, 2);
  });

  testWidgets('cancelling a selection or dismissing during preparation preserves the clipboard', (tester) async {
    final pages = _Pages();
    final results = <ReaderPageCopyResult?>[];
    await _mount(tester, pages, results, pageCount: 3);
    await _open(tester);
    await tester.tap(find.text('Page 2'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(pages.copyCalls, 0);

    await _open(tester);
    expect(_row(tester, 2).value, isFalse);
    final preparation = pages.preparation = Completer<void>();
    await tester.tap(find.text('Page 3'));
    await tester.pump();
    await tester.tap(find.text('Copy (1)'));
    await tester.pump();
    expect(find.text('Preparing pages…'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('Cancelling…'), findsOneWidget);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Another view')))));
    await tester.pumpAndSettle();
    preparation.complete();
    await tester.pumpAndSettle();
    expect(find.text('Another view'), findsOneWidget);
    expect(pages.copyCalls, 1);
    expect(pages.clipboard, [42]);
    expect(results.map((result) => result?.status), [null, ReaderPageCopyStatus.cancelled]);
  });
}

Future<void> _mount(WidgetTester tester, _Pages pages, List<ReaderPageCopyResult?> results, {required int pageCount, int initialIndex = 0}) {
  return tester.pumpWidget(GetMaterialApp(
    locale: const Locale('en', 'US'),
    translations: LocaleText(),
    home: Scaffold(body: Builder(builder: (context) {
      return TextButton(
        onPressed: () async {
          results.add(await showDialog<ReaderPageCopyResult>(
            context: context,
            builder: (_) => ReaderCopyPagesDialog(pages: pages, pageCount: pageCount, initialIndex: initialIndex),
          ));
        },
        child: const Text('Open'),
      );
    })),
  ));
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, int index) async {
  final list = tester.widget<ListView>(find.byType(ListView));
  list.controller!.jumpTo(list.itemExtent! * index);
  await tester.pumpAndSettle();
}

CheckboxListTile _row(WidgetTester tester, int pageNumber) => tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Page $pageNumber'));

class _Page extends Fake implements ReaderOriginalPage {
  _Page(this.index);
  @override
  final int index;
  @override
  Object get identity => index;
  @override
  bool get isCurrent => true;
}

class _Pages extends Fake implements ReaderOriginalPages {
  final checked = <int>{};
  final missing = <int>{};
  List<int> clipboard = [42];
  int copyCalls = 0;
  Completer<void>? preparation;

  @override
  Future<Map<int, ReaderOriginalPageResult>> available(Iterable<int> indices, {bool Function()? isCancelled}) async {
    checked.addAll(indices);
    return {
      for (final index in indices)
        index: missing.contains(index)
            ? const ReaderOriginalPageResult(ReaderOriginalPageStatus.unavailable)
            : ReaderOriginalPageResult(ReaderOriginalPageStatus.ready, page: _Page(index)),
    };
  }

  @override
  Future<ReaderPageCopyResult> copy(Iterable<ReaderOriginalPage> pages, {bool Function()? isCancelled}) async {
    copyCalls++;
    await preparation?.future;
    if (isCancelled?.call() == true) {
      return const ReaderPageCopyResult(ReaderPageCopyStatus.cancelled);
    }
    final indices = pages.map((page) => page.index).toList();
    for (final index in indices) {
      if (missing.contains(index)) {
        return ReaderPageCopyResult(ReaderPageCopyStatus.unavailable, pageIndex: index);
      }
    }
    clipboard = indices;
    return ReaderPageCopyResult(ReaderPageCopyStatus.copied, copiedCount: indices.length);
  }
}
