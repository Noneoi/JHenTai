import 'dart:io';

import 'package:dio/dio.dart' show CancelToken, Options;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_archive.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/service/gallery_download/mac_download_notification_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/widget/eh_archive_dialog.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';
import 'package:jhentai/src/widget/eh_group_name_selector.dart';

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  const otherPlatforms = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.windows});
  const locales = [Locale('en', 'US'), Locale('zh', 'CN'), Locale('zh', 'TW'), Locale('ko', 'KR'), Locale('ru', 'RU'), Locale('pt', 'BR')];

  setUp(() {
    final oldSettings = downloadSetting;
    final oldConfig = localConfigService;
    localConfigService = _MemorySettings();
    downloadSetting = DownloadSetting()
      ..downloadPath = 'download'.obs
      ..singleImageSavePath = 'images'.obs
      ..extraGalleryScanPath = <String>[].obs;
    addTearDown(() {
      Get.reset();
      downloadSetting = oldSettings;
      localConfigService = oldConfig;
    });
  });

  Future<void> openSettings(WidgetTester tester, {Locale locale = const Locale('en', 'US')}) => tester.pumpWidget(
        GetMaterialApp(
            locale: locale,
            supportedLocales: locales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            translations: LocaleText(),
            home: const SettingDownloadPage()),
      );

  for (final locale in locales) {
    testWidgets('wrapped groups, typed names and quota text at large type in a narrow ${locale.toLanguageTag()} dialog', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final long = List.filled(12, 'Collection').join();
      final groups = [long, for (var i = 0; i < 40; i++) 'Shelf $i'];
      ({String group, bool downloadOriginalImage})? result;
      await tester.pumpWidget(GetMaterialApp(
        locale: locale,
        supportedLocales: locales,
        translations: LocaleText(),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Builder(
            builder: (context) => Scaffold(
                    body: TextButton(
                  onPressed: () async => result = await showDialog<({String group, bool downloadOriginalImage})>(
                    context: context,
                    builder: (_) => EHDownloadDialog(
                      title: 'chooseGroup'.tr,
                      candidates: groups,
                      currentGroup: long,
                      preferredGroups: const ['missing', 'Shelf 1', 'Shelf 0'],
                      showDownloadOriginalImageCheckBox: true,
                    ),
                  ),
                  child: const Text('Open'),
                ))),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final chips = find.byType(ChoiceChip);
      expect(tester.widgetList<ChoiceChip>(chips).map((w) => (w.label as Text).data).take(4), ['Shelf 1', 'Shelf 0', long, 'Shelf 2']);
      Finder chip(String name) => find.byKey(ValueKey(name));
      expect(tester.widget<ChoiceChip>(chip(long)).selected, isTrue);
      expect(tester.getTopLeft(chip(long)).dy, greaterThan(tester.getTopLeft(chip('Shelf 1')).dy));
      expect(tester.getSize(chip(long)).width, lessThanOrEqualTo(tester.getSize(find.byType(EHGroupNameSelector)).width));
      final scroll = find.descendant(of: find.byType(EHGroupNameSelector), matching: find.byType(Scrollable)).first;
      expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, greaterThan(0));
      await tester.ensureVisible(chip('Shelf 39'));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(scroll).position.pixels, greaterThan(0));
      Focus.of(tester.element(find.text('Shelf 39'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Shelf 39');
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(find.text('originalImageQuotaHint'.tr), findsOneWidget);
      expect('originalImageQuotaHint'.tr, isNot('originalImageQuotaHint'));
      await tester.enterText(find.byType(TextField), 'New shelf');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(result, (group: 'New shelf', downloadOriginalImage: true));
      expect(tester.takeException(), isNull);
    }, variant: mac);
  }

  testWidgets('archive creation uses the same wrapped group picker and keeps its download actions reachable', (tester) async {
    final old = ehRequest;
    ehRequest = _ArchiveRequest();
    addTearDown(() => ehRequest = old);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 500);
    tester.platformDispatcher.textScaleFactorTestValue = 1.7;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const locale = Locale('ru', 'RU');
    final groups = List.generate(36, (i) => 'Shelf $i');
    ({bool useBot, bool isOriginal, int size, String group})? result;
    await tester.pumpWidget(GetMaterialApp(
      translations: LocaleText(),
      locale: locale,
      supportedLocales: locales,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(
          builder: (context) => Scaffold(
                  body: TextButton(
                onPressed: () async => result = await showDialog(
                  context: context,
                  builder: (_) => EHArchiveDialog(
                      title: 'archive'.tr, gid: 1, token: '0123456789', candidates: groups, archivePageUrl: 'https://example.invalid/archive'),
                ),
                child: const Text('Open'),
              ))),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNWidgets(groups.length));
    final last = find.widgetWithText(ChoiceChip, groups.last);
    await tester.ensureVisible(last);
    await tester.tap(last);
    await tester.pumpAndSettle();
    final button = find.widgetWithText(ElevatedButton, 'resample'.tr);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(result, (useBot: false, isOriginal: false, size: 1024, group: groups.last));
    expect(tester.takeException(), isNull);
  }, variant: mac);

  testWidgets('other platforms retain the horizontal group picker and existing download settings', (tester) async {
    await openSettings(tester);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('defaultGalleryGroup'.tr));
    await tester.tap(find.text('defaultGalleryGroup'.tr));
    await tester.pumpAndSettle();
    expect(find.byType(EHDownloadDialog), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(
        find.descendant(
            of: find.byType(EHGroupNameSelector), matching: find.byWidgetPredicate((w) => w is ListView && w.scrollDirection == Axis.horizontal)),
        findsOneWidget);
    await tester.tap(find.text('cancel'.tr));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('downloadTaskConcurrency'.tr), 120, scrollable: find.byType(Scrollable).first);
    expect(find.text('activeGalleryLimit'.tr, skipOffstage: false), findsNothing);
    expect(find.text('downloadNotifications'.tr, skipOffstage: false), findsNothing);
  }, variant: otherPlatforms);

  testWidgets('download settings accept one or more active galleries and restore original scheduling', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester, locale: const Locale('ru', 'RU'));
    final title = find.text('activeGalleryLimit'.tr);
    Future<void> choose() async {
      await tester.scrollUntilVisible(title, 160, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('activeGalleryLimitHint'.tr), findsOneWidget);
      await tester.tap(title);
      await tester.pumpAndSettle();
    }

    for (final limit in [1, 13]) {
      await choose();
      expect(find.text('numberOfGalleries'.tr), findsOneWidget);
      for (final invalid in ['0', '-1', '1.5']) {
        await tester.enterText(find.byType(TextFormField), invalid);
        await tester.pump();
        expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'OK'.tr)).onPressed, isNull);
      }
      await tester.enterText(find.byType(TextFormField), '$limit');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, 'OK'.tr));
      await tester.pumpAndSettle();
      expect(downloadSetting.activeGalleryLimit.value, limit);
    }
    await choose();
    await tester.enterText(find.byType(TextFormField), '3');
    await tester.tap(find.text('cancel'.tr));
    await tester.pumpAndSettle();
    expect(downloadSetting.activeGalleryLimit.value, 13);
    await choose();
    final original = find.widgetWithText(TextButton, 'originalGalleryScheduling'.tr);
    await tester.ensureVisible(original);
    await tester.tap(original);
    await tester.pumpAndSettle();
    expect(downloadSetting.activeGalleryLimit.value, isNull);
    expect(downloadSetting.downloadTaskConcurrency.value, 6);
  }, variant: mac);

  testWidgets('notification setting requests permission only on opt-in and explains denial, system settings and opt-out', (tester) async {
    const channel = MacDownloadNotificationService.channel;
    final messenger = tester.binding.defaultBinaryMessenger;
    final old = macDownloadNotificationService;
    final service = macDownloadNotificationService = MacDownloadNotificationService();
    var authorization = 'notDetermined';
    var alerts = false;
    var requests = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'requestAuthorization') {
        requests++;
        authorization = 'denied';
      }
      return {'authorization': authorization, 'alertsEnabled': alerts, 'notificationCenterEnabled': false};
    });
    addTearDown(() async {
      await service.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      macDownloadNotificationService = old;
    });
    await service.doInitBean();
    await openSettings(tester);
    final title = find.text('downloadNotifications'.tr);
    await tester.scrollUntilVisible(title, 190, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(SwitchListTile, 'downloadNotifications'.tr);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.text('downloadNotificationsOff'.tr), findsOneWidget);
    expect(requests, 0);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(find.text('downloadNotificationsDenied'.tr), findsOneWidget);
    authorization = 'notDetermined';
    await service.refreshAuthorization();
    await tester.pumpAndSettle();
    expect(find.text('downloadNotificationsUndecided'.tr), findsOneWidget);
    authorization = 'unknown';
    await service.refreshAuthorization();
    await tester.pumpAndSettle();
    expect(find.text('downloadNotificationsUnavailable'.tr), findsOneWidget);
    authorization = 'authorized';
    await service.refreshAuthorization();
    await tester.pumpAndSettle();
    expect(find.text('downloadNotificationsHidden'.tr), findsOneWidget);
    alerts = true;
    await service.refreshAuthorization();
    await tester.pumpAndSettle();
    expect(find.text('downloadNotificationsOn'.tr), findsOneWidget);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(await localConfigService.read(configKey: ConfigEnum.macDownloadNotificationsEnabled), 'false');
    expect(find.text('downloadNotificationsOff'.tr), findsOneWidget);
  }, variant: mac, skip: !Platform.isMacOS);
}

class _MemorySettings extends LocalConfigService {
  final values = <ConfigEnum, String>{};

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => values[configKey];

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    values[configKey] = value;
    return 1;
  }
}

class _ArchiveRequest extends EHRequest {
  @override
  Future<T> get<T>(
          {required String url, Map<String, dynamic>? queryParameters, CancelToken? cancelToken, Options? options, HtmlParser<T>? parser}) async =>
      GalleryArchive(
          originalCost: 'Free',
          originalSize: '2 KB',
          resampleCost: 'Free',
          resampleSize: '1 KB',
          downloadOriginalHint: '',
          downloadResampleHint: '') as T;
}
