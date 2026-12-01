import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/cupertino.dart';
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
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/setting/read/setting_read_page.dart';
import 'package:jhentai/src/pages/setting/read/tap_zone/setting_tap_zone_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:photo_view/src/core/photo_view_core.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = ReaderWorkflowFixture(63, 4);
  setUp(fixture.install);

  Finder frame(int index) => find.descendant(
        of: find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == index),
        matching: find.byType(DecodedReaderImage),
      );

  Future<void> app(WidgetTester tester, {required Size size, EdgeInsets inset = EdgeInsets.zero, Locale locale = const Locale('en', 'US')}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final previous = styleSetting;
    styleSetting = StyleSetting()..layout.value = LayoutMode.tabletV2;
    addTearDown(() => styleSetting = previous);
    readSetting.showThumbnails.value = false;
    await tester.pumpWidget(GetMaterialApp(
      theme: ThemeData.dark(),
      locale: locale,
      translations: LocaleText(),
      home: const Scaffold(body: Text('Library')),
      builder: (context, child) {
        styleSetting.actualLayout = styleSetting.layoutForViewport(MediaQuery.sizeOf(context));
        return Padding(padding: inset, child: child);
      },
      getPages: [
        GetPage(
          name: Routes.read,
          page: () => const ReadPage(),
          binding: BindingsBuilder(() {
            final info = Get.arguments as ReadPageInfo;
            if (info.mode == ReadMode.online) {
              final reader = ReadPageLogic(readPageInfo: info);
              for (final (index, image) in fixture.images.indexed) {
                reader.state.images[index] = GalleryImage(url: image.url, originalImageUrl: image.url);
                reader.state.thumbnails[index] = GalleryThumbnail(href: image.url, isLarge: true, thumbUrl: image.url);
              }
              Get.put<ReadPageLogic>(reader);
            }
          }),
        ),
      ],
    ));
  }

  Future<ReadPageLogic> open(WidgetTester tester, ReadMode mode, {int initial = 0}) async {
    final download = mode == ReadMode.downloaded ? galleryDownloadService.galleryDownloadInfos[fixture.gid] : null;
    if (download != null) {
      await pumpOperation(tester, download.prepareForReader());
    }
    Get.toNamed<void>(Routes.read,
        arguments: ReadPageInfo(
          mode: mode,
          downloadGallery: download,
          gid: mode == ReadMode.local ? null : fixture.gid,
          token: mode == ReadMode.local ? null : '0123456789',
          galleryTitle: 'Reader fixture',
          initialIndex: initial,
          pageCount: fixture.pageCount,
          images: fixture.images,
          readProgressRecordStorageKey: '${fixture.gid}',
          useSuperResolution: false,
        ));
    await pumpUntil(tester, () => frame(initial).hitTestable().evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    return Get.find<ReadPageLogic>();
  }

  final items = find.byType(PopupMenuItem<String>);
  Finder item(String value) => find.byWidgetPredicate((w) => w is PopupMenuItem<String> && w.value == value);
  Future<void> secondary(WidgetTester tester, Offset point) async {
    await tester.tapAt(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
  }

  testWidgets('tablet pointer menus stay by the selected original and preserve each source’s actions', (tester) async {
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    MethodCall? shared;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(share, (call) async {
      shared = call;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(share, null));
    final previousUser = userSetting;
    userSetting = UserSetting();
    addTearDown(() => userSetting = previousUser);
    try {
      const size = Size(820, 580);
      await app(tester, size: size, inset: const EdgeInsets.fromLTRB(48, 32, 20, 16));
      readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
      for (final mode in [ReadMode.downloaded, ReadMode.archive, ReadMode.online, ReadMode.local]) {
        final reader = await open(tester, mode);
        await pumpUntil(tester, () => frame(1).hitTestable().evaluate().isNotEmpty);
        final left = tester.getRect(frame(1)).topLeft + const Offset(24, 20);
        final right = tester.getRect(frame(0)).bottomRight - const Offset(2, 2);
        final overlay = tester.getRect(find.byType(Overlay).first);
        Rect menu() =>
            tester.getRect(find.ancestor(of: items.first, matching: find.byWidgetPredicate((w) => w is Material && w.type == MaterialType.card)).first);
        await secondary(tester, left);
        expect(find.byType(CupertinoActionSheet), findsNothing);
        expect(menu().left, closeTo(left.dx, 0.01));
        expect(menu().top, closeTo(left.dy.clamp(overlay.top + 8, overlay.bottom - 8 - menu().height), 0.01));
        expect(tester.widgetList<PopupMenuItem<String>>(items).map((w) => w.value).toSet(), {
          'pageText',
          if (mode != ReadMode.local) ...{'share', 'copyImage', 'save', 'saveImageAs', 'open_read_setting'},
          if (mode == ReadMode.online || mode == ReadMode.downloaded) 'copy_eh_page_url',
          if (mode == ReadMode.online) 'reload',
          if (mode == ReadMode.downloaded) 'redownload',
        });
        if (mode == ReadMode.downloaded) {
          await tester.tap(item('share'));
          await pumpUntil(tester, () => shared != null);
          expect(shared!.method, 'shareFiles');
          expect((shared!.arguments['paths'] as List).single, endsWith('/1.png'));
        } else {
          await tester.tap(item('pageText'));
          await tester.pumpAndSettle();
          expect(reader.pageText?.index, 1);
          await tester.tap(find.byIcon(Icons.close).hitTestable().last);
        }
        await tester.pumpAndSettle();
        if (mode == ReadMode.online) {
          userSetting.ipbMemberId.value = 42;
        }
        await tester.longPressAt(right);
        await tester.pumpAndSettle();
        expect(menu().right, closeTo(right.dx.clamp(overlay.left + 8 + menu().width, overlay.right - 8), 0.01));
        expect(menu().bottom, lessThanOrEqualTo(overlay.bottom - 8));
        if (mode == ReadMode.online) {
          expect(item('save_original'), findsOneWidget);
          expect(item('saveOriginalImageAs'), findsOneWidget);
          userSetting.ipbMemberId.value = null;
        }
        await tester.ensureVisible(item('pageText'));
        await tester.tap(item('pageText'));
        await tester.pumpAndSettle();
        expect(reader.pageText?.index, 0);
        await tester.tap(find.byIcon(Icons.close).hitTestable().last);
        await tester.pumpAndSettle();

        if (mode == ReadMode.archive) {
          final semantics = tester.semantics.find(find.descendant(
            of: find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == 1),
            matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.onLongPress != null),
          ));
          semantics.owner!.performAction(semantics.id, SemanticsAction.longPress);
          await tester.pumpAndSettle();
          expect(find.byType(CupertinoActionSheet), findsOneWidget);
          Get.back<void>();
          await tester.pumpAndSettle();
          tester.view.physicalSize = const Size(599, 580);
          await pumpUntil(tester, () => frame(0).hitTestable().evaluate().isNotEmpty && !tester.binding.hasScheduledFrame);
          await secondary(tester, tester.getCenter(frame(0)));
          expect(find.byType(CupertinoActionSheet), findsOneWidget);
          Get.back<void>();
          await tester.pumpAndSettle();
          tester.view.physicalSize = size;
          await pumpUntil(tester, () => frame(0).hitTestable().evaluate().isNotEmpty && !tester.binding.hasScheduledFrame);
        }
        Get.back<void>();
        await tester.pumpAndSettle();
        expect(find.text('Library'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('Back is opt-in through the reader zone picker and only a fresh tap exits with progress', (tester) async {
    try {
      await app(tester, size: const Size(640, 520), locale: const Locale('ru', 'RU'));
      readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
      const legacy = [4, 3, 5, 4, 3, 5, 4, 3, 5];
      expect(TapZoneConfig.fromJson({'actions': legacy}), TapZoneConfig.classic());
      expect(TapZoneConfig.vertical().toJson()['actions'], [1, 1, 1, 3, 3, 3, 2, 2, 2]);
      expect(TapZoneAction.back.index, 6);
      expect(LocaleText().keys.values.map((l) => l[TapZoneAction.back.i18nKey]), unorderedEquals(['Back', '返回', '返回', 'Voltar', '뒤로', 'Назад']));
      final reader = await open(tester, ReadMode.downloaded, initial: 2);
      const point = Offset(96, 88);
      Future<void> chooseSetting(String key) async {
        final label = find.text(key.tr).hitTestable();
        await tester.scrollUntilVisible(label, 140, scrollable: find.descendant(of: find.byType(SettingReadPage), matching: find.byType(Scrollable)).first);
        await tester.pumpAndSettle();
        await tester.tap(label);
        await tester.pumpAndSettle();
      }

      Future<void> configure(TapZoneAction desired, {bool enableHold = false}) async {
        await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('readSetting'.tr).hitTestable().first);
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byType(SettingReadPage)).width, 360);
        if (enableHold) {
          await chooseSetting('holdToZoom');
          expect(readSetting.holdToZoom.value, isTrue);
        }
        await chooseSetting('tapZoneStyle');
        final cell = find.descendant(of: find.byType(SettingTapZonePage), matching: find.text(readSetting.tapZoneConfig.actions.first.i18nKey.tr)).first;
        await tester.ensureVisible(cell);
        await tester.tap(cell);
        await tester.pumpAndSettle();
        final option = find.widgetWithText(SimpleDialogOption, desired.i18nKey.tr);
        await tester.ensureVisible(option);
        await tester.tap(option);
        await tester.pumpAndSettle();
        final saved = ReadSetting()..applyBeanConfig(readSetting.toConfigString());
        expect(saved.tapZoneConfig.toJson()['actions'], [desired.index, ...legacy.skip(1)]);
        await tester.tapAt(const Offset(12, 250));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(320, 260), kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
      }

      await configure(TapZoneAction.back, enableHold: true);
      final photo = tester.element(frame(2)).findAncestorStateOfType<PhotoViewCoreState>()!;
      final held = await tester.startGesture(point, kind: PointerDeviceKind.mouse);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
      expect(photo.scale, 2);
      reader.state.focusNode.unfocus();
      await tester.pump();
      expect(photo.scale, 1);
      reader.state.focusNode.requestFocus();
      await held.up();
      await tester.pumpAndSettle();
      expect(find.byType(ReadPage), findsOneWidget);
      final pending = await tester.startGesture(point, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 100));
      reader.state.focusNode.unfocus();
      await tester.pump();
      reader.state.focusNode.requestFocus();
      await tester.pump();
      await pending.up();
      await tester.pumpAndSettle();
      expect(find.byType(ReadPage), findsOneWidget, reason: 'A short release after an interrupted hold must not become Back');
      await secondary(tester, point);
      expect(item('redownload'), findsOneWidget);
      await tester.ensureVisible(item('open_read_setting'));
      await tester.tap(item('open_read_setting'));
      await tester.pumpAndSettle();
      await chooseSetting('holdToZoom');
      expect(readSetting.holdToZoom.value, isFalse);
      await tester.tapAt(const Offset(12, 250));
      await tester.pumpAndSettle();
      final press = await tester.startGesture(point, kind: PointerDeviceKind.mouse);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(item('share'), findsOneWidget);
      Get.back<void>();
      await tester.pumpAndSettle();
      await press.up();
      await tester.longPressAt(const Offset(4, 88), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byType(ReadPage), findsOneWidget);
      if (items.evaluate().isNotEmpty) {
        Get.back<void>();
        await tester.pumpAndSettle();
      }
      await configure(TapZoneAction.flipLeft);
      await tester.tapAt(point, kind: PointerDeviceKind.mouse);
      await pumpUntil(tester, () => reader.state.readPageInfo.currentImageIndex == 1 && !reader.state.isScrolling);
      await tester.pumpAndSettle();
      await configure(TapZoneAction.back);
      await tester.tapAt(point, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byType(ReadPage), findsNothing);
      expect(find.text('Library'), findsOneWidget);
      expect(await pumpOperation(tester, ReadProgressService().getReadProgress(fixture.gid)), 1);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}
