import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart' show ExtendedRawImage;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/setting/read/reader_appearance_settings.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

const _screen = Key('reader-frame');
const _green = Color(0xff1fb445);

Future<List<Color>> _pixels(WidgetTester tester, List<Offset> points) async {
  final frame = tester.renderObject<RenderRepaintBoundary>(find.byKey(_screen));
  return (await tester.runAsync(() async {
    final image = await frame.toImage();
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return points.map((point) {
        final offset = 4 * (point.dy.floor() * image.width + point.dx.floor());
        return Color.fromARGB(data.getUint8(offset + 3), data.getUint8(offset), data.getUint8(offset + 1), data.getUint8(offset + 2));
      }).toList();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(42, 2);
  setUp(fixture.install);

  Future<void> open(WidgetTester tester, ReadMode mode, ReadDirection direction) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 520);
    addTearDown(tester.view.reset);
    final layout = styleSetting.actualLayout;
    styleSetting.actualLayout = LayoutMode.desktop;
    addTearDown(() => styleSetting.actualLayout = layout);
    readSetting.readDirection.value = direction;
    readSetting.showThumbnails.value = false;
    await tester.pumpWidget(GetMaterialApp(
      locale: const Locale('ru', 'RU'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [
        GetPage(
          name: '/reader',
          page: () => const Scaffold(body: RepaintBoundary(key: _screen, child: ReadPage())),
          binding: BindingsBuilder(() {
            final reader = ReadPageLogic(readPageInfo: Get.arguments as ReadPageInfo);
            if (mode == ReadMode.online) {
              for (final (index, image) in fixture.images.indexed) {
                reader.state.images[index] = GalleryImage(url: image.url);
                reader.state.thumbnails[index] = GalleryThumbnail(href: image.url, isLarge: true, thumbUrl: image.url);
              }
            }
            Get.put<ReadPageLogic>(reader);
          }),
        ),
      ],
    ));
    Get.toNamed<void>('/reader',
        arguments: ReadPageInfo(
          mode: mode,
          gid: 42,
          token: '0123456789',
          galleryTitle: 'Reader fixture',
          initialIndex: 0,
          pageCount: fixture.pageCount,
          images: fixture.images,
          readProgressRecordStorageKey: 'reader-appearance',
          useSuperResolution: false,
        ));
    await pumpUntil(tester, () => Get.isRegistered<ReadPageLogic>() && Get.find<ReadPageLogic>().state.imageContainerSizes[0] != null);
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('reader settings persist a white spread and dim only its cached online images', (tester) async {
    try {
      await open(tester, ReadMode.online, ReadDirection.left2rightDoubleColumn);
      const points = [Offset(160, 260), Offset(320, 260), Offset(160, 20)];
      expect(await _pixels(tester, points), [_green, Colors.black, Colors.black]);

      await tester.tapAt(const Offset(320, 260));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('readSetting'.tr));
      await tester.pumpAndSettle();
      final appearance = find.byType(ReaderAppearanceSettings);
      expect(tester.getSize(appearance).width, lessThanOrEqualTo(360));
      await tester.tap(find.widgetWithText(ChoiceChip, ReaderBackground.white.labelKey.tr));
      await tester.tap(find.descendant(of: appearance, matching: find.byType(Slider)));
      await tester.pump();
      final config = await pumpOperation(tester, localConfigService.read(configKey: ConfigEnum.readSetting));
      final restored = ReadSetting()..applyBeanConfig(config!);
      expect(restored.readerBackground.value, ReaderBackground.white);
      expect(restored.readerImageBrightness.value, 50);
      final legacy = jsonDecode(config) as Map<String, dynamic>;
      legacy.remove('readerBackground');
      legacy.remove('readerImageBrightness');
      restored.applyBeanConfig(jsonEncode(legacy));
      expect(restored.readerBackground.value, ReaderBackground.black);
      expect(restored.readerImageBrightness.value, 100);

      await tester.tapAt(const Offset(12, 260));
      await tester.pumpAndSettle();
      expect(appearance, findsNothing);
      expect(tester.widget<Icon>(find.byIcon(Icons.settings)).color, Colors.white);
      await tester.tapAt(const Offset(320, 260));
      await tester.pumpAndSettle();
      final colors = await _pixels(tester, [...points, const Offset(636, 515)]);
      expect(colors.first.g, closeTo(_green.g / 2, 1 / 255));
      expect(colors.sublist(1, 3), [Colors.white, Colors.white]);
      expect(colors.last.computeLuminance(), lessThan(0.12));
      final reader = Get.find<ReadPageLogic>();
      final pageNumber = '${reader.state.readPageInfo.currentImageIndex + 1}/${fixture.pageCount}';
      expect(DefaultTextStyle.of(tester.element(find.text(pageNumber))).style.color, Colors.white);

      reader.state.thumbnails[0] = null;
      reader.state.parseImageHrefErrorMsg = 'Page unavailable';
      reader.state.parseImageHrefsStates[0] = LoadingState.error;
      reader.update(['${reader.onlineImageId}::0']);
      await tester.pump();
      expect(DefaultTextStyle.of(tester.element(find.text('Page unavailable'))).style.color, Colors.black87);
      final warning = tester.widget<Icon>(find.byIcon(Icons.warning)).color!;
      expect(1.05 / (warning.computeLuminance() + 0.05), greaterThan(3));
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('local page gaps, loading text and single-page margins follow the canvas', (tester) async {
    try {
      readSetting.imageRegionWidthRatio.value = 40;
      readSetting.readerBackground.value = ReaderBackground.white;
      readSetting.readerImageBrightness.value = 0;
      fixture.images[1].downloadStatus = DownloadStatus.paused;
      await open(tester, ReadMode.local, ReadDirection.top2bottomList);
      final image = tester.getRect(find.byType(ExtendedRawImage).first);
      final gap = Offset(image.center.dx, image.bottom + readSetting.imageSpace.value / 2);
      expect(await _pixels(tester, [image.center, gap, gap.translate(0, 24)]), [Colors.black, Colors.white, Colors.white]);
      expect(DefaultTextStyle.of(tester.element(find.text('paused'.tr))).style.color, Colors.black87);

      readSetting.readerBackground.value = ReaderBackground.darkGray;
      readSetting.readerImageBrightness.value = 100;
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      await pumpUntil(tester, () => Get.find<ReadPageLogic>().state.imageContainerSizes[0]?.width == 640);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(await _pixels(tester, [const Offset(320, 260), const Offset(8, 260)]), [_green, ReaderBackground.darkGray.color]);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('reader samples a reduced static scan at the physical zoom level', (tester) async {
    try {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
        final ink = Paint()..color = Colors.black;
        for (int x = 0; x < 1536; x += 4) {
          canvas.drawRect(Rect.fromLTWH(x.toDouble(), 0, 2, 1536), ink);
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(1536, 1536);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${pathService.tempDir.path}/0.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
        picture.dispose();
      });
      readSetting.imageRegionWidthRatio.value = 100;
      readSetting.enableDoubleTapToScaleUp.value = true;
      await open(tester, ReadMode.local, ReadDirection.top2bottomList);
      final scan = find.byWidgetPredicate((w) => w is ExtendedRawImage && w.image?.width == 1536);
      FilterQuality sampling() => tester.widget<ExtendedRawImage>(scan).filterQuality;
      expect(sampling(), FilterQuality.medium);
      final samplePoints = List.generate(40, (i) => Offset(100.5 + i, 130.5));
      final colors = await _pixels(tester, samplePoints);
      // Adjacent physical pixels have a 2.4-pixel source footprint. Each
      // contains ink and paper, even where bilinear sampling chooses solid ink.
      expect(colors.every((color) => color.r > 0.05 && color.r < 0.95), isTrue);

      await tester.tapAt(const Offset(300, 230));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(300, 230));
      await tester.pumpAndSettle();
      expect(sampling(), FilterQuality.low);
      await tester.tapAt(const Offset(300, 230));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(300, 230));
      await tester.pumpAndSettle();
      expect(sampling(), FilterQuality.medium);
      tester.view.physicalSize = const Size(1280, 1040);
      tester.view.devicePixelRatio = 2;
      await tester.pumpAndSettle();
      expect(sampling(), FilterQuality.low);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}
