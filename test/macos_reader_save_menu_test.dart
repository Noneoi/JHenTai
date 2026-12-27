import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart' show cacheImageFolderName, keyToMd5;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQ3+L6HwAEJgIYaXV4ogAAAABJRU5ErkJggg==');

void main() {
  for (final mode in [ReadMode.online, ReadMode.downloaded, ReadMode.archive]) {
    testWidgets('the macOS ${mode.name} reader offers quick save and a separate cancellable Save As', (tester) async {
      final root = Directory.systemTemp.createTempSync('jhentai-reader-menu-');
      final quick = Directory(p.join(root.path, 'quick'))..createSync();
      final picked = Directory(p.join(root.path, 'picked'))..createSync();
      final previousPath = pathService;
      final previousPaths = PathProviderPlatform.instance;
      final previousDownload = downloadSetting;
      final previousService = galleryDownloadService;
      final previousLayout = styleSetting.actualLayout;
      const channel = MethodChannel('jhentai/single_image_save_as');
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        // The resident image stub owns no download tasks.
        galleryDownloadService.galleryDownloadInfos.remove(77);
        await galleryDownloadService.shutdown();
        Get.reset();
        styleSetting.actualLayout = previousLayout;
        galleryDownloadService = previousService;
        downloadSetting = previousDownload;
        PathProviderPlatform.instance = previousPaths;
        pathService = previousPath;
        root.deleteSync(recursive: true);
      });
      pathService = PathService()
        ..appDocDir = root
        ..tempDir = root;
      PathProviderPlatform.instance = _FixturePaths(root.path);
      downloadSetting = DownloadSetting()..singleImageSavePath = quick.path.obs;
      galleryDownloadService = Get.put(GalleryDownloadService(), permanent: true);
      styleSetting.actualLayout = LayoutMode.desktop;
      const url = 'https://example.invalid/reader-fixture.png';
      final source = mode == ReadMode.online ? File(p.join(root.path, cacheImageFolderName, keyToMd5(url))) : File(p.join(root.path, 'pages', 'page-2.png'));
      source.parent.createSync(recursive: true);
      source.writeAsBytesSync(_png);
      final image = GalleryImage(
        url: url,
        originalImageUrl: 'https://example.invalid/original',
        path: mode == ReadMode.online ? null : p.relative(source.path, from: root.path),
        downloadStatus: DownloadStatus.downloaded,
      );
      if (mode == ReadMode.downloaded) {
        galleryDownloadService.galleryDownloadInfos[77] = _ResidentPages(image);
      }
      final reader = Get.put<ReadPageLogic>(
          _FixtureReader(
              readPageInfo: ReadPageInfo(
            mode: mode,
            downloadGallery: mode == ReadMode.downloaded ? galleryDownloadService.galleryDownloadInfos[77] : null,
            gid: 77,
            token: 'abc',
            galleryTitle: 'Synthetic pages',
            initialIndex: 0,
            pageCount: 1,
            readProgressRecordStorageKey: 'fixture',
            useSuperResolution: false,
            images: [image],
          )),
          permanent: true);
      reader.state.thumbnails[0] = GalleryThumbnail(href: url, isLarge: false, thumbUrl: url);
      if (mode == ReadMode.online) {
        reader.state.images[0] = image;
      }
      reader.state.imageContainerSizes[0] = const Size(100, 100);

      bool accept = false;
      final sourcePaths = <String>[];
      final output = File(p.join(picked.path, 'chosen.png'));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'save');
        expect(call.arguments['fileName'], '77_abc_0.png');
        final source = File(call.arguments['sourcePath'] as String);
        expect(source.readAsBytesSync(), _png);
        sourcePaths.add(source.path);
        if (accept) {
          source.copySync(output.path);
        }
        return accept;
      });

      final layout = HorizontalPageLayout();
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: Scaffold(
            body: Center(
                child: Builder(
                    builder: (context) => mode == ReadMode.online ? layout.buildItemInOnlineMode(context, 0) : layout.buildItemInLocalMode(context, 0)))),
      ));
      Future<void> openMenu() async {
        final gesture = await tester.startGesture(tester.getCenter(find.byType(EHImage)), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await gesture.up();
        await tester.pump();
      }

      final quickAction = mode == ReadMode.online ? '${'save'.tr}(${'resampleImage'.tr})' : 'save'.tr;
      await openMenu();
      expect(find.text(quickAction), findsOneWidget);
      expect(find.text('saveOriginalImageAs'.tr), findsNothing);
      await tester.tap(find.text('saveImageAs'.tr));
      await _until(tester, () => sourcePaths.length == 1 && (mode != ReadMode.online || !File(sourcePaths.first).existsSync()));
      expect(picked.listSync(), isEmpty);
      expect(quick.listSync(), isEmpty);
      accept = true;
      await openMenu();
      await tester.tap(find.text('saveImageAs'.tr));
      await _until(tester, () => output.existsSync() && (mode != ReadMode.online || !File(sourcePaths.last).existsSync()));
      expect(output.readAsBytesSync(), _png);
      expect(quick.listSync(), isEmpty);
      expect(downloadSetting.singleImageSavePath.value, quick.path);

      await openMenu();
      await tester.tap(find.text(quickAction));
      final quickFile = File(p.join(quick.path, '77_abc_0.png'));
      await _until(tester, () => quickFile.existsSync() && quickFile.lengthSync() == _png.length);
      expect(quickFile.readAsBytesSync(), _png);
      expect(sourcePaths, hasLength(2));
      expect(source.readAsBytesSync(), _png);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (int attempt = 0; attempt < 120; attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) {
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Timed out waiting for the reader save action');
}

// Register the materialized page the reader already has, without starting its account, battery or reading-progress services.
class _FixtureReader extends ReadPageLogic {
  _FixtureReader({required super.readPageInfo});

  @override
  void onReady() {}

  @override
  void onClose() {
    closeOnlineReader();
    state.dispose();
  }
}

class _ResidentPages extends Fake implements GalleryDownloadInfo {
  _ResidentPages(GalleryImage page) : images = [page];

  @override
  final List<GalleryImage?> images;

  @override
  Future<void> retainImages({required String owner}) async {}

  @override
  GalleryImage? imageAtSync(int serialNo) => images[serialNo];
}

class _FixturePaths extends PathProviderPlatform {
  _FixturePaths(this.path);
  final String path;

  @override
  Future<String?> getTemporaryPath() async => path;
}
