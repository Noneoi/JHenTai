import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/download/list/gallery/gallery_list_download_page.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import 'fixtures/pump_io.dart';

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late GalleryDownloadService service;
  late GalleryListDownloadPage page;
  late Directory images;

  setUp(() {
    final previousService = galleryDownloadService;
    final previousConfig = localConfigService;
    final previousPaths = pathService;
    final previousLayout = styleSetting.actualLayout;
    images = Directory.systemTemp.createTempSync('jhentai-list-covers-');
    pathService = PathService()..appDocDir = images;
    styleSetting.actualLayout = LayoutMode.desktop;
    localConfigService = _ClosedGroups();
    service = galleryDownloadService = Get.put(GalleryDownloadService(), permanent: true);
    service.allGroups.addAll(['Shelf', 'Second', 'Empty']);
    service.galleryDownloadInfos.addAll({1: _book(1, DownloadStatus.paused), 2: _book(2, DownloadStatus.downloaded)});
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    addTearDown(() {
      Get.reset();
      galleryDownloadService = previousService;
      localConfigService = previousConfig;
      pathService = previousPaths;
      styleSetting.actualLayout = previousLayout;
      images.deleteSync(recursive: true);
    });
  });

  Future<void> open(WidgetTester tester) async {
    page = GalleryListDownloadPage();
    await tester.pumpWidget(GetMaterialApp(translations: LocaleText(), locale: const Locale('en', 'US'), home: page));
    await tester.pump();
  }

  Future<void> toggleFocusedGroup(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.pump();
  }

  Finder row(int gid) => find.byWidgetPredicate((w) => w is FadeSlideWidget && w.key == ValueKey(gid.toString()), skipOffstage: false);
  Finder inside(int gid, Type type) => find.descendant(of: row(gid), matching: find.byType(type, skipOffstage: false), skipOffstage: false);
  int? width(WidgetTester tester, int gid) {
    final frames = tester.widgetList<ExtendedRawImage>(inside(gid, ExtendedRawImage));
    return frames.firstOrNull?.image?.width;
  }

  void finishCover(int gid) {
    final data = gid == 1
        ? 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNIcUsBAAIgAQ8SJ61pAAAAAElFTkSuQmCC'
        : 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGNIcUsBIgAHaQIde1P5CgAAAABJRU5ErkJggg==';
    final name = '$gid.png';
    File('${images.path}/$name').writeAsBytesSync(base64Decode(data));
    service.galleryDownloadInfos[gid]!.coverImage = GalleryImage(url: 'https://example.invalid/$name', path: name, downloadStatus: DownloadStatus.downloaded);
    service.update(['${service.downloadImageUrlId}::$gid::0']);
  }

  testWidgets('closed rows keep the first cover ready through keyboard expansion, dragging and dismissal', (tester) async {
    await open(tester);
    expect(find.text('Empty(0)'), findsOneWidget);
    expect(find.text('Book 1', skipOffstage: false), findsNothing);
    expect(find.bySemanticsLabel('Book 1'), findsNothing);
    finishCover(1);
    await pumpUntil(tester, () => width(tester, 1) == 1);
    final cover = tester.state(inside(1, EHImage));

    final header = find.text('Shelf(2)');
    Focus.of(tester.element(header)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(Focus.of(tester.element(find.text('Second(0)'))).hasPrimaryFocus, isTrue);
    Focus.of(tester.element(header)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getSize(row(1)).height, inExclusiveRange(0, 140));
    expect(tester.state(inside(1, EHImage)), same(cover));
    expect(width(tester, 1), 1);
    await tester.pump(const Duration(milliseconds: 150));
    final title = find.text('Book 1', skipOffstage: false);
    expect(title.hitTestable(), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Book 1')), findsOneWidget);

    page.logic.enterSelectMode();
    Focus.of(tester.element(header)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(Focus.of(tester.element(title)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(page.state.selectedGids, {1});
    page.logic.exitSelectMode();
    await tester.pump();
    await tester.drag(title, const Offset(-260, 0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(Slidable.of(tester.element(title))!.ratio, lessThan(0));

    await tester.tap(header);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    expect(tester.getSize(row(1)).height, closeTo(70, 0.01));
    expect(width(tester, 1), 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getSize(row(1)).height, 0);
    expect(title.hitTestable(), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Book 1')), findsNothing);
    expect(Focus.of(tester.element(title)).canRequestFocus, isFalse);

    await tester.tap(header);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.state(inside(1, EHImage)), same(cover));
    expect(Slidable.of(tester.element(title))!.ratio, 0);
    bool removed = false;
    page.state.groupedListController.removeElement(service.galleryDownloadInfos[1]!).then((_) => removed = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    expect(removed, isFalse);
    await tester.pump(const Duration(milliseconds: 100));
    expect(removed, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(cover.mounted, isFalse);
  }, variant: mac);

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final reopenBeforeUp in [false, true]) {
      testWidgets('a held ${kind.name} swipe stays cancelled when the group reopens ${reopenBeforeUp ? 'before' : 'after'} release', (tester) async {
        await open(tester);
        final header = find.text('Shelf(2)');
        await tester.tap(header);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        Focus.of(tester.element(header)).requestFocus();
        await tester.pump();

        final title = find.text('Book 1');
        final delete = find.descendant(of: row(1), matching: find.byIcon(Icons.delete)).hitTestable();
        final pointer = await tester.startGesture(tester.getCenter(title), kind: kind);
        await pointer.moveBy(const Offset(-76, 0));
        await tester.pump(const Duration(milliseconds: 30));
        await pointer.moveBy(const Offset(-48, 0));
        await tester.pump(const Duration(milliseconds: 30));
        expect(Slidable.of(tester.element(title))!.ratio, lessThan(0));

        await toggleFocusedGroup(tester);
        expect(page.state.displayGroups, isNot(contains('Shelf')));
        await tester.pump(const Duration(milliseconds: 35));
        await pointer.moveBy(const Offset(-110, 0));
        if (reopenBeforeUp) {
          await toggleFocusedGroup(tester);
          await pointer.moveBy(const Offset(-20, 0));
        }
        await pointer.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        if (!reopenBeforeUp) {
          await toggleFocusedGroup(tester);
          await tester.pump(const Duration(milliseconds: 160));
        }
        expect(Slidable.of(tester.element(title))!.ratio, 0);
        expect(title.hitTestable(), findsOneWidget);
        expect(delete, findsNothing);

        await tester.drag(title, const Offset(-260, 0), kind: kind);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(delete, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }, variant: mac);
    }

    testWidgets('only a fresh ${kind.name} click can select the title after closing and reopening its group', (tester) async {
      await open(tester);
      final header = find.text('Shelf(2)');
      Focus.of(tester.element(header)).requestFocus();
      await tester.pump();
      await toggleFocusedGroup(tester);
      await tester.pump(const Duration(milliseconds: 160));
      page.logic.enterSelectMode();
      await tester.pump();

      final title = find.text('Book 1');
      final pointer = await tester.startGesture(tester.getCenter(title), kind: kind);
      await toggleFocusedGroup(tester);
      expect(page.state.displayGroups, isNot(contains('Shelf')));
      await tester.pump(const Duration(milliseconds: 25));
      await toggleFocusedGroup(tester);
      await pointer.up();
      await tester.pump(const Duration(milliseconds: 160));
      expect(page.state.selectedGids, isEmpty);

      await tester.tap(title, kind: kind);
      await tester.pump();
      expect(page.state.selectedGids, {1});
      await tester.pumpWidget(const SizedBox());
    }, variant: mac);
  }

  testWidgets('groups over the animation limit keep their instant row layout', (tester) async {
    final previousLimit = performanceSetting.maxGalleryNum4Animation.value;
    performanceSetting.maxGalleryNum4Animation.value = 1;
    addTearDown(() => performanceSetting.maxGalleryNum4Animation.value = previousLimit);
    finishCover(1);
    await open(tester);
    expect(inside(1, EHImage), findsNothing);
    await tester.tap(find.text('Shelf(2)'));
    await tester.pump();
    expect(tester.getSize(row(1)).height, 140);
    expect(find.text('Book 1').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Shelf(2)'));
    await tester.pump();
    expect(tester.getSize(row(1)).height, 0);
    expect(inside(1, EHImage), findsNothing);
    await tester.pumpWidget(const SizedBox());
  }, variant: mac);

  testWidgets('group and filter updates preserve a surviving row across the hidden-card budget', (tester) async {
    service.allGroups.add('Third');
    for (var gid = 3; gid <= 48; gid++) {
      final inShelf = gid <= 10;
      final book = _book(gid, inShelf ? DownloadStatus.paused : DownloadStatus.downloaded);
      if (!inShelf) {
        book.group = gid.isEven ? 'Second' : 'Third';
      }
      service.galleryDownloadInfos[gid] = book;
    }
    await open(tester);
    expect(inside(1, Slidable), findsNothing);
    await tester.tap(find.text('Shelf(10)'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    page.state.scrollController.jumpTo(24);
    await tester.pump();
    final title = find.text('Book 1');
    final focus = Focus.of(tester.element(title))..requestFocus();
    await tester.pump();
    await tester.drag(title, const Offset(-240, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final slidable = Slidable.of(tester.element(title))!;
    final ratio = slidable.ratio;
    expect(ratio, lessThan(0));
    void expectSameRow() {
      expect(Focus.of(tester.element(title)), same(focus));
      expect(focus.hasPrimaryFocus, isTrue);
      expect(Slidable.of(tester.element(title)), same(slidable));
      expect(slidable.ratio, ratio);
      expect(page.state.scrollController.offset, 24);
    }

    // With Shelf open there are 38 hidden rows, split evenly between Second and Third.
    final moved = service.galleryDownloadInfos.values.where((book) => book.group == 'Third').toList();
    service.allGroups.remove('Third');
    for (final book in moved) {
      book.group = 'Shelf';
    }
    service.update([service.galleryCountChangedId]);
    await tester.pump();
    expectSameRow();
    service.allGroups.add('Third');
    for (final book in moved) {
      book.group = 'Third';
    }
    service.update([service.galleryCountChangedId]);
    await tester.pump();
    expectSameRow();
    page.logic.setStatusFilter(DownloadStatus.paused);
    await tester.pump();
    expectSameRow();
    page.logic.setStatusFilter(null);
    await tester.pump();
    expectSameRow();
    await tester.pumpWidget(const SizedBox());
  }, variant: mac);

  testWidgets('filter and group changes during expansion replace the cover with the matching gallery', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(960, 1400);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    finishCover(1);
    finishCover(2);
    await open(tester);
    page.logic.setStatusFilter(DownloadStatus.paused);
    await tester.pump();
    await pumpUntil(tester, () => width(tester, 1) == 1);
    final oldCover = tester.state(inside(1, EHImage));
    await tester.tap(find.text('Shelf(1)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    page.logic.setStatusFilter(DownloadStatus.downloaded);
    await tester.pump();
    expect(row(1), findsNothing);
    expect(oldCover.mounted, isFalse);
    await pumpUntil(tester, () => width(tester, 2) == 2);
    expect(find.text('Book 2').hitTestable(), findsOneWidget);
    expect(find.descendant(of: row(2), matching: find.text('1/2')).hitTestable(), findsOneWidget);

    service.galleryDownloadInfos[2]!.group = 'Second';
    service.update([service.galleryCountChangedId]);
    await tester.pump();
    expect(find.text('Shelf(0)'), findsOneWidget);
    expect(find.text('Empty(0)'), findsOneWidget);
    expect(find.text('Book 2').hitTestable(), findsNothing);
    await tester.tap(find.text('Second(1)'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(width(tester, 2), 2);
    expect(find.text('Book 2').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }, variant: mac);
}

class _ClosedGroups extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => configKey == ConfigEnum.displayGalleryGroups ? '[]' : null;

  @override
  Future<Map<String, String>> readValues(AppDb db, ConfigEnum configKey, Iterable<String> subConfigKeys) async =>
      {if (configKey == ConfigEnum.readIndexRecord && subConfigKeys.contains('2')) '2': '0'};

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async => 1;
}

GalleryDownloadInfo _book(int gid, DownloadStatus status) => GalleryDownloadInfo(
      gid: gid,
      token: '0123456789',
      galleryUrl: 'https://example.invalid/g/$gid/0123456789/',
      title: 'Book $gid',
      category: 'Manga',
      pageCount: 2,
      thumbnailsCountPerPage: 40,
      tasks: [],
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: 1, totalCount: 2, downloadStatus: status),
      imageHrefs: [],
      priority: 4,
      sortOrder: gid,
      group: 'Shelf',
      downloadOriginalImage: false,
      tags: '',
      tagRefreshTime: null,
      publishTime: '2026-01-01 00:00',
      insertTime: '2026-01-01 00:00',
      onSpeedUpdate: () {},
    );
