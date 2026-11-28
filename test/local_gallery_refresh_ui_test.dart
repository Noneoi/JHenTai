import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/download/grid/local/local_gallery_grid_page.dart';
import 'package:jhentai/src/pages/download/list/local/local_gallery_list_page.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingState;
import 'package:path/path.dart' as p;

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

  for (final fails in [false, true]) {
    testWidgets('resetting the download path keeps the selected path after the scan ${fails ? 'fails' : 'succeeds'}',
        (tester) async {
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

      await tester.longPress(find.widgetWithText(ListTile, 'resetDownloadPath'.tr));
      await tester.pump();
      final progressIndicator = find.byType(CupertinoActivityIndicator);
      expect(progressIndicator, findsOneWidget);
      final scannedBeforeSave = scan.started;
      setting.saved.complete(1);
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

      expect(downloadSetting.downloadPath.value, destination);
      expect(progressIndicator, findsNothing);
      expect(find.text('refreshGalleryFailed'.tr), fails ? findsOneWidget : findsNothing);
      expect(scanLog.errors, fails ? [(failure, stack)] : isEmpty);
      await tester.pump(const Duration(seconds: 3));
      expect(scannedBeforeSave, isFalse, reason: 'Scanning must wait for the path to be saved');
    }, skip: !Platform.isMacOS && !Platform.isLinux);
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
  bool started = false;

  @override
  Future<void> refreshLocalGalleries() {
    started = true;
    return result.future;
  }
}

class _DownloadSettingWithPendingSave extends DownloadSetting {
  final saved = Completer<int>();

  @override
  Future<int> saveBeanConfig() => saved.future;
}

class _ScanLog extends LogService {
  final errors = <(Object?, StackTrace?)>[];

  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add((error, stackTrace));
}
