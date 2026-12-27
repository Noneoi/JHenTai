import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/download/grid/local/local_gallery_grid_page.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page.dart';
import 'package:jhentai/src/pages/download/mixin/local/local_gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingState;
import 'package:path/path.dart' as p;

import 'fixtures/pump_io.dart';

void main() {
  late _PendingScan scan;
  late _ScanLog scanLog;

  setUp(() {
    final previousService = localGalleryService;
    final previousLog = log;
    scan = _PendingScan();
    scanLog = _ScanLog();
    localGalleryService = scan;
    log = scanLog;
    addTearDown(() {
      localGalleryService = previousService;
      log = previousLog;
      FToast().context = null;
      Get.reset();
    });
  });

  testWidgets('list and grid include root-level books without looking up files while building the cards', (tester) async {
    Get.put<LocalGalleryService>(scan..loadingState = LoadingState.success);
    final list = LocalGalleryListPage();
    final grid = LocalGalleryGridPage();
    await _pumpPage(tester, list);
    final context = tester.element(find.byType(Scaffold));
    final books = [for (var i = 0; i < 50; i++) LocalGallery(title: 'Book', path: '/$i/Book', cover: GalleryImage(url: ''))];
    scan.path2GalleryDir[LocalGalleryService.rootPath] = books;
    IOOverrides.runZoned(() {
      expect(list.logic.computeItemCount(), books.length);
      for (var i = 0; i < books.length; i++) {
        expect(list.galleryItemBuilder(context, i).key, ValueKey(books[i].path));
      }
      expect(grid.getChildren(context), hasLength(books.length));
    },
        createDirectory: (path) => fail('Unexpected directory access: $path'),
        createFile: (path) => fail('Unexpected file access: $path'),
        fseGetTypeSync: (path, _) => fail('Unexpected file type lookup: $path'));
  });

  for (final grid in [false, true]) {
    testWidgets('${grid ? 'grid' : 'list'} confirms the exact path and reports deletion failure after navigation', (tester) async {
      Get.put<LocalGalleryService>(scan..loadingState = LoadingState.success);
      final page = grid ? LocalGalleryGridPage() : LocalGalleryListPage();
      final LocalGalleryDownloadPageLogicMixin logic;
      if (page is LocalGalleryListPage) {
        logic = page.logic;
      } else {
        logic = (page as LocalGalleryGridPage).logic;
      }
      final gallery = LocalGallery(title: 'Book', path: '/A/Book', cover: GalleryImage(url: ''));
      logic.currentPath = '/A';
      await _pumpPage(tester, page);

      final cancel = logic.handleRemoveItem(gallery);
      await tester.pumpAndSettle();
      expect(find.textContaining(gallery.path), findsOneWidget);
      await tester.tap(find.text('cancel'.tr));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      await cancel;
      expect(scan.removals, isEmpty);

      var finished = false;
      final remove = logic.handleRemoveItem(gallery).then((_) => finished = true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'.tr));
      await tester.pumpAndSettle();
      expect(scan.removals, [(gallery, '/A')]);
      expect(finished, isFalse);
      logic.currentPath = '/B';
      scan.deletion.complete(false);
      await tester.pumpAndSettle();
      expect(finished, isTrue);
      await remove;
      expect(logic.currentPath, '/B');
      expect(scan.removals, [(gallery, '/A')]);
      expect(find.text('deleteLocalGalleryFailed'.tr), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  }

  testWidgets('a change of directory while the confirmation is open cancels the deletion', (tester) async {
    Get.put<LocalGalleryService>(scan..loadingState = LoadingState.success);
    final page = LocalGalleryListPage();
    page.logic.currentPath = '/A';
    await _pumpPage(tester, page);
    final pending = page.logic.handleRemoveItem(_gallery('Book'));
    await tester.pumpAndSettle();
    page.logic.currentPath = '/B';
    await tester.tap(find.text('OK'.tr));
    await tester.pumpAndSettle();
    expect(scan.removals, isEmpty);
    expect(find.text('deleteLocalGalleryFailed'.tr), findsOneWidget);
    await pending;
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('list refresh waits for the scan before returning to the root and showing the new count', (tester) async {
    Get.put<LocalGalleryService>(scan..loadingState = LoadingState.success);
    final page = LocalGalleryListPage();
    page.logic.currentPath = 'Albums';
    await _pumpPage(tester, page);
    scan.allGalleries.add(_gallery('Existing'));

    bool finished = false;
    final refresh = page.logic.handleRefreshLocalGallery().then((_) => finished = true);
    await tester.pump();
    final finishedWhileScanning = finished;
    expect(find.byIcon(Icons.keyboard_return), findsOneWidget);
    expect(find.textContaining('newGalleryCount'.tr), findsNothing);

    scan.allGalleries.add(_gallery('New'));
    scan.result.complete();
    await refresh;
    await tester.pump();

    expect(page.logic.currentPath, LocalGalleryService.rootPath);
    expect(find.byIcon(Icons.keyboard_return), findsNothing);
    expect(find.text("${'newGalleryCount'.tr}: 1"), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(finishedWhileScanning, isFalse, reason: 'Refresh must wait for the scan');
  });

  testWidgets('a failed refresh from the grid menu keeps the current directory and shows an error', (tester) async {
    final page = LocalGalleryGridPage();
    page.logic.currentPath = 'Albums';
    await _pumpPage(tester, page);
    await tester.tap(find.byWidgetPredicate((widget) => widget is PopupMenuButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('refresh'.tr));
    await tester.pumpAndSettle();
    expect(scan.started, isTrue);

    final failure = StateError('scan failed');
    final stack = StackTrace.current;
    scan.result.completeError(failure, stack);
    await tester.pumpAndSettle();

    expect(page.logic.currentPath, 'Albums');
    expect(find.textContaining('newGalleryCount'.tr), findsNothing);
    expect(find.text('refreshGalleryFailed'.tr), findsOneWidget);
    expect(scanLog.errors, [(failure, stack)]);
    await tester.pump(const Duration(seconds: 3));
  });

  Future<_DownloadSettingWithPendingSave> openSettings(WidgetTester tester) async {
    final temp = Directory.systemTemp.createTempSync('jhentai-refresh-ui-');
    final old = Directory(p.join(temp.path, 'old'))..createSync();
    final destination = p.join(temp.path, 'download');
    final previousSetting = downloadSetting;
    final setting = _DownloadSettingWithPendingSave()
      ..downloadPath = old.path.obs
      ..defaultDownloadPath = destination
      ..extraGalleryScanPath = <String>[].obs
      ..singleImageSavePath = temp.path.obs;
    downloadSetting = setting;
    addTearDown(() {
      downloadSetting = previousSetting;
      temp.deleteSync(recursive: true);
    });
    await _pumpPage(tester, const SettingDownloadPage());

    return setting;
  }

  WidgetTesterCallback withSettings(Future<void> Function(WidgetTester, _DownloadSettingWithPendingSave) body) {
    return (tester) async {
      final previousDb = appDb;
      final warn = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      appDb = AppDb.forTesting(NativeDatabase.memory());
      addTearDown(() {
        appDb = previousDb;
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = warn;
      });
      try {
        await body(tester, await openSettings(tester));
      } finally {
        // Drift finishes its last query on the widget test's simulated clock.
        await pumpOperation(tester, appDb.close());
      }
    };
  }

  testWidgets('a manual selection keeps an existing file on conflict and can be retried after the conflict is resolved', withSettings((tester, setting) async {
    final old = setting.downloadPath.value;
    final destination = Directory(p.join(p.dirname(old), 'picked'))..createSync();
    FilePicker.platform = _DirectoryPicker(destination.path);
    final sentinel = File(p.join(destination.path, 'JHenTaiTest'))..writeAsStringSync('mine');
    File(p.join(old, '.nomedia')).createSync();
    final conflict = File(p.join(destination.path, '.nomedia'))..writeAsStringSync('another file');

    final tile = find.widgetWithText(ListTile, 'downloadPath'.tr);
    await tester.longPress(tile);
    await pumpUntil(tester, () => scanLog.errors.isNotEmpty);
    expect(find.text('operationFailed'.tr), findsOneWidget);
    expect(setting.downloadPath.value, old);
    expect(setting.saving, isFalse);
    expect(scan.started, isFalse);
    expect(conflict.readAsStringSync(), 'another file');
    expect(sentinel.readAsStringSync(), 'mine');
    await tester.pump(const Duration(seconds: 3));

    conflict.writeAsStringSync('');
    setting.saved.complete();
    await tester.longPress(tile);
    await pumpUntil(tester, () => scan.started);
    scan.result.complete();
    await tester.pump();
    expect(setting.downloadPath.value, destination.path);
    expect(sentinel.readAsStringSync(), 'mine');
    expect(find.byType(CupertinoActivityIndicator), findsNothing);
  }), skip: !Platform.isMacOS && !Platform.isLinux);

  for (final fails in [false, true]) {
    testWidgets('resetting the download path keeps the selected path after the scan ${fails ? 'fails' : 'succeeds'}', withSettings((tester, setting) async {
      final old = setting.downloadPath.value;
      await tester.longPress(find.widgetWithText(ListTile, 'resetDownloadPath'.tr));
      await tester.pump();
      final progressIndicator = find.byType(CupertinoActivityIndicator);
      expect(progressIndicator, findsOneWidget);
      await pumpUntil(tester, () => setting.saving);
      final scannedBeforeSave = scan.started;
      expect(setting.downloadPath.value, old);
      setting.saved.complete();
      await tester.pump();
      expect(scan.started, isTrue);
      expect(progressIndicator, findsOneWidget);

      final failure = StateError('scan failed');
      final stack = StackTrace.current;
      if (fails) {
        scan.result.completeError(failure, stack);
      } else {
        scan.result.complete();
      }
      await tester.pump();

      expect(downloadSetting.downloadPath.value, setting.defaultDownloadPath);
      expect(progressIndicator, findsNothing);
      expect(find.text('refreshGalleryFailed'.tr), fails ? findsOneWidget : findsNothing);
      expect(scanLog.errors, fails ? [(failure, stack)] : isEmpty);
      await tester.pump(const Duration(seconds: 3));
      expect(scannedBeforeSave, isFalse, reason: 'Scanning must wait for the path to be saved');
    }), skip: !Platform.isMacOS && !Platform.isLinux);
  }
}

Future<void> _pumpPage(WidgetTester tester, Widget page) async {
  const locale = Locale('zh', 'CN');
  await tester.pumpWidget(GetMaterialApp(
    locale: locale,
    supportedLocales: const [locale],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    translations: LocaleText(),
    home: page,
  ));
  initToast(tester.element(find.byType(Scaffold)));
}

LocalGallery _gallery(String name) => LocalGallery(title: name, path: name, cover: GalleryImage(url: ''));

class _PendingScan extends LocalGalleryService {
  late final result = Completer<void>();
  late final deletion = Completer<bool>();
  final removals = <(LocalGallery, String)>[];
  bool started = false;

  @override
  Future<bool> deleteGallery(LocalGallery gallery, String parentPath) {
    removals.add((gallery, parentPath));
    return deletion.future;
  }

  @override
  Future<void> refreshLocalGalleries() {
    started = true;
    return result.future;
  }
}

class _DirectoryPicker extends FilePicker {
  _DirectoryPicker(this.path);
  final String path;

  @override
  Future<String?> getDirectoryPath({String? dialogTitle, bool lockParentWindow = false, String? initialDirectory}) async => path;
}

class _DownloadSettingWithPendingSave extends DownloadSetting {
  final saved = Completer<void>();
  bool saving = false;

  @override
  Future<void> saveDownloadPath(String next, {Future<void> Function()? prepare, Future<void> Function()? validate}) async {
    saving = true;
    await saved.future;
    await validate?.call();
    downloadPath.value = next;
  }
}

class _ScanLog extends LogService {
  final errors = <(Object?, StackTrace?)>[];

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add((error, stackTrace));
}
