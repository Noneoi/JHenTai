import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_original_pages.dart';
import 'package:jhentai/src/pages/read/layout/base/reader_viewport.dart';
import 'package:jhentai/src/pages/read/read_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/reader_text_panel.dart';
import 'package:jhentai/src/service/macos_reader_page_files.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

import 'fixtures/pump_io.dart';
import 'fixtures/reader_workflow.dart';

void main() {
  const language = MethodChannel('jhentai/reader_language');
  const original = ['一行目です。', '二行目です。'];
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final fixture = ReaderWorkflowFixture(44, 4);
  final calls = <MethodCall>[];
  final checkedFiles = <String>{};
  final panel = find.byType(ReaderTextPanel);
  late String recognitionStatus;
  late String translationStatus;
  Completer<Map<String, Object>>? pendingTranslation;
  Completer<Map<String, Object>>? pendingSpeech;

  setUp(() async {
    await fixture.install();
    calls.clear();
    checkedFiles.clear();
    recognitionStatus = translationStatus = 'ready';
    pendingTranslation = pendingSpeech = null;
    messenger.setMockMethodCallHandler(macosReaderPageOperations, (call) async {
      if (call.method == 'openForDecode') return null;
      expect(call.method, 'fileStamps');
      final paths = (call.arguments as List).cast<String>();
      for (final path in paths) {
        checkedFiles.add(File(path).uri.pathSegments.last);
      }
      return [
        for (final path in paths)
          if (File(path).existsSync()) [path, path] else null
      ];
    });
    messenger.setMockMethodCallHandler(language, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'recognize':
          expect(File(call.arguments['path'] as String).existsSync(), isTrue);
          return {'status': recognitionStatus, 'language': call.arguments['language'], 'lines': original};
        case 'speak':
          return pendingSpeech?.future ?? Future.value({'status': 'noVoice'});
        case 'translate':
          return pendingTranslation?.future ?? Future.value({'status': translationStatus, 'translation': '第一行。\n第二行。'});
        case 'cancel':
          return {'status': 'cancelled'};
        default:
          fail('Unexpected language operation');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(language, null);
      messenger.setMockMethodCallHandler(macosReaderPageOperations, null);
    });
  });

  Future<ReadPageLogic> open(WidgetTester tester, Size size, ReadDirection direction) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final previous = styleSetting.actualLayout;
    styleSetting.actualLayout = LayoutMode.desktop;
    addTearDown(() => styleSetting.actualLayout = previous);
    readSetting.readDirection.value = direction;
    readSetting.showThumbnails.value = false;
    await tester.pumpWidget(GetMaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      locale: const Locale('en', 'US'),
      translations: LocaleText(),
      home: const Scaffold(),
      getPages: [GetPage(name: '/reader', page: () => const Scaffold(body: ReadPage()))],
    ));
    Get.toNamed<void>('/reader',
        arguments: ReadPageInfo(
          mode: ReadMode.local,
          galleryTitle: 'Synthetic book',
          initialIndex: 0,
          pageCount: fixture.pageCount,
          images: fixture.images,
          readProgressRecordStorageKey: 'page-text-test',
          useSuperResolution: false,
        ));
    await pumpUntil(tester, () => Get.isRegistered<ReadPageLogic>() && Get.find<ReadPageLogic>().state.imageContainerSizes[0] != null);
    await tester.pumpAndSettle();
    return Get.find<ReadPageLogic>();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.pump();
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
  }

  testWidgets('a pointed spread page keeps its original while speaking and translating, and cancels on a page turn', (tester) async {
    try {
      final reader = await open(tester, const Size(800, 640), ReadDirection.right2leftDoubleColumn);
      final second = find.byWidgetPredicate((w) => w is ReaderPageRegion && w.index == 1);
      final gesture = await tester.startGesture(tester.getCenter(second), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await gesture.up();
      await tester.pumpAndSettle();
      await tap(tester, find.text('readerTextTools'.tr));
      await tester.pumpAndSettle();
      expect(find.text('Page 2 · Text'), findsOneWidget);
      expect(calls, isEmpty);
      await tap(tester, find.text('Japanese'));
      await tap(tester, find.text('Recognize text'));
      await pumpUntil(tester, () => reader.pageText?.text != null);
      expect(checkedFiles, {'1.png'});
      expect(calls.single.arguments['language'], 'japanese');

      await tap(tester, find.text(original.last));
      pendingSpeech = Completer();
      await tap(tester, find.text('Read selected lines (1)'));
      await pumpUntil(tester, () => calls.last.method == 'speak');
      expect(calls.last.arguments['text'], original.last);
      final selectedSpeech = calls.last.arguments['id'];
      await tap(tester, find.byTooltip('Stop'));
      expect(calls.last.method, 'cancel');
      expect(calls.last.arguments['id'], selectedSpeech);
      pendingSpeech!.complete({'status': 'ready'});
      await tester.pump();

      pendingSpeech = Completer();
      await tap(tester, find.text('Read whole page aloud'));
      await pumpUntil(tester, () => calls.last.method == 'speak');
      expect(calls.last.arguments['text'], original.join('\n'));
      final wholeSpeech = calls.last.arguments['id'];
      await tap(tester, find.text('readerTextTranslate'.tr));
      await pumpUntil(tester, () => reader.pageText?.translation != null);
      expect(calls.where((c) => c.method == 'cancel').last.arguments['id'], wholeSpeech);
      expect(calls.last.arguments['text'], original.join('\n'));
      pendingSpeech!.complete({'status': 'ready'});
      await tester.pump();
      expect(find.text('第一行。\n第二行。'), findsOneWidget);
      expect(find.text(original.first), findsOneWidget);
      await tap(tester, find.byTooltip('Hide translation'));
      expect(find.text('第一行。\n第二行。'), findsNothing);
      expect(find.text(original.first), findsOneWidget);

      pendingTranslation = Completer();
      final previousCalls = calls.length;
      await tap(tester, find.text('readerTextTranslate'.tr));
      await pumpUntil(tester, () => calls.length > previousCalls && calls.last.method == 'translate');
      final translation = calls.last.arguments['id'];
      reader.jump2ImageIndex(2);
      await pumpUntil(tester, () => reader.pageText == null && panel.evaluate().isEmpty);
      expect(calls.last.method, 'cancel');
      expect(calls.last.arguments['id'], translation);
      pendingTranslation!.complete({'status': 'ready', 'translation': 'Late result'});
      await tester.pump();
      expect(find.text('Late result'), findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !ReaderOriginalPages.isSupported);

  testWidgets('the narrow reader menu preserves the source on language failures and stops speech when hidden', (tester) async {
    try {
      final reader = await open(tester, const Size(350, 480), ReadDirection.top2bottomList);
      reader.toggleMenu();
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('readerTextTools'.tr));
      await tap(tester, find.text('Chinese'));
      recognitionStatus = 'noText';
      await tap(tester, find.text('Recognize text'));
      await pumpUntil(tester, () => find.text('readerTextEmpty'.tr).evaluate().isNotEmpty);
      recognitionStatus = 'ready';
      await tap(tester, find.text('Recognize text'));
      await pumpUntil(tester, () => reader.pageText?.text != null);
      expect(find.text('readerTextTranslate'.tr), findsNothing);
      await tap(tester, find.text('Read whole page aloud'));
      await pumpUntil(tester, () => find.text('readerTextVoice'.tr).evaluate().isNotEmpty);
      expect(reader.pageText!.text!.lines, original);
      await tap(tester, find.text('Japanese'));
      expect(reader.pageText!.text, isNull);
      await tap(tester, find.text('Recognize text'));
      await pumpUntil(tester, () => reader.pageText?.text != null);
      for (final (status, key) in [('oldSystem', 'readerTextOldSystem'), ('missingLanguagePack', 'readerTextPack')]) {
        translationStatus = status;
        await tap(tester, find.text('readerTextTranslate'.tr));
        await pumpUntil(tester, () => find.text(key.tr).evaluate().isNotEmpty);
        expect(reader.pageText!.text!.lines, original);
      }

      pendingSpeech = Completer();
      await tap(tester, find.text('Read whole page aloud'));
      await pumpUntil(tester, () => calls.last.method == 'speak');
      final speech = calls.last.arguments['id'];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(calls.last.arguments['id'], speech);
      expect(calls.last.method, 'cancel');
      expect(panel, findsNothing);
      pendingSpeech!.complete({'status': 'ready'});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(panel, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !ReaderOriginalPages.isSupported);
}
