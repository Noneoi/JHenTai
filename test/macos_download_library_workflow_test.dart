import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:executor/executor.dart';
import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart' show Slidable;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response, Value;
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/dao/gallery_image_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/model/gallery_read_progress.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/download/grid/mixin/grid_download_page_mixin.dart' show GridGallery, GridGroup;
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_mixin.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show sqlite3;

import 'fixtures/pump_io.dart';

const _first = 'Folio';
const _second = 'Sketches';
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _PageImages source;
  late bool databaseClosed;
  late GalleryDownloadService service;

  setUp(() async {
    databaseClosed = false;
    root = Directory.systemTemp.createTempSync('jhentai-library-workflow-');
    final previousDb = appDb;
    final previousRequest = ehRequest;
    final previousLayout = styleSetting.actualLayout;
    styleSetting.actualLayout = LayoutMode.desktop;
    source = _PageImages();
    ehRequest = source;
    final previousPath = pathService;
    final previousService = galleryDownloadService;
    final previousSettings = downloadSetting;
    final previousLog = log;
    final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    final downloads = Directory(p.join(root.path, 'download'))..createSync();
    downloadSetting = DownloadSetting()
      ..defaultDownloadPath = downloads.path
      ..downloadPath = downloads.path.obs;
    log = _QuietLog();
    service = galleryDownloadService = GalleryDownloadService();
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    addTearDown(() async {
      Get.reset();
      if (!databaseClosed) {
        await service.shutdown();
        await appDb.close();
      }
      appDb = previousDb;
      ehRequest = previousRequest;
      styleSetting.actualLayout = previousLayout;
      pathService = previousPath;
      galleryDownloadService = previousService;
      downloadSetting = previousSettings;
      log = previousLog;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning;
      root.deleteSync(recursive: true);
    });

    for (final (order, group) in [_first, _second].indexed) {
      await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: group, sortOrder: order));
    }
    for (final (gid, group, status) in [
      (11, _first, DownloadStatus.paused),
      (12, _first, DownloadStatus.downloaded),
      (21, _second, DownloadStatus.paused),
      (22, _second, DownloadStatus.paused),
    ]) {
      final title = 'Book $gid';
      final row = GalleryDownloadedData(
        gid: gid,
        token: '0123456789',
        title: title,
        sanitizedTitle: title,
        category: 'Manga',
        galleryUrl: 'https://e-hentai.org/g/$gid/0123456789/',
        pageCount: 4,
        publishTime: '2026-01-01 00:00',
        downloadStatusIndex: status.index,
        insertTime: '2026-01-01 00:00:00',
        downloadOriginalImage: false,
        priority: 4,
        sortOrder: 0,
        groupName: group,
        tags: '',
      );
      await GalleryDao.insertGalleryIfAbsent(row);
      final directory = Directory(DownloadPathResolver.computeGalleryDownloadAbsolutePath(row))..createSync();
      for (var serial = 0; serial < row.pageCount; serial++) {
        final file = File(p.join(directory.path, '$serial.png'));
        if (serial != 1) {
          file.writeAsBytesSync(serial == 3 ? [] : _png);
        }
        await GalleryImageDao.insertImage(ImageData(
          gid: gid,
          serialNo: serial,
          url: 'https://example.invalid/$gid/$serial.png',
          path: p.relative(file.path, from: root.path),
          imageHash: 'fixture',
          downloadStatusIndex: DownloadStatus.downloaded.index,
        ));
      }
    }
    await localConfigService.write(configKey: ConfigEnum.displayGalleryGroups, value: jsonEncode([_first, _second]));
  });

  Future<void> closeFixture(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpOperation(tester, service.shutdown());
    await tester.pump(const Duration(seconds: 6));
    await pumpOperation(tester, appDb.close());
    databaseClosed = true;
  }

  testWidgets('root grid folders keep their order, counts and first four matching covers as the queue changes', (tester) async {
    const addedGroup = 'Added';
    final ui = _Library(tester);
    void expectFolder(String group, int count, List<int> coverGids) {
      final tile = tester.widget<GridGroup>(find.byWidgetPredicate((w) => w is GridGroup && w.groupName == group));
      expect(tile.contentSize, count);
      expect(tile.widgets.cast<GetBuilder<GalleryDownloadService>>().map((cover) => cover.id),
          coverGids.map((gid) => '${service.galleryDownloadSuccessId}::$gid'));
    }

    try {
      await ui.open(DownloadPageBodyType.grid);
      tester.view.physicalSize = const Size(1000, 890);
      await tester.pump();
      await ui.filter('downloading');
      expectFolder(_first, 0, []);
      expectFolder(_second, 1, [21]);

      await pumpOperation(tester, () async {
        for (final gid in [32, 35, 31, 34, 33]) {
          await service.downloadGallery(GalleryDownloadRequest(
            gid: gid,
            token: '0123456789',
            title: 'Book $gid',
            category: 'Manga',
            pageCount: 1,
            galleryUrl: 'https://example.invalid/g/$gid/0123456789/',
            publishTime: '2026-01-01 00:00',
            downloadOriginalImage: false,
            group: _first,
            tags: '',
            sortOrder: gid,
          ));
        }
      }());
      await tester.pump();
      expectFolder(_first, 5, [31, 32, 33, 34]);

      await pumpOperation(tester, service.pauseDownloadGallery(service.galleryDownloadInfos[32]!));
      await tester.pump();
      expectFolder(_first, 4, [31, 33, 34, 35]);
      await pumpOperation(tester, service.updateGroup(service.galleryDownloadInfos[33]!, addedGroup));
      await tester.pump();
      expect(tester.widgetList<GridGroup>(find.byType(GridGroup)).map((tile) => tile.groupName), [_first, _second, addedGroup]);
      expectFolder(_first, 3, [31, 34, 35]);
      expectFolder(addedGroup, 1, [33]);

      await pumpOperation(tester, service.deleteGallery(service.galleryDownloadInfos[33]!, deleteImages: false));
      await tester.pump();
      expectFolder(addedGroup, 0, []);
      await ui.filter('paused');
      expectFolder(_first, 2, [11, 32]);
      expectFolder(_second, 1, [22]);
      expectFolder(addedGroup, 0, []);

      await ui.tap(find.byIcon(Icons.sort));
      final folders = find.byType(GridGroup);
      final drag = await tester.startGesture(tester.getCenter(folders.last), kind: PointerDeviceKind.mouse);
      await tester.pump(kLongPressTimeout + kPressTimeout);
      await drag.moveTo(tester.getCenter(folders.first));
      await tester.pump();
      await drag.up();
      await ui.tap(find.byIcon(Icons.save));
      expect(tester.widgetList<GridGroup>(folders).map((tile) => tile.groupName), [addedGroup, _first, _second]);

      await ui.menu('pauseAllDownloadGroups');
      await ui.until(() => find.text('$_first(5)').evaluate().isNotEmpty);
      expectFolder(_first, 5, [11, 31, 32, 34]);
    } finally {
      await closeFixture(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('a list priority update only marks its own card, leaving default and unknown priorities blank', (tester) async {
    final ui = _Library(tester);
    try {
      await ui.open(DownloadPageBodyType.list);
      final logic = ui.page.galleryDownloadPageLogic;
      final card = ui.tile(DownloadPageBodyType.list, 11);
      final marker = find.textContaining(RegExp('[①-⑤]'));
      for (final (priority, label) in [(1, '①'), (2, '②'), (3, '③'), (4, null), (5, '⑤'), (6, null)]) {
        service.galleryDownloadInfos[11]!.priority = priority;
        logic.update(['${logic.itemCardId}::11']);
        await tester.pump();
        expect(marker, label == null ? findsNothing : findsOneWidget);
        if (label != null) {
          final text = tester.widget<Text>(find.descendant(of: card, matching: marker));
          expect(text.data, label);
          expect(text.style!.fontWeight, FontWeight.bold);
        }
      }
    } finally {
      await closeFixture(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final layout in DownloadPageBodyType.values) {
    testWidgets('$layout menu keeps platform labels, queue actions and the grid edit guard when switching views', (tester) async {
      final ui = _Library(tester);
      final grid = layout == DownloadPageBodyType.grid;
      final mac = defaultTargetPlatform == TargetPlatform.macOS;
      final switchView = grid ? 'switch2ListMode' : 'switch2GridMode';
      final resume = mac ? 'resumeAllDownloadGroups' : 'resumeAllTasks';
      final pause = mac ? 'pauseAllDownloadGroups' : 'pauseAllTasks';
      try {
        await ui.open(layout);
        final state = ui.page.galleryDownloadPageState;
        if (grid) {
          await ui.tap(find.byIcon(Icons.sort));
          await ui.menu('multiSelect');
          expect(state.inMultiSelectMode, isFalse);
          await ui.tap(find.byIcon(Icons.save));
        }
        await ui.tap(ui.menuButton);
        final entries = find.byWidgetPredicate((w) => w is PopupMenuItem);
        final labels = find.descendant(of: entries, matching: find.byType(Text));
        expect(tester.widgetList<Text>(labels).map((text) => text.data), [switchView.tr, 'multiSelect'.tr, resume.tr, pause.tr, 'search'.tr]);
        expect(tester.widgetList<Icon>(find.descendant(of: entries, matching: find.byType(Icon))).map((icon) => icon.icon),
            [grid ? Icons.view_list : Icons.grid_view, Icons.done_all, Icons.play_arrow, Icons.pause, Icons.search]);
        expect(find.descendant(of: entries, matching: find.byType(Flexible)), findsNWidgets(5));
        await ui.tap(find.text(pause.tr));
        await ui.until(() => service.galleryDownloadInfos[21]!.downloadProgress.downloadStatus == DownloadStatus.paused);
        await ui.menu(resume);
        await ui.until(() => [11, 21, 22].every((gid) => service.galleryDownloadInfos[gid]!.downloadProgress.downloadStatus == DownloadStatus.downloading));
        expect((await ui.rows())[12], DownloadStatus.downloaded);
        expect(tester.takeException(), isNull);
        if (grid) {
          await ui.openFolder(_first, 2);
        }
        if (!mac) {
          final book = service.galleryDownloadInfos[11]!;
          final tile = ui.tile(layout, 11);
          await ui.tap(find.descendant(of: tile, matching: grid ? find.text(book.speedComputer.speed) : find.byIcon(Icons.pause)));
          await ui.until(() => book.downloadProgress.downloadStatus == DownloadStatus.paused);
          await ui.tap(find.descendant(of: tile, matching: find.byIcon(Icons.play_arrow)));
          await ui.until(() => book.downloadProgress.downloadStatus == DownloadStatus.downloading);
        }
        await ui.menu('multiSelect');
        expect(state.inMultiSelectMode, isTrue);
        if (!mac) {
          final buttons = find.descendant(of: find.byType(BottomAppBar), matching: find.byType(IconButton)).hitTestable();
          expect(buttons, findsNWidgets(7));
          final top = tester.getCenter(buttons.first).dy;
          final bottom = tester.getCenter(buttons.last).dy;
          expect(bottom, grid ? greaterThan(top) : equals(top));
          expect(tester.takeException(), isNull);
          if (grid) {
            tester.view.physicalSize = const Size(420, 890);
            await tester.pumpAndSettle();
            expect(buttons, findsNWidgets(7));
            expect(tester.getCenter(buttons.first).dy, tester.getCenter(buttons.last).dy);
            expect(state.inMultiSelectMode, isTrue);
          }
        }
        final card = ui.card(layout, 12);
        if (grid) {
          await ui.tap(find.text('Book 12'.breakWord));
          expect(state.selectedGids, {12});
          final mouse = await tester.startGesture(tester.getCenter(card), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
          await mouse.up();
          await tester.pump();
          expect(state.selectedGids, isEmpty);
        }
        await ui.tap(!grid && mac ? find.descendant(of: ui.tile(layout, 12), matching: find.byType(EHImage)) : card);
        expect(state.selectedGids, {12});
        await ui.menu(switchView);
        await ui.until(() => (grid ? find.text('Book 11') : find.byType(GridGroup)).evaluate().isNotEmpty);
        expect(ui.page.galleryDownloadPageState, isNot(same(state)));
      } finally {
        await closeFixture(tester);
      }
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android}));

    testWidgets('$layout move and rename dialogs start in the correct group and leave unchanged names alone', (tester) async {
      final ui = _Library(tester);
      try {
        await ui.open(layout);
        if (layout == DownloadPageBodyType.grid) {
          await ui.openFolder(_first, 2);
        }
        await ui.tap(find.byTooltip('galleryItemActions'.trParams({'title': 'Book 12'})));
        await ui.tap(find.text('changeGroup'.tr));
        expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, _first);
        await ui.tap(find.text(_second));
        await ui.tap(find.widgetWithText(TextButton, 'OK'.tr));
        await ui.until(() => service.galleryDownloadInfos[12]!.group == _second);
        if (layout == DownloadPageBodyType.grid) {
          await ui.tap(find.byIcon(Icons.keyboard_return));
        }
        await ui.until(() => find.text('$_second(3)').evaluate().isNotEmpty);
        await tester.longPress(find.text('$_second(3)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 320));
        expect(find.text('renameGroup'.tr), findsOneWidget);
        expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, _second);
        await ui.tap(find.widgetWithText(TextButton, 'OK'.tr));
        expect(service.allGroups, [_first, _second]);
        expect(find.text('$_second(3)'), findsOneWidget);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('$layout individual deletion rechecks scope after the update warning and can keep the original files', (tester) async {
      final ui = _Library(tester);
      final previous = preferenceSetting.confirmDestructiveActions.value;
      addTearDown(() => preferenceSetting.confirmDestructiveActions.value = previous);
      preferenceSetting.confirmDestructiveActions.value = true;
      final ok = find.widgetWithText(TextButton, 'OK'.tr);
      final file = File(p.join(root.path, 'download', '12 - Book 12', '0.png'));
      Future<void> request(String action) async {
        await ui.tap(find.byTooltip('galleryItemActions'.trParams({'title': 'Book 12'})));
        await ui.tap(find.text(action.tr));
        if (preferenceSetting.confirmDestructiveActions.value) {
          expect(find.text('${action.tr}?'), findsOneWidget);
          await ui.tap(ok);
        }
        expect(find.text('deleteUpdatingDependentHint'.tr), findsOneWidget);
      }

      try {
        await pumpOperation(
            tester,
            appDb.customStatement(
              'UPDATE gallery_downloaded_v2 SET old_version_gallery_url = (SELECT gallery_url FROM gallery_downloaded_v2 WHERE gid = 12) WHERE gid = 11',
            ));
        await ui.open(layout);
        if (layout == DownloadPageBodyType.grid) {
          await ui.openFolder(_first, 2);
        }
        await request('deleteTaskAndImages');
        await ui.tap(find.widgetWithText(TextButton, 'cancel'.tr));
        expect((await ui.rows())[12], DownloadStatus.downloaded);

        await request('deleteTaskAndImages');
        ui.page.galleryDownloadPageLogic.setStatusFilter(DownloadStatus.downloaded);
        await ui.tap(ok);
        expect((await ui.rows())[12], DownloadStatus.downloaded);
        expect(file.readAsBytesSync(), _png);
        ui.page.galleryDownloadPageLogic.setStatusFilter(null);
        await tester.pump();

        preferenceSetting.confirmDestructiveActions.value = false;
        await request('deleteTask');
        await ui.tap(ok);
        await ui.until(() => !service.galleryDownloadInfos.containsKey(12));
        expect((await ui.rows()).keys, unorderedEquals([11, 21, 22]));
        expect(file.readAsBytesSync(), _png);
        expect(tester.takeException(), isNull);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('$layout transfer controls accept edge, speed and keyboard activation while the adjacent card opens its reader', (tester) async {
      final ui = _Library(tester);
      final grid = layout == DownloadPageBodyType.grid;
      Future<void> expectActivity(int gid, GalleryDownloadActivity activity) async {
        await ui.until(() => service.galleryDownloadActivity(gid) == activity);
        await tester.pump();
        expect(find.text((activity == GalleryDownloadActivity.active ? 'galleryActivityActive' : 'galleryActivityWaiting').tr), findsWidgets);
      }

      try {
        downloadSetting.activeGalleryLimit.value = 1;
        await ui.open(layout);
        if (grid) {
          await ui.openFolder(_second, 2);
        }
        final transfer = ui.button('gallery-transfer-22');
        await tester.ensureVisible(transfer);
        final rect = tester.getRect(transfer);
        expect(rect.width, greaterThanOrEqualTo(44));
        expect(rect.height, greaterThanOrEqualTo(44));
        final resume = find.descendant(of: transfer, matching: find.byIcon(Icons.play_arrow));
        expect(tester.getSize(resume).width, grid ? 24 : 26);
        await tester.tapAt(rect.topLeft + const Offset(2, 2), kind: PointerDeviceKind.mouse);
        await expectActivity(22, GalleryDownloadActivity.waiting);
        await expectActivity(21, GalleryDownloadActivity.active);
        expect((await ui.rows())[22], DownloadStatus.downloading);

        final active = ui.button('gallery-transfer-21');
        final speed = find.descendant(of: active, matching: find.text(service.galleryDownloadInfos[21]!.speedComputer.speed));
        await ui.tap(speed);
        await expectActivity(22, GalleryDownloadActivity.active);
        expect((await ui.rows())[21], DownloadStatus.paused);
        final icon = find.descendant(of: active, matching: find.byIcon(Icons.play_arrow));
        Focus.of(tester.element(icon)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await expectActivity(21, GalleryDownloadActivity.waiting);
        expect((await ui.rows())[21], DownloadStatus.downloading);
        expect(find.text('Reader 21'), findsNothing);

        final pauseEdge = tester.getRect(transfer).bottomRight - const Offset(2, 2);
        await tester.tapAt(pauseEdge, kind: PointerDeviceKind.mouse);
        await expectActivity(21, GalleryDownloadActivity.active);
        expect((await ui.rows())[22], DownloadStatus.paused);

        final outside = tester.getRect(active).centerLeft - const Offset(4, 0);
        await tester.tapAt(outside, kind: PointerDeviceKind.mouse);
        await ui.until(() => find.text('Reader 21').evaluate().isNotEmpty);
        expect((Get.arguments as ReadPageInfo).downloadGallery, same(service.galleryDownloadInfos[21]));
        expect(service.galleryDownloadActivity(21), GalleryDownloadActivity.active);
        expect(service.galleryDownloadActivity(22), GalleryDownloadActivity.paused);

        Get.back<void>();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        if (grid) {
          await ui.tap(find.byIcon(Icons.keyboard_return));
          await ui.openFolder(_first, 2);
        }
        final completed = ui.tile(layout, 12);
        expect(find.descendant(of: completed, matching: ui.button('gallery-transfer-12')), findsNothing);
        final done = find.descendant(of: completed, matching: find.byIcon(Icons.done));
        await ui.tap(done);
        await ui.until(() => find.text('Reader 12').evaluate().isNotEmpty);
        expect((Get.arguments as ReadPageInfo).downloadGallery, same(service.galleryDownloadInfos[12]));
        expect(tester.takeException(), isNull);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('the $layout reading filter shows original pages and protects files when a second window starts reading', (tester) async {
      final ui = _Library(tester);
      Finder tile(int gid) => ui.tile(layout, gid);

      try {
        await pumpOperation(tester, () async {
          final template = (await GalleryDao.selectGallery(12))!;
          for (final (gid, pages, group, saved) in [(13, 1, _first, '0'), (14, 10, _first, '3'), (15, 4, _first, '3bad'), (23, 4, _second, '3')]) {
            await GalleryDao.insertGalleryIfAbsent(template.copyWith(
              gid: gid,
              pageCount: pages,
              groupName: group,
              title: 'Book $gid',
              sanitizedTitle: Value('Book $gid'),
              galleryUrl: 'https://e-hentai.org/g/$gid/0123456789/',
              sortOrder: gid,
            ));
            await localConfigService.write(configKey: ConfigEnum.readIndexRecord, subConfigKey: '$gid', value: saved);
          }
          await readProgressService.updateReadProgress('11', 3); // Paused.
          await readProgressService.updateReadProgress('21', 3); // Resumed when the library opens.
        }());
        await ui.open(layout);
        await ui.readFilter('downloadLastOnFinalPage');
        if (layout == DownloadPageBodyType.grid) {
          expect(find.text('$_second(1)'), findsOneWidget);
          await ui.openFolder(_first, 1);
        }
        await ui.until(() => find.text('1/1').evaluate().isNotEmpty);
        final done = find.byWidgetPredicate((w) => w is Icon && w.icon == Icons.done && w.semanticLabel == 'downloaded'.tr);
        expect(done, findsWidgets);
        expect(ui.card(layout, 21), findsNothing);
        expect(ui.card(layout, 15), findsNothing);
        final sort = find.widgetWithIcon(IconButton, Icons.sort);
        if (layout == DownloadPageBodyType.grid) {
          expect(tester.widget<IconButton>(sort).onPressed, isNull);
        }
        await ui.readFilter('allDownloadStatuses');
        if (layout == DownloadPageBodyType.grid) {
          expect(tester.widget<IconButton>(sort).onPressed, isNotNull);
        }
        for (final gid in [11, 12, 15]) {
          expect(tile(gid), findsOneWidget);
          expect(find.descendant(of: tile(gid), matching: done), gid == 11 ? findsNothing : findsOneWidget);
          expect(find.descendant(of: tile(gid), matching: find.byIcon(Icons.menu_book_outlined)), findsNothing);
        }
        await ui.readFilter('downloadReadingInProgress');
        expect(find.text('4/10'), findsOneWidget);
        expect(find.text('1/1'), findsNothing);
        await ui.filter('paused');
        expect(find.text('noMatchingDownloads'.tr), findsOneWidget);
        await ui.filter('downloaded');

        // Rereading an earlier original page must move the book back into this filter.
        await pumpOperation(tester, readProgressService.updateReadProgress('14', 9));
        expect(ui.card(layout, 14), findsNothing);
        await pumpOperation(tester, readProgressService.updateReadProgress('14', 0));
        expect(find.text('1/10'), findsOneWidget);
        await ui.menu('multiSelect');
        if (layout == DownloadPageBodyType.list) {
          await ui.group(_first);
        }
        await ui.press('download-select-all');
        ui.expectSelected(1);
        await ui.readFilter('downloadNoReadingRecord');
        ui.expectSelected(0);
        expect(tester.widget<IconButton>(ui.button('download-batch-delete')).onPressed, isNull);
        expect(ui.card(layout, 12), findsOneWidget);
        expect(ui.card(layout, 15), findsNothing);
        expect(find.byIcon(Icons.menu_book_outlined), findsNothing);
        await pumpOperation(tester, readProgressService.deleteReadProgress('14'));
        expect(ui.card(layout, 14), findsOneWidget);
        final page12 = File(p.join(root.path, 'download', '12 - Book 12', '0.png'));
        final page14 = File(p.join(root.path, 'download', '14 - Book 14', '0.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(_png);
        final modified = {for (final page in [page12, page14]) page: page.lastModifiedSync()};
        await ui.press('download-select-all');
        ui.expectSelected(2);
        await ui.press('download-batch-delete');

        final second = sqlite3.open(p.join(root.path, 'db.sqlite'));
        try {
          second.execute("INSERT INTO local_config (config_key, sub_config_key, value, utime) VALUES ('readIndexRecord', '12', '1', 'second window')");
        } finally {
          second.dispose();
        }
        await ui.tap(find.widgetWithText(TextButton, 'delete'.tr));
        await ui.until(() => find.text('downloadSelectionChanged'.tr).evaluate().isNotEmpty);
        ui.expectSelected(1);
        expect(ui.card(layout, 12), findsNothing);
        final selectedIcon = layout == DownloadPageBodyType.list ? Icons.check_circle : Icons.check;
        expect(find.descendant(of: tile(14), matching: find.byIcon(selectedIcon)), findsOneWidget);

        await ui.press('download-batch-delete');
        final content = tester.widget<AlertDialog>(find.byType(AlertDialog)).content! as Text;
        expect(content.data, 'deleteSelectedDownloads'.trParams({'count': '1', 'group': _first}));
        await pumpOperation(tester, readProgressService.updateReadProgress('14', 0));
        await ui.tap(find.widgetWithText(TextButton, 'delete'.tr));
        ui.expectSelected(0);
        expect(tester.widget<IconButton>(ui.button('download-batch-delete')).onPressed, isNull);
        expect(ui.card(layout, 14), findsNothing);
        final rows = await ui.rows();
        expect([rows[12], rows[14]], everyElement(DownloadStatus.downloaded));
        for (final entry in modified.entries) {
          expect(entry.key.readAsBytesSync(), _png);
          expect(entry.key.lastModifiedSync(), entry.value);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('the $layout queue acts on its selected group and protects a replacement during confirmation', (tester) async {
      final ui = _Library(tester);
      try {
        await ui.open(layout);
        await ui.filter('paused');
        if (layout == DownloadPageBodyType.grid) {
          await ui.openFolder(_first, 1);
        }
        expect(ui.card(layout, 11), findsOneWidget);
        expect(ui.card(layout, 12), findsNothing);
        if (layout == DownloadPageBodyType.list) {
          expect(ui.card(layout, 22), findsOneWidget);
          expect(ui.card(layout, 21), findsNothing);
        }
        await ui.menu('multiSelect');
        if (layout == DownloadPageBodyType.list) {
          await ui.group(_first);
        }
        await ui.press('download-select-all');
        ui.expectSelected(1);
        await ui.filter('downloaded');
        ui.expectSelected(0);
        expect(ui.card(layout, 12), findsOneWidget);
        await ui.filter('paused');
        ui.expectSelected(0);
        await ui.press('download-select-all');
        ui.expectSelected(1);

        if (layout == DownloadPageBodyType.grid) {
          await ui.tap(find.byIcon(Icons.keyboard_return));
          await ui.openFolder(_second, 1);
          if (ui.button('download-select-all').evaluate().isEmpty) {
            await ui.menu('multiSelect');
          }
        } else {
          await ui.group(_second);
        }
        ui.expectSelected(0);
        await ui.press('download-select-all');
        await ui.press('download-batch-resume');
        await ui.until(() => service.galleryDownloadInfos[22]!.downloadProgress.downloadStatus == DownloadStatus.downloading);
        expect(await ui.rows(),
            {11: DownloadStatus.paused, 12: DownloadStatus.downloaded, 21: DownloadStatus.downloading, 22: DownloadStatus.downloading});
        await ui.until(() => ui.button('download-select-all').evaluate().isEmpty);

        await ui.filter('downloading');
        await ui.menu('multiSelect');
        if (layout == DownloadPageBodyType.list) {
          await ui.group(_second);
        }
        await ui.press('download-select-all');
        ui.expectSelected(2);
        await ui.press('download-batch-pause');
        await ui.until(() => ui.button('download-select-all').evaluate().isEmpty);
        expect(await ui.rows(), {11: DownloadStatus.paused, 12: DownloadStatus.downloaded, 21: DownloadStatus.paused, 22: DownloadStatus.paused});

        await ui.filter('paused');
        await ui.menu('multiSelect');
        if (layout == DownloadPageBodyType.list) {
          await ui.group(_second);
        }
        await ui.press('download-select-all');
        await ui.press('download-batch-delete');
        final confirmation = find.byType(AlertDialog);
        final content = tester.widget<AlertDialog>(confirmation).content! as Text;
        expect(content.data, allOf(contains('2'), contains(_second), contains(RegExp('local.*(image|file)', caseSensitive: false))));
        await ui.tap(find.widgetWithText(TextButton, 'cancel'.tr));
        expect((await ui.rows()).keys, unorderedEquals([11, 12, 21, 22]));
        final untouched = File(p.join(root.path, 'download', '11 - Book 11', '0.png'));
        final selected = File(p.join(root.path, 'download', '22 - Book 22', '0.png'));
        expect(selected.readAsBytesSync(), _png);
        await ui.press('download-batch-delete');

        // A different downloader removes this task and queues the same gallery again while the dialog is open.
        final old = service.galleryDownloadInfos[22]!;
        await pumpOperation(tester, () async {
          await service.deleteGallery(old, deleteImages: false);
          await service.downloadGallery(GalleryDownloadRequest(
            gid: old.gid,
            token: old.token,
            title: old.title,
            category: old.category,
            pageCount: old.pageCount,
            galleryUrl: old.galleryUrl,
            publishTime: old.publishTime,
            downloadOriginalImage: false,
            group: _second,
            tags: '',
          ));
          await service.pauseDownloadGallery(service.galleryDownloadInfos[22]!);
        }());
        expect(service.galleryDownloadInfos[22], isNot(same(old)));
        await ui.tap(find.widgetWithText(TextButton, 'delete'.tr));
        await ui.until(() => find.text('downloadSelectionChanged'.tr).evaluate().isNotEmpty);
        expect((await ui.rows()).keys, unorderedEquals([11, 12, 21, 22]));
        expect(selected.readAsBytesSync(), _png);
        expect(untouched.readAsBytesSync(), _png);

        await ui.press('download-select-all');
        await ui.press('download-batch-delete');
        await ui.tap(find.widgetWithText(TextButton, 'delete'.tr));
        await ui.until(() => ui.button('download-select-all').evaluate().isEmpty);
        expect((await ui.rows()).keys, unorderedEquals([11, 12]));
        expect(selected.existsSync(), isFalse);
        expect(untouched.readAsBytesSync(), _png);
        expect(tester.takeException(), isNull);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('the $layout single-gallery menu verifies files, cancels cleanly and retries only the remaining page', (tester) async {
      final ui = _Library(tester);
      try {
        await ui.open(layout);
        if (layout == DownloadPageBodyType.grid) {
          await ui.openFolder(_first, 2);
        }
        final directory = Directory(p.join(root.path, 'download', '12 - Book 12'));
        final healthy = File(p.join(directory.path, '0.png'));
        final missing = File(p.join(directory.path, '1.png'));
        final empty = File(p.join(directory.path, '3.png'));
        final other = File(p.join(root.path, 'download', '11 - Book 11', '0.png'));
        final before = await ui.changeCount();
        final initialFiles = directory.listSync().map((f) => p.basename(f.path)).toSet();
        final initialTimestamps = {for (final f in directory.listSync().whereType<File>()) f.path: f.lastModifiedSync()};

        Future<void> checkFiles() async {
          final title = ui.card(layout, 12);
          await ui.until(() => title.evaluate().isNotEmpty);
          await tester.ensureVisible(title);
          final mouse = await tester.startGesture(tester.getCenter(title), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
          await mouse.up();
          await tester.pump();
          await ui.tap(find.text('galleryRepairMenu'.tr));
        }

        Finder confirm(int count) => find.text('galleryRepairConfirm'.trParams({'count': '$count'}));
        final retry = find.text('galleryRepairRetry'.tr);
        final missingLabel = 'galleryRepairMissingPage'.trParams({'page': '2'});
        final emptyLabel = 'galleryRepairEmptyPage'.trParams({'page': '4'});
        void expectOriginal() {
          expect(directory.listSync().map((f) => p.basename(f.path)), unorderedEquals(initialFiles));
          for (final entry in initialTimestamps.entries) {
            expect(File(entry.key).lastModifiedSync(), entry.value);
          }
          expect(healthy.readAsBytesSync(), _png);
          expect(missing.existsSync(), isFalse);
          expect(empty.lengthSync(), 0);
          expect(source.downloads, isEmpty);
        }

        await checkFiles();
        await ui.until(() => confirm(2).evaluate().isNotEmpty);
        expect(find.text(missingLabel), findsOneWidget);
        expect(find.text(emptyLabel), findsOneWidget);
        await ui.tap(find.widgetWithText(TextButton, 'cancel'.tr));
        expect(await ui.changeCount(), before);
        expectOriginal();

        final absent = directory.renameSync('${directory.path}-offline');
        await checkFiles();
        await ui.until(() => find.text('galleryRepairDirectoryUnavailable'.tr).evaluate().isNotEmpty);
        expect(confirm(2), findsNothing);
        expect(directory.existsSync(), isFalse);
        expect(await ui.changeCount(), before);
        absent.renameSync(directory.path);
        expectOriginal();
        await ui.tap(retry);
        await ui.until(() => confirm(2).evaluate().isNotEmpty);
        await ui.tap(confirm(2));
        await ui.until(() => retry.evaluate().isNotEmpty);
        expect(find.textContaining(emptyLabel), findsOneWidget);
        expect(find.textContaining(missingLabel), findsNothing);
        expect(missing.readAsBytesSync(), _png);
        expect(empty.lengthSync(), 0);
        expect(healthy.lastModifiedSync(), initialTimestamps[healthy.path]);
        expect(source.downloads, ['1.png', '3.png']);

        source.allowLastPage = true;
        await ui.tap(retry);
        await ui.until(() => confirm(1).evaluate().isNotEmpty);
        expect(empty.lengthSync(), 0, reason: 'Rechecking waits for a second confirmation');
        await ui.tap(confirm(1));
        await ui.until(() => find.text('galleryRepairHealthy'.trParams({'count': '4'})).evaluate().isNotEmpty);
        expect(source.downloads, ['1.png', '3.png', '3.png']);
        expect(empty.readAsBytesSync(), _png);
        expect(healthy.lastModifiedSync(), initialTimestamps[healthy.path]);
        expect(other.readAsBytesSync(), _png);
        expect((await ui.rows())[12], DownloadStatus.downloaded);
        expect(tester.takeException(), isNull);
      } finally {
        await closeFixture(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }

  testWidgets('the selected reading filter wraps its full label at narrow widths and larger text sizes', (tester) async {
    final ui = _Library(tester);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    try {
      await ui.open(DownloadPageBodyType.grid);
      await pumpOperation(tester, Get.updateLocale(const Locale('ru', 'RU')));
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      await ui.readFilter('downloadLastOnFinalPage');
      for (final width in [320.0, 530.0]) {
        tester.view.physicalSize = Size(width, 890);
        await tester.pump();
        final button = ui.button('download-read-status-filter');
        final value = find.descendant(of: button, matching: find.text('downloadLastOnFinalPage'.tr)).hitTestable();
        final paragraph = tester.renderObject<RenderParagraph>(value);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(tester.getRect(button).contains(tester.getBottomRight(value) - const Offset(1, 1)), isTrue);
      }
      expect(tester.takeException(), isNull);
    } finally {
      await closeFixture(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('filtered grid folders show their own covers and support keyboard selection and empty navigation', (tester) async {
    final ui = _Library(tester);
    final secondCover = File(p.join(root.path, 'download', '22 - Book 22', '0.png'));
    secondCover.writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGNIcUsBIgAHaQIde1P5CgAAAABJRU5ErkJggg=='));
    Finder folder(String group) => find.byWidgetPredicate((w) => w is GridGroup && w.groupName == group);
    int? coverWidth(String group) => tester
        .widgetList<ExtendedRawImage>(find.descendant(of: folder(group), matching: find.byType(ExtendedRawImage)))
        .firstOrNull?.image?.width;

    Future<void> tabTo(Finder target) async {
      final focus = Focus.of(tester.element(target));
      for (var step = 0; step < 24 && !focus.hasPrimaryFocus; step++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(focus.hasPrimaryFocus, isTrue);
    }

    try {
      await ui.open(DownloadPageBodyType.grid);
      tester.view.physicalSize = const Size(880, 720);
      await tester.pump();
      await ui.filter('paused');
      await ui.until(() => coverWidth(_first) == 1 && coverWidth(_second) == 2);
      await tabTo(find.text('$_second(1)'));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      final book = ui.card(DownloadPageBodyType.grid, 22);
      await ui.until(() => book.evaluate().isNotEmpty);
      expect(ui.card(DownloadPageBodyType.grid, 11), findsNothing);
      await ui.menu('multiSelect');
      await tabTo(book);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      ui.expectSelected(1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(ui.button('download-select-all'), findsNothing);

      await ui.tap(find.byIcon(Icons.keyboard_return));
      await ui.filter('downloaded');
      expect(find.descendant(of: folder(_second), matching: find.byIcon(Icons.folder)), findsOneWidget);
      await tabTo(find.text('$_second(0)'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await ui.until(() => find.text('noMatchingDownloads'.tr).evaluate().isNotEmpty);
      expect(find.byType(GridGallery), findsNothing);
      expect(await ui.rows(), {11: DownloadStatus.paused, 12: DownloadStatus.downloaded, 21: DownloadStatus.downloading, 22: DownloadStatus.paused});
    } finally {
      await closeFixture(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}

Future<Map<int, DownloadStatus>> _rows() async => {
      for (final row in await GalleryDao.selectGalleries()) row.gid: DownloadStatus.values[row.downloadStatusIndex],
    };

class _Library {
  final WidgetTester tester;
  _Library(this.tester);

  Future<void> open(DownloadPageBodyType layout) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(layout == DownloadPageBodyType.grid ? 320 : 420, 890);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await pumpOperation(tester, galleryDownloadService.doInitBean());
    // Start the running fixture only after its offline executor is in place.
    galleryDownloadService.executor = _HeldExecutor();
    await pumpOperation(tester, galleryDownloadService.resumeDownloadGalleryByGid(21));
    await pumpOperation(tester, localConfigService.write(configKey: ConfigEnum.downloadPageBodyType, value: layout.index.toString()));
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const DownloadPage(),
      getPages: [GetPage(name: Routes.read, page: () => Scaffold(body: Text('Reader ${(Get.arguments as ReadPageInfo).gid}')))],
    ));
    await until(() => (defaultTargetPlatform == TargetPlatform.macOS ? button('download-status-filter') : find.text('$_first(2)')).evaluate().isNotEmpty);
  }

  Future<int> changeCount() => pumpOperation(tester, appDb.customSelect('SELECT total_changes() AS n').getSingle().then((row) => row.read<int>('n')));
  Future<Map<int, DownloadStatus>> rows() => pumpOperation(tester, _rows());
  Finder card(DownloadPageBodyType layout, int gid) =>
      layout == DownloadPageBodyType.list ? find.text('Book $gid') : find.byWidgetPredicate((w) => w is GridGallery && w.gid == gid);
  Finder tile(DownloadPageBodyType layout, int gid) {
    final target = card(layout, gid);
    return layout == DownloadPageBodyType.list ? find.ancestor(of: target, matching: find.byType(Slidable)) : target;
  }

  Finder button(String key) => find.byKey(ValueKey(key));
  Future<void> press(String key) => tap(button(key));
  Future<void> openFolder(String group, int count) => tap(find.text('$group($count)'));
  Future<void> group(String label) async {
    await press('download-selection-group');
    await tap(find.descendant(of: find.byType(DropdownMenuItem<String>), matching: find.text(label)).hitTestable().last);
  }

  Future<void> filter(String label) async {
    await press('download-status-filter');
    await tap(find.descendant(of: find.byType(DropdownMenuItem<DownloadStatus>), matching: find.text(label.tr)).hitTestable().last);
  }

  Future<void> readFilter(String label) async {
    await press('download-read-status-filter');
    await tap(find.descendant(of: find.byType(DropdownMenuItem<GalleryReadStatus>), matching: find.text(label.tr)).hitTestable().last);
  }

  GalleryDownloadPageMixin get page => tester.widget<GalleryDownloadPageMixin>(find.byWidgetPredicate((w) => w is GalleryDownloadPageMixin));
  Finder get menuButton => find.descendant(of: find.byType(AppBar), matching: find.byWidgetPredicate((w) => w is PopupMenuButton));

  Future<void> menu(String item) async {
    await tap(menuButton);
    await tap(find.text(item.tr));
  }

  void expectSelected(int count) => expect(find.text('downloadSelectedCount'.trParams({'count': '$count'})), findsOneWidget);
  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
  }

  Future<void> until(bool Function() condition) => pumpUntil(tester, condition);
}

class _PageImages extends EHRequest {
  final downloads = <String>[];
  bool allowLastPage = false;
  @override
  Future<T> download<T>(
      {required String url,
      required String path,
      ProgressCallback? onReceiveProgress,
      CancelToken? cancelToken,
      bool appendMode = false,
      bool preserveHeaderCase = true,
      int? receiveTimeout,
      String? range,
      bool deleteOnError = true,
      HtmlParser<T>? parser}) async {
    final page = Uri.parse(url).pathSegments.last;
    downloads.add(page);
    if (page == '3.png' && !allowLastPage) {
      throw StateError('Fixture image is temporarily unavailable');
    }
    await File(path).writeAsBytes(_png);
    return Response<dynamic>(requestOptions: RequestOptions(path: url), statusCode: 200) as T;
  }

  @override
  Future<T> requestDetailPage<T>(
          {required String galleryUrl,
          int thumbnailsPageIndex = 0,
          bool useCacheIfAvailable = true,
          CancelToken? cancelToken,
          required HtmlParser<T> parser}) async =>
      throw StateError('Offline fixture');
}

class _HeldExecutor implements EHExecutor {
  @override
  Future<R> scheduleTask<R>(int priority, AsyncTask<R> task) => Completer<R>().future;
  @override
  void cancelTask(AsyncTask task) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
  @override
  void debug(Object msg, [bool withStack = false]) {}
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
  @override
  void download(Object msg) {}
}
