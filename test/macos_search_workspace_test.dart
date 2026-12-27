import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart' show Headers;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/eh_raw_tag.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_count.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_resume_position.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/home_page.dart' show right;
import 'package:jhentai/src/pages/search/desktop/desktop_search_page.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/publish_order_pages.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _GalleryRequests requests;
  late _ImagePicker imagePicker;

  setUp(() {
    final previousRequest = ehRequest;
    final previousConfig = localConfigService;
    final previousRules = localBlockRuleService;
    final previousHistory = searchHistoryService;
    final previousSaved = quickSearchService;
    final previousReadProgress = readProgressService;
    final previousLog = log;
    final oldLayout = styleSetting.actualLayout;
    final noImages = advancedSetting.inNoImageMode.value;
    requests = _GalleryRequests();
    imagePicker = _ImagePicker();
    FilePicker.platform = imagePicker;
    ehRequest = requests;
    localConfigService = _MemoryConfig();
    localBlockRuleService = _NoBlockRules();
    searchHistoryService = SearchHistoryService();
    quickSearchService = Get.put(QuickSearchService(), permanent: true);
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    log = _QuietLog();
    styleSetting.actualLayout = LayoutMode.desktop;
    advancedSetting.inNoImageMode.value = true;
    addTearDown(() {
      FToast().context = null;
      Get.reset();
      ehRequest = previousRequest;
      localConfigService = previousConfig;
      localBlockRuleService = previousRules;
      searchHistoryService = previousHistory;
      quickSearchService = previousSaved;
      readProgressService = previousReadProgress;
      log = previousLog;
      styleSetting.actualLayout = oldLayout;
      advancedSetting.inNoImageMode.value = noImages;
    });
  });

  for (final mode in [ListMode.listWithTags, ListMode.waterfallFlowBig]) {
    testWidgets('a desktop ${mode.name} search card reports each queue result and accepts a retry', (tester) async {
      final previousService = galleryDownloadService;
      final previousMode = styleSetting.listMode.value;
      final queue = _ControlledGalleryQueue();
      galleryDownloadService = queue;
      styleSetting.listMode.value = mode;
      addTearDown(() {
        galleryDownloadService = previousService;
        styleSetting.listMode.value = previousMode;
      });

      await _pumpWorkspace(tester, width: 960);
      await tester.enterText(_control('input'), 'atlas');
      await _tap(tester, 'submit');
      final button = find.byKey(const ValueKey('macos-search-download-1'), skipOffstage: false).hitTestable();
      expect(button, findsOneWidget);
      final bounds = tester.getRect(button);
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(960));

      queue.response = Completer<GalleryEnqueueResult>();
      await tester.tap(button);
      await tester.pump();
      expect(tester.widget<IconButton>(button).tooltip, contains('addingToDownloads'.tr));
      queue.response.complete(GalleryEnqueueResult.cancelled);
      await _renderFrames(tester);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<IconButton>(button).tooltip, contains('downloadToDefaultGroup'.tr));
      for (final (result, message) in [
        (GalleryEnqueueResult.failed, 'addToDownloadsFailed'),
        (GalleryEnqueueResult.queued, 'addedToDownloads'),
        (GalleryEnqueueResult.alreadyExists, 'alreadyInDownloads'),
      ]) {
        final previousCalls = queue.requests.length;
        queue.response = Completer<GalleryEnqueueResult>();
        await tester.tap(button);
        await tester.pump();
        await tester.tap(button);
        expect(queue.requests.length, previousCalls + 1);
        expect(queue.requests.last.gid, 1);
        queue.response.complete(result);
        await _renderFrames(tester);
        final feedback = find.descendant(of: find.byType(SnackBar), matching: find.textContaining(message.tr));
        expect(feedback, findsOneWidget);
        expect(tester.widget<Text>(feedback).data, contains('atlas 1'));
        await tester.pump(const Duration(seconds: 5));
        await _renderFrames(tester);
      }
      expect(requests.pages, hasLength(1));
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets('all seven search card modes distinguish regular and archive tasks and their completion', (tester) async {
    final downloads = galleryDownloadService;
    final archives = archiveDownloadService;
    final oldMode = styleSetting.listMode.value;
    final ordinary = _BadgeDownload();
    final archive = _BadgeArchive();
    addTearDown(() {
      downloads.galleryDownloadInfos.remove(1);
      archives.archiveDownloadInfos.remove(1);
      styleSetting.listMode.value = oldMode;
    });
    requests.favorite = true;
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    final card = find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.gid == 1 || w is EHGalleryWaterFlowCard && w.gallery.gid == 1, skipOffstage: false);
    Finder badge(String key) => find.descendant(of: card, matching: find.byTooltip(key.tr, skipOffstage: false), skipOffstage: false);
    void regularChanged() => downloads.update(['${downloads.galleryDownloadSuccessId}::1']);
    void archiveChanged() => archives.update(['${ArchiveDownloadService.archiveStatusId}::1']);

    for (final mode in ListMode.values) {
      styleSetting.listMode.value = mode;
      await _renderFrames(tester);
      // The sliver inserts its children during layout; start and finish their entry fades.
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 550));
      final before = tester.widget(card);
      downloads.galleryDownloadInfos[1] = ordinary;
      downloads.update([downloads.galleryCountChangedId]);
      await tester.pump();
      expect(tester.widget(card), same(before));
      expect(badge('galleryDownloadIncomplete'), findsOneWidget);
      expect(badge('galleryArchiveComplete'), findsNothing);
      for (final unfinished in [DownloadStatus.downloading, DownloadStatus.downloadFailed]) {
        ordinary.downloadProgress.downloadStatus = unfinished;
        regularChanged();
        await tester.pump();
        expect(badge('galleryDownloadComplete'), findsNothing);
        expect(badge('galleryDownloadIncomplete'), findsOneWidget);
      }
      archives.archiveDownloadInfos[1] = archive;
      archives.update([archives.galleryCountChangedId]);
      await tester.pump();
      for (final unfinished in [ArchiveStatus.paused, ArchiveStatus.downloaded, ArchiveStatus.unpacking]) {
        archive.archiveStatus = unfinished;
        archiveChanged();
        await tester.pump();
        expect(badge('galleryArchiveIncomplete'), findsOneWidget);
        expect(badge('galleryArchiveComplete'), findsNothing);
      }
      ordinary.downloadProgress.downloadStatus = DownloadStatus.downloaded;
      archive.archiveStatus = ArchiveStatus.completed;
      regularChanged();
      archiveChanged();
      await tester.pump();
      expect(badge('galleryDownloadComplete'), findsOneWidget);
      expect(badge('galleryArchiveComplete'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('galleryDownloadComplete'.tr), skipOffstage: false), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('galleryArchiveComplete'.tr), skipOffstage: false), findsWidgets);
      expect(find.descendant(of: card, matching: find.byIcon(Icons.download_done, skipOffstage: false), skipOffstage: false), findsOneWidget);
      expect(find.descendant(of: card, matching: find.byIcon(Icons.archive, skipOffstage: false), skipOffstage: false), findsOneWidget);
      if (mode == ListMode.listWithTags) {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(badge('galleryArchiveComplete')));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 200));
        final tooltipText = find.text('galleryArchiveComplete'.tr, findRichText: true, skipOffstage: false);
        expect(tooltipText, findsOneWidget);
        expect(tester.getRect(_control('results')).contains(tester.getCenter(tooltipText)), isTrue);
        await mouse.removePointer();
        await tester.pump(const Duration(seconds: 1));
      }
      if (mode != ListMode.waterfallFlowSmall) {
        expect(find.descendant(of: card, matching: find.byIcon(Icons.favorite, skipOffstage: false), skipOffstage: false), findsOneWidget);
      }
      downloads.galleryDownloadInfos.remove(1);
      downloads.update([downloads.galleryCountChangedId]);
      await tester.pump();
      expect(badge('galleryDownloadComplete'), findsNothing);
      expect(badge('galleryArchiveComplete'), findsOneWidget);
      archives.archiveDownloadInfos.remove(1);
      archives.update([archives.galleryCountChangedId]);
      await tester.pump();
      expect(badge('galleryArchiveComplete'), findsNothing);
      ordinary.downloadProgress.downloadStatus = DownloadStatus.paused;
    }
    expect(requests.keywords, ['atlas']);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final (layout, width, mode, platform) in [
    (LayoutMode.mobileV2, 320.0, ListMode.listWithTags, TargetPlatform.macOS),
    (LayoutMode.mobileV2, 320.0, ListMode.waterfallFlowBig, TargetPlatform.macOS),
    (LayoutMode.tabletV2, 800.0, ListMode.waterfallFlowBig, TargetPlatform.macOS),
    (LayoutMode.mobileV2, 320.0, ListMode.listWithTags, TargetPlatform.android),
  ]) {
    testWidgets('the ${layout.name} ${mode.name} gallery search on ${platform.name} at ${width.toInt()}px', (tester) async {
      final oldMode = styleSetting.listMode.value;
      final oldService = galleryDownloadService;
      final queue = _ControlledGalleryQueue();
      galleryDownloadService = queue;
      styleSetting.actualLayout = layout;
      styleSetting.listMode.value = mode;
      addTearDown(() {
        galleryDownloadService = oldService;
        styleSetting.listMode.value = oldMode;
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 720);
      addTearDown(tester.view.reset);
      if (platform != TargetPlatform.macOS) {
        queue.galleryDownloadInfos[1] = _BadgeDownload();
      }
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: LocaleText(),
        home: Builder(builder: (_) => Routes.pages.firstWhere((page) => page.name == Routes.mobileV2Search).page()),
      ));
      await _renderFrames(tester);
      await tester.enterText(find.byType(TextField).first, 'ink');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await _renderFrames(tester);
      expect(requests.keywords, ['ink']);
      final button = find.byKey(const ValueKey('macos-search-download-1'), skipOffstage: false);
      if (platform == TargetPlatform.macOS) {
        expect(button.hitTestable(), findsOneWidget);
        queue.response = Completer<GalleryEnqueueResult>();
        await tester.tap(button);
        await tester.pump();
        await tester.tap(button);
        expect(queue.requests.map((g) => g.gid), [1]);
        queue.response.complete(GalleryEnqueueResult.queued);
        await _renderFrames(tester);
        expect(find.textContaining('addedToDownloads'.tr), findsOneWidget);
      } else {
        expect(button, findsNothing);
        expect(find.byIcon(Icons.downloading, skipOffstage: false), findsOneWidget);
        expect(find.byTooltip('galleryDownloadIncomplete'.tr), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  test('a saved search owns its keywords and tags after the caller edits the original', () async {
    final config = SearchConfig(keyword: 'ink', tags: [const TagData(namespace: 'artist', key: 'river')], pageAtLeast: 20);
    final expected = config.toQueryParameters();
    await quickSearchService.addQuickSearch('Ink study', config);
    config.keyword = 'new draft';
    config.tags!.clear();
    expect(quickSearchService.quickSearchConfigs['Ink study']!.toQueryParameters(), expected);
    final persisted = await localConfigService.read(configKey: ConfigEnum.quickSearch);
    final reopened = QuickSearchService()..applyBeanConfig(persisted!);
    expect(reopened.quickSearchConfigs['Ink study']!.toQueryParameters(), expected);
  });

  testWidgets('editing above scrolled results keeps the page and paginates the submitted query', (tester) async {
    requests.hasNextPage = true;
    await localConfigService.write(configKey: ConfigEnum.searchHistory, value: jsonEncode(['watercolor']));
    await searchHistoryService.refreshBean();
    await _pumpWorkspace(tester);
    expect(_control('close-tab-0'), findsNothing);
    expect(requests.pages, isEmpty);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    expect(requests.keywords, ['atlas']);
    expect(_visibleCardTitles(tester), contains('atlas 1'));
    expect(find.byWidgetPredicate((w) => w is Text && w.data?.replaceAll('\u200B', '') == 'atlas'), findsOneWidget);
    expect(find.descendant(of: _control('count'), matching: find.text('accurateCountTemplate'.trArgs(['64'])), matchRoot: true), findsOneWidget);

    final select = find.byKey(const ValueKey('gallery-download-select'));
    for (final control in [_control('count'), _control('publish-order')]) {
      expect(tester.getCenter(control).dy, closeTo(tester.getCenter(select).dy, 1));
    }
    final results = find.descendant(of: _control('results'), matching: find.byType(CustomScrollView));
    final controller = tester.widget<CustomScrollView>(results).controller!;
    await tester.drag(results, const Offset(0, -280));
    await _renderFrames(tester);
    final position = controller.position;
    final offset = position.pixels;
    expect(offset, greaterThan(0));

    await _tap(tester, 'input');
    await _tap(tester, 'history-watercolor');
    expect(_input(tester).controller!.text, 'watercolor');
    await _tap(tester, 'append-atlas');
    expect(_input(tester).controller!.text.trim(), 'watercolor atlas');
    expect(_input(tester).focusNode!.hasFocus, isTrue);
    expect(_control('panel'), findsOneWidget);
    expect(tester.getRect(_control('panel')).bottom, lessThan(tester.getRect(results).bottom));
    expect(_visibleCardTitles(tester), isNotEmpty);
    expect(controller.position, same(position));
    expect(position.pixels, closeTo(offset, 0.01));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _renderFrames(tester);
    expect(_control('panel'), findsNothing);
    expect(_input(tester).controller!.text.trim(), 'watercolor atlas');
    expect(controller.position, same(position));
    expect(position.pixels, closeTo(offset, 0.01));
    expect(requests.keywords, ['atlas']);
    expect(searchHistoryService.histories.first.rawKeyword, 'atlas');
    await _tap(tester, 'input');
    await tester.tapAt(const Offset(940, 12)); // Empty space at the end of the desktop tab bar.
    await _renderFrames(tester);
    expect(_control('panel'), findsNothing);
    expect(_input(tester).controller!.text.trim(), 'watercolor atlas');

    controller.jumpTo(position.maxScrollExtent);
    await _renderFrames(tester);
    expect(requests.keywords, ['atlas', 'atlas']);
    expect(requests.pages.last.nextGid, '32');

    await _tap(tester, 'input');
    const composing = TextEditingValue(text: '水cai', selection: TextSelection.collapsed(offset: 4), composing: TextRange(start: 1, end: 4));
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(_input(tester).controller!.value, composing);
    expect(requests.pages, hasLength(2));
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: '水彩', selection: TextSelection.collapsed(offset: 2)));
    await tester.testTextInput.receiveAction(_input(tester).textInputAction ?? TextInputAction.done);
    await _renderFrames(tester);
    expect(requests.keywords, ['atlas', 'atlas', '水彩']);
    expect(_visibleCardTitles(tester), contains('水彩 1'));
    expect(_control('panel'), findsNothing);
  }, variant: macOS);

  testWidgets('a narrow dark toolbar can clear text, remove one condition and open the full filter', (tester) async {
    final original = SearchConfig(
      keyword: 'atlas',
      tags: [const TagData(namespace: 'artist', key: 'river')],
      language: 'chinese',
      pageAtLeast: 20,
      pageAtMost: 80,
    );
    await _seedQuickSearch({'River archive': original});
    await _pumpWorkspace(tester, width: 530, brightness: Brightness.dark);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-River archive');
    expect(requests.pages.single.query!.toQueryParameters(), original.toQueryParameters());
    expect(find.descendant(of: _control('filter'), matching: find.textContaining('4')), findsOneWidget);
    await _tap(tester, 'clear');
    expect(_input(tester).controller!.text, isEmpty);
    expect(_control('clear'), findsNothing);
    expect(_control('remove-tag-0'), findsOneWidget);
    expect(requests.pages, hasLength(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _tap(tester, 'filter-overflow');
    expect(find.byType(EHSearchConfigDialog), findsOneWidget);
    expect(tester.widget<EHSearchConfigDialog>(find.byType(EHSearchConfigDialog)).searchConfig!.pageAtMost, 80);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await _tap(tester, 'remove-tag-0');
    expect(requests.pages, hasLength(2));
    expect(requests.pages.last.query!.toQueryParameters(), original.copyWith(tags: []).toQueryParameters());
    expect(quickSearchService.quickSearchConfigs['River archive']!.tags, original.tags);
    expect(find.descendant(of: _control('filter'), matching: find.textContaining('3')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('saving a draft and reopening it reuses a clean tab and preserves an edited one', (tester) async {
    final original = SearchConfig(keyword: 'atlas', tags: [const TagData(namespace: 'artist', key: 'river')], pageAtLeast: 20);
    await _seedQuickSearch({'Original': original});
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Original');
    await tester.enterText(_control('input'), 'ink');
    await _save(tester, 'Original');
    expect(find.text('sameNameExists'.tr), findsOneWidget);
    expect(quickSearchService.quickSearchConfigs.keys, ['Original']);
    await tester.pump(const Duration(seconds: 3));
    await _save(tester, 'Ink study');
    expect(find.text('saveSuccess'.tr), findsOneWidget);
    final saved = quickSearchService.quickSearchConfigs['Ink study']!;
    expect(saved.toQueryParameters(), original.copyWith(keyword: 'ink').toQueryParameters());
    expect(requests.pages, hasLength(1));
    await tester.pump(const Duration(seconds: 3));
    await _save(tester, 'Another name');
    expect(find.text('${'sameConfigExists'.tr}: Ink study'), findsOneWidget);
    expect(quickSearchService.quickSearchConfigs.keys, ['Original', 'Ink study']);
    await tester.pump(const Duration(seconds: 3));

    final tabs = Get.find<DesktopSearchPageLogic>();
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Ink study');
    final cleanTab = tabs.currentTabLogic;
    expect(cleanTab.state.searchConfig.toQueryParameters(), saved.toQueryParameters());
    expect(find.text('Ink study'), findsOneWidget);
    expect(_control('count'), findsOneWidget);
    final openCount = tabs.state.tabs.length;
    final pageCount = requests.pages.length;
    await _tap(tester, 'add-tab');
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Ink study');
    expect(tabs.currentTabLogic, same(cleanTab));
    expect(tabs.state.tabs.length, openCount + 1);
    expect(requests.pages, hasLength(pageCount));

    await tester.enterText(_control('input'), 'unfinished draft');
    await _tap(tester, 'saved-Ink study');
    expect(tabs.currentTabLogic, isNot(same(cleanTab)));
    expect(tabs.state.tabs.length, openCount + 2);
    expect(requests.pages, hasLength(pageCount + 1));
    expect(cleanTab.state.searchConfig.keyword, 'ink');
    expect(cleanTab.draftController.text, 'unfinished draft');
    expect(tabs.currentTabLogic.state.searchConfig.toQueryParameters(), saved.toQueryParameters());
    await _tap(tester, 'remove-tag-0');
    expect(saved.tags, original.tags);
    expect(cleanTab.state.searchConfig.tags, original.tags);
    await tester.tap(find.text('Ink study'));
    await _renderFrames(tester);
    expect(tabs.currentTabLogic, same(cleanTab));
    expect(_input(tester).controller!.text, 'unfinished draft');
    expect(_control('panel'), findsNothing);
  }, variant: macOS);

  testWidgets('quick search edits reject stale entries and duplicate names and require confirmation to delete', (tester) async {
    await _seedQuickSearch({'Atlas': SearchConfig(keyword: 'maps'), 'Notes': SearchConfig(keyword: 'journal')});
    await tester.pumpWidget(GetMaterialApp(locale: const Locale('en', 'US'), translations: LocaleText(), home: const QuickSearchPage()));
    await _renderFrames(tester);
    initToast(tester.element(find.byType(Scaffold)));

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await _renderFrames(tester);
    }

    Future<void> feedback(String key) async {
      expect(find.text(key.tr), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await _renderFrames(tester);
    }

    final edit = find.descendant(of: find.widgetWithText(ListTile, 'Atlas'), matching: find.byTooltip('edit'.tr));
    final confirm = find.byTooltip('OK'.tr);
    final before = await localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch);
    await tap(edit);
    await tap(find.byTooltip('cancel'.tr));
    await tap(edit);
    await tap(confirm);
    await feedback('updateSuccess');
    await tap(edit);
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == 'quickSearchName'.tr), 'Notes');
    await tap(confirm);
    await feedback('sameNameExists');
    expect(await localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch), before);

    await tap(edit);
    await _seedQuickSearch({'Atlas': SearchConfig(keyword: 'replacement')});
    await tap(confirm);
    await feedback('failed');
    expect(quickSearchService.quickSearchEntries.single.config.keyword, 'replacement');

    await tap(edit);
    await tap(find.byTooltip('delete'.tr));
    await tap(find.widgetWithText(TextButton, 'cancel'.tr));
    expect(quickSearchService.quickSearchEntries, hasLength(1));
    await tap(find.byTooltip('delete'.tr));
    await tap(find.widgetWithText(TextButton, 'OK'.tr));
    expect(quickSearchService.quickSearchEntries, isEmpty);
    expect(find.text('updateSuccess'.tr), findsNothing);
  }, variant: macOS);

  testWidgets('tag completion, pasted URLs and the existing search tools are reachable', (tester) async {
    final routes = <RouteSettings>[];
    await _seedQuickSearch({'Sketches': SearchConfig(keyword: 'sketch', language: 'chinese')});
    await _pumpWorkspace(tester, width: 1200, routes: routes);
    await tester.enterText(_control('input'), 'riv');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await _tap(tester, 'tag-artist:river');
    expect(_input(tester).controller!.text.trim(), r'artist:"river$"');
    expect(requests.pages, isEmpty);
    for (final url in {
      'https://e-hentai.org/g/123/0123456789/': Routes.details,
      'https://e-hentai.org/s/0123456789/123-4': Routes.imagePage,
    }.entries) {
      await tester.enterText(_control('input'), url.key);
      await _tap(tester, 'open-url');
      expect(routes.last.name, url.value);
      expect(routes.last.arguments, isNotNull);
      expect(requests.pages, isEmpty);
    }

    await _tap(tester, 'input');
    await _tap(tester, 'saved-Sketches');
    await _tap(tester, 'more');
    await _tap(tester, 'date');
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text(MaterialLocalizations.of(tester.element(find.byType(DatePickerDialog))).okButtonLabel));
    await tester.pumpAndSettle();
    expect(requests.pages.last.seek, isNotNull);
    await _tap(tester, 'more');
    await _tap(tester, 'image');
    expect(imagePicker.types, [FileType.image]);
    expect(requests.pages, hasLength(2));
    expect(_control('remove-language'), findsOneWidget);
    expect(_input(tester).controller!.text, 'sketch');
    imagePicker.file = PlatformFile(name: 'sample.png', size: 1, path: '/fixture/sample.png');
    await _tap(tester, 'more');
    await _tap(tester, 'image');
    const redirected = 'https://example.invalid/image-results';
    requests.lookup.complete(redirected);
    await _renderFrames(tester);
    expect(requests.pages.last.url, redirected);
    expect(_control('publish-order'), findsNothing);
    expect(_control('remove-language'), findsNothing);
    expect(_input(tester).controller!.text, isEmpty);
    await _tap(tester, 'more');
    expect(tester.widget<PopupMenuItem>(_control('save')).enabled, isFalse);
    await _tap(tester, 'manage');
    expect(routes.last.name, Routes.quickSearch);
    expect(find.byType(QuickSearchPage), findsOneWidget);
  }, variant: macOS);

  testWidgets('the publish menu traverses filtered HTML results from Last to the newest page and back', (tester) async {
    final config = SearchConfig.nonHOnly(keyword: 'atlas', minimumRating: 4);
    await _seedQuickSearch({'Atlas': config});
    requests.html = _datedPage;
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Atlas');
    expect(requests.pages, hasLength(1));
    expect(_visibleCardTitles(tester), contains('Study 33'));
    await _selectOrder(tester, 'newest');
    expect(requests.pages, hasLength(1));

    await _selectOrder(tester, 'oldest');
    expect(requests.cursors, [(null, null), (null, null), ('42-17', null)]);
    expect(_visibleCardTitles(tester), contains('Study 1'));
    final state = Get.find<DesktopSearchPageLogic>().currentTabLogic.state;
    expect(state.totalCount?.count, '33');
    expect(state.galleries.map((g) => g.title), List.generate(11, (i) => 'Study ${i + 1}'));
    await _scrollToEnd(tester);
    expect(requests.cursors.last, ('215-6', null));
    expect(state.galleries[10].publishTime, state.galleries[11].publishTime);
    await _scrollToEnd(tester);
    expect(requests.cursors.last, ('997-4', null));
    expect(state.galleries.map((g) => g.title), List.generate(33, (i) => 'Study ${i + 1}'));
    await _scrollToEnd(tester);
    expect(_visibleCardTitles(tester), contains('Study 33'));
    expect(state.loadingState, LoadingState.noMore);
    expect(requests.pages, hasLength(5));

    await _selectOrder(tester, 'newest');
    expect(_visibleCardTitles(tester), contains('Study 33'));
    expect(requests.cursors.last, (null, null));
    await _scrollToEnd(tester);
    expect(requests.cursors.last, (null, '706-9'));
    expect(state.galleries.map((g) => g.title), List.generate(22, (i) => 'Study ${33 - i}'));
    expect(requests.pages, hasLength(7));
    expect(requests.pages.map((p) => p.query!.toQueryParameters()), everyElement({'f_search': 'atlas', 'f_cats': 767, 'f_srdd': 4}));
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('retrying a date jump in oldest order keeps the date and both server directions', (tester) async {
    var failSeek = true;
    requests.html = (page) {
      if (page.seek != null && failSeek) {
        failSeek = false;
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'Date temporarily unavailable');
      }
      return _datedPage(page);
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await _selectOrder(tester, 'oldest');
    final chosen = await _chooseDate(tester);
    expect(requests.pages, hasLength(4));
    expect(requests.pages.last.seek, chosen);
    expect(requests.cursors.last, ('42-17', null));
    final tab = Get.find<DesktopSearchPageLogic>().currentTabLogic;
    expect(tab.state.loadingState, LoadingState.error);
    final failed = requests.pages.last;
    await tester.tap(find.byIcon(Icons.refresh));
    await _renderFrames(tester);
    final retry = requests.pages.last;
    expect((retry.seek, retry.prevGid, retry.nextGid), (failed.seek, failed.prevGid, failed.nextGid));
    expect(retry.query!.keyword, 'atlas');
    expect(tab.state.seek, failed.seek);
    expect(tab.state.galleries.first.title, 'Study 12');
    expect((tab.state.prevGid, tab.state.nextGid), ('311-8', '997-4'));
    await tab.handlePullDown();
    await _renderFrames(tester);
    expect(requests.cursors.last, (null, '311-8'));
    await _scrollToEnd(tester);
    expect(requests.cursors.last, ('997-4', null));
    expect(tab.state.galleries.map((g) => g.title), List.generate(33, (i) => 'Study ${i + 1}'));
    await tester.pump(const Duration(seconds: 6));
  }, variant: macOS);

  testWidgets('successive date jumps use the same filtered site and oldest anchor on either side of a middle page', (tester) async {
    final priorSite = ehSetting.site.value;
    addTearDown(() => ehSetting.site.value = priorSite);
    ehSetting.site.value = 'EH';
    final today = DateTime.now();
    final tops = {
      DateTime(today.year, today.month - 3, 15): 22,
      DateTime(today.year, today.month - 2, 15): 33,
      DateTime(today.year, today.month - 4, 15): 11,
      DateTime(today.year, today.month - 4, 16): 12,
    };
    final hosts = <String>[];
    requests.html = (page) {
      hosts.add(Uri.parse(page.url ?? page.query!.toPath()).host);
      final date = page.seek;
      if (date == null) {
        return _datedPage(page);
      }
      // A two-cursor seek does not move to the requested date on the website.
      if (page.prevGid == null || page.nextGid != null) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'Expected a single raw Prev cursor');
      }
      final top = tops[date]!;
      final rows = List.generate(11, (i) => top - i);
      final html = galleryPageHtml(rows, total: 44, prev: '997-4', next: '311-8');
      return html.replaceAllMapped(RegExp(r'2024-05-12 12:(\d+)'), (time) {
        final day = date.add(Duration(days: int.parse(time[1]!) - ((top - 11) ~/ 2)));
        return '${day.toIso8601String().substring(0, 10)} 12:${time[1]}';
      });
    };
    await _seedQuickSearch({'Atlas': SearchConfig.nonHOnly(keyword: 'atlas', minimumRating: 4)});
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Atlas');
    await _selectOrder(tester, 'oldest');
    final state = Get.find<DesktopSearchPageLogic>().currentTabLogic.state;
    for (final (months, day) in [(-3, 15), (1, 15), (-2, 15), (0, 16)]) {
      final chosen = await _chooseDate(tester, monthOffset: months, day: day);
      expect(state.seek, chosen);
      expect(_visibleCardTitles(tester), contains('Study ${tops[chosen]! - 10}'));
      expect((state.prevGid, state.nextGid), ('311-8', '997-4'));
      await ehSetting.saveSite('EX'); // The existing results still belong to EH.
    }
    final seeks = requests.pages.where((p) => p.seek != null);
    expect(seeks.map((p) => (p.prevGid, p.nextGid, p.seek)), tops.keys.map((d) => ('42-17', null, d)));
    expect(hosts, everyElement('e-hentai.org'));
    expect(requests.pages.map((p) => p.query!.toQueryParameters()), everyElement({'f_search': 'atlas', 'f_cats': 767, 'f_srdd': 4}));
  }, variant: macOS);

  testWidgets('seeking outside the matching date range displays the corresponding end in oldest order', (tester) async {
    final today = DateTime.now();
    final cutoff = DateTime(today.year, today.month - 2, 15);
    requests.html = (page) {
      if (page.seek == null) {
        return _datedPage(page);
      }
      if (page.seek!.isAfter(cutoff)) {
        // Native seek after the newest hit returns no rows and a raw Next link.
        return galleryPageHtml([], total: 33, next: '706-9');
      }
      return galleryPageHtml(List.generate(11, (i) => 11 - i), total: 33, prev: '215-6');
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await _selectOrder(tester, 'oldest');
    final state = Get.find<DesktopSearchPageLogic>().currentTabLogic.state;
    final start = requests.pages.length;
    final late = await _chooseDate(tester);
    expect(requests.pages.skip(start).map((p) => (p.prevGid, p.nextGid, p.seek)), [('42-17', null, late), (null, null, null)]);
    expect(state.galleries.map((g) => g.title), List.generate(11, (i) => 'Study ${23 + i}'));
    expect(state.loadingState, LoadingState.noMore);
    final early = await _chooseDate(tester, monthOffset: -2);
    expect(requests.pages.last.seek, early);
    expect(requests.cursors.last, ('42-17', null));
    expect(requests.pages.length, start + 3);
    expect(state.galleries.first.title, 'Study 1');
    expect((state.prevGid, state.nextGid), (null, '215-6'));
  }, variant: macOS);

  testWidgets('retrying a different query after a failed date jump starts at its own oldest page', (tester) async {
    var failNextRead = false;
    requests.html = (page) {
      if (page.seek != null || failNextRead) {
        failNextRead = false;
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'Try again');
      }
      return _datedPage(page);
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await _selectOrder(tester, 'oldest');
    await _chooseDate(tester);
    expect(requests.pages.last.seek, isNotNull);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    failNextRead = true;
    await tester.enterText(_control('input'), 'rivers');
    await _tap(tester, 'submit');
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    final start = requests.pages.length;
    await tester.tap(find.byIcon(Icons.refresh));
    await _renderFrames(tester);
    expect(requests.pages.skip(start).map((p) => (p.query!.keyword, p.seek, p.prevGid, p.nextGid)), [
      ('rivers', null, null, null),
      ('rivers', null, '65-21', null),
    ]);
    expect(_visibleCardTitles(tester), contains('Study 1'));
    await tester.pump(const Duration(seconds: 6));
  }, variant: macOS);

  testWidgets('a delayed Last lookup uses the submitted query and preserves later input', (tester) async {
    final gate = Completer<void>();
    requests.html = (page) async {
      if (requests.pages.length == 2) {
        await gate.future;
      }
      return _datedPage(page);
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await tester.enterText(_control('input'), 'rivers');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _selectOrder(tester, 'oldest');
    expect(requests.keywords, ['atlas', 'atlas']);
    expect(_input(tester).controller!.text, 'rivers');
    await _tap(tester, 'submit');
    await _tap(tester, 'input');
    const composing = TextEditingValue(text: '水cai', selection: TextSelection.collapsed(offset: 4), composing: TextRange(start: 1, end: 4));
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    gate.complete();
    await _renderFrames(tester);
    expect(requests.keywords.last, 'rivers');
    expect(requests.cursors.last, ('65-21', null));
    for (final page in requests.pages.where((p) => p.prevGid == '42-17')) {
      expect(page.query!.keyword, 'atlas');
    }
    expect(_input(tester).controller!.value, composing);
    expect(_input(tester).focusNode!.hasFocus, isTrue);
    expect(_control('panel'), findsOneWidget);
    expect(Get.find<DesktopSearchPageLogic>().currentTabLogic.state.galleries.first.title, 'Study 1');
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('switching back to newest while Last is in flight discards the late oldest page', (tester) async {
    final last = Completer<void>();
    requests.html = (page) async {
      if (page.prevGid == '42-17') {
        await last.future;
      }
      return _datedPage(page);
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await _selectOrder(tester, 'oldest');
    expect(requests.cursors.last, ('42-17', null));
    await _selectOrder(tester, 'newest');
    await tester.enterText(_control('input'), 'later draft');
    last.complete();
    await _renderFrames(tester);
    final state = Get.find<DesktopSearchPageLogic>().currentTabLogic.state;
    expect(state.searchConfig.publishDateOrder, PublishDateOrder.newestFirst);
    expect(state.galleries.map((g) => g.title), List.generate(11, (i) => 'Study ${33 - i}'));
    expect(requests.cursors, [(null, null), (null, null), ('42-17', null), (null, null)]);
    expect(_input(tester).controller!.text, 'later draft');
    expect(_input(tester).focusNode!.hasFocus, isTrue);
  }, variant: macOS);

  testWidgets('a pending Last cursor stays on the site that issued it', (tester) async {
    final originalSite = ehSetting.site.value;
    addTearDown(() => ehSetting.site.value = originalSite);
    ehSetting.site.value = 'EH';
    final firstPage = Completer<void>();
    final calls = <(String, String?)>[];
    requests.html = (page) async {
      final host = Uri.parse(page.url ?? page.query!.toPath()).host;
      calls.add((host, page.prevGid));
      if (calls.length == 2) {
        await firstPage.future;
      }
      if (host == 'exhentai.org') {
        return galleryPageHtml([1], total: 1);
      }
      return _datedPage(page);
    };
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    await _selectOrder(tester, 'oldest');
    expect(calls, [('e-hentai.org', null), ('e-hentai.org', null)]);
    await ehSetting.saveSite('EX');
    firstPage.complete();
    await _renderFrames(tester);
    expect(calls, isNot(contains(('exhentai.org', '42-17'))));
    expect(Get.find<DesktopSearchPageLogic>().currentTabLogic.state.loadingState, isNot(LoadingState.loading));
    await tester.pump(const Duration(seconds: 6));
  }, variant: macOS);

  testWidgets('opposite publish orders save and reopen as two different named searches', (tester) async {
    final legacy = SearchConfig(keyword: 'atlas', language: 'chinese').toJson()..remove('publishDateOrder');
    await _seedQuickSearch({'Original': legacy});
    requests.html = _datedPage;
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Original');
    final tabs = Get.find<DesktopSearchPageLogic>();
    expect(tabs.currentTabLogic.state.searchConfig.publishDateOrder, PublishDateOrder.newestFirst);
    await _selectOrder(tester, 'oldest');
    final oldestTab = tabs.currentTabLogic;
    await _save(tester, 'From the start');
    await quickSearchService.refreshBean();
    expect(quickSearchService.quickSearchConfigs['Original']!.publishDateOrder, PublishDateOrder.newestFirst);
    expect(quickSearchService.quickSearchConfigs['From the start']!.publishDateOrder, PublishDateOrder.oldestFirst);
    await tester.pump(const Duration(seconds: 3));
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Original');
    final newestTab = tabs.currentTabLogic;
    expect(newestTab, isNot(same(oldestTab)));
    expect(_visibleCardTitles(tester), contains('Study 33'));
    final reads = requests.pages.length;
    await _tap(tester, 'input');
    await _tap(tester, 'saved-From the start');
    expect(tabs.currentTabLogic, same(oldestTab));
    expect(requests.pages, hasLength(reads));
    expect(_visibleCardTitles(tester), contains('Study 1'));
    await _tap(tester, 'remove-language');
    expect(requests.cursors.last, ('42-17', null));
    expect(requests.pages.last.query!.toQueryParameters()['f_search'], 'atlas');
    expect(newestTab.state.searchConfig.language, 'chinese');
  }, variant: macOS);

  testWidgets('missing Last exposes a retry and keeps the order menu readable without a count', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pumpWorkspace(tester, width: 320, locale: const Locale('zh', 'CN'));
    await tester.enterText(_control('input'), 'atlas');
    // Use a full page here so the list does not immediately load its continuation.
    requests.html = (_) => galleryPageHtml(List.generate(11, (i) => 33 - i), next: '706-9');
    await _tap(tester, 'submit');
    expect(_control('count'), findsNothing);
    expect(find.descendant(of: _control('publish-order'), matching: find.text('最新发布')), findsOneWidget);
    await _tap(tester, 'publish-order');
    for (final option in {'publish-newest': '最新发布', 'publish-oldest': '最早发布'}.entries) {
      expect(find.descendant(of: _control(option.key), matching: find.text(option.value)), findsOneWidget);
      expect(_control(option.key).hitTestable(), findsOneWidget);
    }
    final newest = tester.getRect(_control('publish-newest'));
    final oldest = tester.getRect(_control('publish-oldest'));
    expect(newest.overlaps(oldest), isFalse);
    expect(oldest.left, greaterThanOrEqualTo(0));
    expect(oldest.right, lessThanOrEqualTo(320));
    await _tap(tester, 'publish-oldest');
    final state = Get.find<DesktopSearchPageLogic>().currentTabLogic.state;
    expect(state.loadingState, LoadingState.error);
    expect(state.galleries, isEmpty);
    expect(requests.pages, hasLength(2));
    expect(_control('publish-order'), findsOneWidget);
    requests.html = _datedPage;
    await tester.tap(find.byIcon(Icons.refresh));
    await _renderFrames(tester);
    expect(requests.cursors.last, ('42-17', null));
    expect(state.galleries.first.title, 'Study 1');
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('saved non-gallery searches keep their original order and pagination', (tester) async {
    requests.html = _datedPage;
    final types = [SearchType.popular, SearchType.favorite, SearchType.watched];
    await _seedQuickSearch({
      for (final type in types) type.name: SearchConfig(keyword: 'atlas', searchType: type, publishDateOrder: PublishDateOrder.oldestFirst),
    });
    await _pumpWorkspace(tester);
    for (final type in types) {
      final reads = requests.pages.length;
      await _tap(tester, 'input');
      await _tap(tester, 'saved-${type.name}');
      expect(_control('publish-order'), findsNothing);
      expect(_visibleCardTitles(tester), contains('Study 33'));
      await _scrollToEnd(tester);
      expect(requests.pages, hasLength(reads + 2));
      expect(requests.pages.last.query!.searchType, type);
      expect(requests.cursors.last, (null, '706-9'));
    }
  }, variant: macOS);

  testWidgets('a queued search leaves a subsequent edit focused when the previous request finishes', (tester) async {
    await _pumpWorkspace(tester);
    requests.firstPage = Completer<void>();
    await tester.enterText(_control('input'), 'first');
    await _tap(tester, 'submit');
    await tester.enterText(_control('input'), 'second');
    await _tap(tester, 'submit');
    await tester.enterText(_control('input'), 'still typing');
    expect(requests.keywords, ['first']);
    requests.firstPage!.complete();
    await _renderFrames(tester);
    expect(requests.keywords, ['first', 'second']);
    expect(_input(tester).controller!.text, 'still typing');
    expect(_input(tester).focusNode!.hasFocus, isTrue);
    expect(_control('panel'), findsOneWidget);
    expect(_visibleCardTitles(tester), isNotEmpty);
    expect(_visibleCardTitles(tester), everyElement(startsWith('second ')));
  }, variant: macOS);

  testWidgets('an image lookup queued behind a search preserves text typed after picking the image', (tester) async {
    await _pumpWorkspace(tester);
    requests.firstPage = Completer<void>();
    await tester.enterText(_control('input'), 'slow');
    await _tap(tester, 'submit');
    imagePicker.file = PlatformFile(name: 'sample.png', size: 1, path: '/fixture/sample.png');
    await _tap(tester, 'more');
    await _tap(tester, 'image');
    expect(requests.uploadedNames, isEmpty);
    await tester.enterText(_control('input'), 'next draft');
    requests.firstPage!.complete();
    await _renderFrames(tester);
    expect(requests.uploadedNames, ['sample.png']);
    const redirected = 'https://example.invalid/queued-image';
    requests.lookup.complete(redirected);
    await _renderFrames(tester);
    expect(requests.pages.last.url, redirected);
    expect(_input(tester).controller!.text, 'next draft');
    expect(_input(tester).focusNode!.hasFocus, isTrue);
    expect(_control('panel'), findsOneWidget);
  }, variant: macOS);

  testWidgets('choosing a date while an image uploads seeks inside the image results', (tester) async {
    await _pumpWorkspace(tester);
    imagePicker.file = PlatformFile(name: 'sample.png', size: 1, path: '/fixture/sample.png');
    await _tap(tester, 'more');
    await _tap(tester, 'image');
    expect(requests.uploadedNames, ['sample.png']);
    await _chooseDate(tester);
    expect(requests.pages, isEmpty);
    const redirect = 'https://example.invalid/image-results';
    requests.lookup.complete(redirect);
    await tester.pumpAndSettle();
    expect(requests.pages.last.seek, isNotNull);
    expect(requests.pages.last.url, redirect);
    expect(requests.pages.last.query, isNull);
    expect(_control('publish-order'), findsNothing);
  }, variant: macOS);

  testWidgets('a failed image search cannot replace an unfiltered saved search', (tester) async {
    await _seedQuickSearch({'Atlas': SearchConfig(keyword: 'atlas'), 'Everything': SearchConfig()});
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Atlas');
    imagePicker.file = PlatformFile(name: 'sample.png', size: 1, path: '/fixture/sample.png');
    await _tap(tester, 'more');
    await _tap(tester, 'image');
    requests.lookup.completeError(EHSiteException(type: EHSiteExceptionType.internalError, message: 'Image lookup failed'));
    await _renderFrames(tester);
    expect(find.text('Image lookup failed'), findsOneWidget);
    expect(requests.keywords, ['atlas']);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Everything');
    expect(requests.pages, hasLength(2));
    expect(requests.pages.last.query!.toQueryParameters(), SearchConfig().toQueryParameters());
    expect(requests.pages.last.url, isNull);
    await tester.pump(const Duration(seconds: 6)); // Allow the failure snackbar to finish above the new results.
    await tester.pumpAndSettle();
    expect(_visibleCardTitles(tester), isNotEmpty);
  }, variant: macOS);

  testWidgets('an equivalent inline query reuses its results and restores the saved structured language', (tester) async {
    final saved = SearchConfig(keyword: 'atlas', language: 'chinese');
    await _seedQuickSearch({'Chinese atlas': saved});
    await _pumpWorkspace(tester);
    await tester.enterText(_control('input'), 'atlas language:"chinese"');
    await _tap(tester, 'submit');
    final tabs = Get.find<DesktopSearchPageLogic>();
    final original = tabs.currentTabLogic;
    expect(requests.pages.single.query!.language, isNull);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Chinese atlas');
    expect(tabs.currentTabLogic, same(original));
    expect(requests.pages, hasLength(1));
    expect(_visibleCardTitles(tester), isNotEmpty);
    expect(_input(tester).controller!.text, 'atlas');
    expect(_control('remove-language'), findsOneWidget);
    await tester.enterText(_control('input'), 'paper');
    await _tap(tester, 'submit');
    expect(requests.pages.last.query!.toQueryParameters(), saved.copyWith(keyword: 'paper').toQueryParameters());
  }, variant: macOS);

  testWidgets('the full filter discards stale suggestions and removes a hidden tag at 320 pixels', (tester) async {
    final tags = ['A', 'B', 'C', 'D'].map((key) => TagData(namespace: 'artist', key: key)).toList();
    final saved = SearchConfig(keyword: 'atlas', tags: tags, pageAtLeast: 20, pageAtMost: 80);
    await _seedQuickSearch({'Artists': saved});
    await _pumpWorkspace(tester, width: 320);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Artists');
    await _tap(tester, 'filter-overflow');
    final field = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == 'keyword'.tr);
    await tester.ensureVisible(field);
    for (final keyword in ['clear', 'cancel']) {
      final response = Completer<List<EHRawTag>>();
      requests.pendingTags[keyword] = response;
      await tester.enterText(field, keyword);
      await _renderFrames(tester);
      expect(requests.requestedTags, isNot(contains(keyword)));
      final lookup = find.byKey(const ValueKey('macos-lookup-site-tags'));
      await tester.ensureVisible(lookup);
      await tester.pumpAndSettle();
      await tester.tap(lookup);
      await _renderFrames(tester);
      expect(requests.requestedTags, contains(keyword));
      if (keyword == 'clear') {
        await tester.enterText(field, '');
      } else {
        await tester.tapAt(const Offset(2, 2));
      }
      await _renderFrames(tester);
      response.complete([EHRawTag(namespace: 'artist', key: keyword)]);
      await _renderFrames(tester);
      expect(find.byKey(ValueKey('macos-search-tag-artist:$keyword')), findsNothing);
      expect(tester.takeException(), isNull);
    }
    expect(find.byType(EHSearchConfigDialog), findsNothing);
    expect(requests.pages, hasLength(1));

    await _tap(tester, 'filter-overflow');
    await tester.ensureVisible(find.text('Doujinshi'));
    expect(find.text('Doujinshi').hitTestable(), findsOneWidget);
    final bounds = find.byType(CupertinoTextField);
    expect(bounds, findsNWidgets(2));
    await tester.ensureVisible(bounds.last);
    await tester.pump();
    await tester.tap(bounds.last);
    await tester.enterText(bounds.last, '81');
    await _tap(tester, 'dialog-remove-tag-2');
    await tester.tap(find.byIcon(Icons.check));
    await _renderFrames(tester);
    expect(requests.pages, hasLength(2));
    final remaining = [tags[0], tags[1], tags[3]];
    expect(requests.pages.last.query!.toQueryParameters(), saved.copyWith(tags: remaining, pageAtMost: 81).toQueryParameters());
    expect(quickSearchService.quickSearchConfigs['Artists']!.tags, tags);
  }, variant: macOS);

  testWidgets('an empty saved search gets real results after a date jump or an unfinished image search', (tester) async {
    await _seedQuickSearch({'Everything': SearchConfig()});
    await _pumpWorkspace(tester);
    final tabs = Get.find<DesktopSearchPageLogic>();
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Everything');
    expect(requests.pages, hasLength(1)); // The initial, unsearched tab has no results to reuse.
    expect(_visibleCardTitles(tester), isNotEmpty);
    final datedTab = tabs.currentTabLogic;
    await _tap(tester, 'more');
    await _tap(tester, 'date');
    final picker = find.byType(DatePickerDialog);
    await tester.tap(find.text(MaterialLocalizations.of(tester.element(picker)).okButtonLabel));
    await tester.pumpAndSettle();
    expect(requests.pages.last.seek, isNotNull);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Everything');
    expect(tabs.currentTabLogic, isNot(same(datedTab)));
    expect(requests.pages, hasLength(3));
    expect(requests.pages.last.seek, isNull);

    final imageTab = tabs.currentTabLogic;
    final imageTabIndex = tabs.state.currentTabIndex;
    imagePicker.file = PlatformFile(name: 'sample.png', size: 1, path: '/fixture/sample.png');
    await _tap(tester, 'more');
    await tester.tap(_control('image'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(requests.uploadedNames, ['sample.png']);
    await tester.tap(_control('input'));
    await tester.pump();
    await tester.tap(_control('saved-Everything'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tabs.currentTabLogic, isNot(same(imageTab)));
    expect(requests.pages, hasLength(4));
    await tester.tap(_control('close-tab-$imageTabIndex'));
    await tester.pump();
    requests.lookup.complete('https://example.invalid/image-results');
    await tester.pumpAndSettle();
    expect(tabs.state.tabLogics, isNot(contains(imageTab)));
    expect(requests.pages, hasLength(4));
    expect(_visibleCardTitles(tester), isNotEmpty);
    expect(tester.takeException(), isNull);
  }, variant: macOS);
}

Finder _control(String name) => find.byKey(ValueKey('macos-search-$name'));

TextField _input(WidgetTester tester) => tester.widget<TextField>(_control('input'));

Iterable<String> _visibleCardTitles(WidgetTester tester) sync* {
  final viewport = tester.getRect(_control('results'));
  final panel = _control('panel');
  final exposed = panel.evaluate().isEmpty ? viewport : Rect.fromLTRB(viewport.left, tester.getRect(panel).bottom, viewport.right, viewport.bottom);
  // FlutterSliverList retains cards outside the viewport and skips its children in onstage traversal.
  for (final element in find.byType(EHGalleryListCard, skipOffstage: false).evaluate()) {
    final box = element.renderObject! as RenderBox;
    if (box.attached && box.hasSize && exposed.overlaps(box.localToGlobal(Offset.zero) & box.size)) {
      yield (element.widget as EHGalleryListCard).gallery.title;
    }
  }
}

Future<void> _tap(WidgetTester tester, String name) async {
  await tester.pump();
  expect(_control(name), findsOneWidget);
  await tester.ensureVisible(_control(name));
  await tester.pump();
  await tester.tap(_control(name));
  await _renderFrames(tester);
}

// A paginated result list keeps its loading indicator ticking between pages.
Future<void> _renderFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _selectOrder(WidgetTester tester, String direction) async {
  await _tap(tester, 'publish-order');
  await _tap(tester, 'publish-$direction');
}

Future<DateTime> _chooseDate(WidgetTester tester, {int monthOffset = -1, int day = 15}) async {
  await _tap(tester, 'more');
  await _tap(tester, 'date');
  final picker = find.byType(DatePickerDialog);
  final initial = tester.widget<DatePickerDialog>(picker).initialDate!;
  final selected = DateTime(initial.year, initial.month + monthOffset, day);
  final labels = MaterialLocalizations.of(tester.element(picker));
  for (int i = 0; i < monthOffset.abs(); i++) {
    await tester.tap(find.byTooltip(monthOffset < 0 ? labels.previousMonthTooltip : labels.nextMonthTooltip));
    await _renderFrames(tester);
  }
  await tester.tap(find.descendant(of: picker, matching: find.text(labels.formatDecimal(selected.day))));
  await tester.tap(find.text(labels.okButtonLabel));
  await _renderFrames(tester);
  return selected;
}

Future<void> _scrollToEnd(WidgetTester tester) async {
  final list = find.descendant(of: _control('results'), matching: find.byType(CustomScrollView));
  final controller = tester.widget<CustomScrollView>(list).controller!;
  controller.jumpTo(controller.position.maxScrollExtent);
  await _renderFrames(tester);
  await tester.pump(const Duration(milliseconds: 150)); // Finish the fade-in of newly laid-out cards.
}

Future<void> _save(WidgetTester tester, String name) async {
  await _tap(tester, 'more');
  await _tap(tester, 'save');
  await tester.enterText(_control('save-name'), name);
  await _tap(tester, 'save-confirm');
}

Future<void> _pumpWorkspace(
  WidgetTester tester, {
  double width = 960,
  Brightness brightness = Brightness.light,
  List<RouteSettings>? routes,
  Locale locale = const Locale('en', 'US'),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 720);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(GetMaterialApp(
    locale: locale,
    supportedLocales: [locale],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    translations: LocaleText(),
    theme: ThemeConfig.theme(brightness == Brightness.light ? UIConfig.defaultLightThemeColor : UIConfig.defaultDarkThemeColor, brightness),
    home: routes == null
        ? const Scaffold(body: DesktopSearchPage()) // DesktopLayoutPage owns the outer Scaffold for snack bars.
        : Row(children: [
            const Expanded(child: DesktopSearchPage()),
            Expanded(
                child: Navigator(
              key: Get.nestedKey(right),
              initialRoute: Routes.blank,
              onGenerateRoute: (settings) {
                routes.add(settings);
                return MaterialPageRoute<void>(
                    settings: settings, builder: (_) => settings.name == Routes.quickSearch ? const QuickSearchPage() : const SizedBox());
              },
            )),
          ]),
  ));
  await tester.pumpAndSettle();
  initToast(tester.element(find.byType(Scaffold).first));
}

typedef _GalleryRequest = ({SearchConfig? query, String? prevGid, String? nextGid, DateTime? seek, String? url});

String _datedPage(_GalleryRequest page) => datedResultsPage(
      filters: page.query!.toQueryParameters().map((key, value) => MapEntry(key, value.toString())),
      prev: page.prevGid,
      next: page.nextGid,
      seek: page.seek,
    );

class _BadgeDownload extends Fake implements GalleryDownloadInfo {
  @override
  final downloadProgress = GalleryDownloadProgress(curCount: 1, totalCount: 2, downloadStatus: DownloadStatus.paused);
}

class _BadgeArchive extends Fake implements ArchiveDownloadInfo {
  @override
  ArchiveStatus archiveStatus = ArchiveStatus.unlocking;
}

class _ControlledGalleryQueue extends GalleryDownloadService {
  final requests = <Gallery>[];
  late Completer<GalleryEnqueueResult> response;

  @override
  Future<GalleryEnqueueResult> enqueueGalleryWithDefaults(Gallery gallery, {void Function(GalleryDownloadTaskIdentity)? onCreated}) {
    requests.add(gallery);
    return response.future;
  }
}

class _GalleryRequests extends EHRequest {
  final pages = <_GalleryRequest>[];
  FutureOr<String> Function(_GalleryRequest)? html;
  Iterable<(String?, String?)> get cursors => pages.map((p) => (p.prevGid, p.nextGid));
  Iterable<String?> get keywords => pages.map((page) => page.query?.keyword);
  late final lookup = Completer<String>();
  final uploadedNames = <String>[];
  bool hasNextPage = false;
  bool favorite = false;
  Completer<void>? firstPage;
  final pendingTags = <String, Completer<List<EHRawTag>>>{};
  final requestedTags = <String>[];

  @override
  Future<T> requestLookup<T>({required String imagePath, required String imageName, required HtmlParser<T> parser}) async {
    uploadedNames.add(imageName);
    return await lookup.future as T;
  }

  @override
  Future<T> requestGalleryPage<T>(
      {String? url, String? prevGid, String? nextGid, DateTime? seek, SearchConfig? searchConfig, required HtmlParser<T> parser}) async {
    final page = (query: searchConfig?.copyWith(), prevGid: prevGid, nextGid: nextGid, seek: seek, url: url);
    pages.add(page);
    if (html != null) {
      return parser(Headers(), await html!(page));
    }
    if (pages.length == 1 && firstPage != null) {
      await firstPage!.future;
    }
    final start = nextGid == null ? 1 : 33;
    final galleries = List.generate(32, (i) {
      final id = start + i;
      return Gallery(
        galleryUrl: GalleryUrl(isEH: true, gid: id, token: '0123456789'),
        title: '${searchConfig?.keyword} $id',
        category: 'Non-H',
        favoriteTagIndex: favorite && id == 1 ? 2 : null,
        cover: GalleryImage(url: 'https://example.invalid/$id.jpg'),
        rating: 4,
        hasRated: false,
        publishTime: '2024-05-12 12:00',
        isExpunged: false,
        tags: LinkedHashMap(),
      );
    });
    return GalleryPageInfo(
        galleries: galleries,
        nextGid: hasNextPage && nextGid == null ? '32' : null,
        totalCount: const GalleryCount(count: '64', type: GalleryCountType.accurate)) as T;
  }

  @override
  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser, {SearchResumeSite? searchSite, bool allowRedirects = true}) async {
    requestedTags.add(keyword);
    final pending = pendingTags[keyword];
    if (pending != null) {
      return await pending.future as T;
    }
    return (keyword == 'riv' ? [EHRawTag(namespace: 'artist', key: 'river')] : <EHRawTag>[]) as T;
  }
}

Future<void> _seedQuickSearch(Map<String, Object> entries) async {
  await localConfigService.write(configKey: ConfigEnum.quickSearch, value: jsonEncode(entries));
  await quickSearchService.refreshBean();
}

class _MemoryConfig extends LocalConfigService {
  final _values = <(ConfigEnum, String), LocalConfigSnapshot>{};
  int _revision = 0;

  @override
  Future<LocalConfigSnapshot?> readSnapshot({required ConfigEnum configKey, String subConfigKey = ''}) async => _values[(configKey, subConfigKey)];

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    _values[(configKey, subConfigKey)] = (value: value, utime: (++_revision).toString());
    return 1;
  }

  @override
  Future<LocalConfigSnapshot?> replaceSnapshot(ConfigEnum configKey, LocalConfigSnapshot? expected, String value) async {
    if (_values[(configKey, '')] != expected) {
      return null;
    }
    final next = (value: value, utime: (++_revision).toString());
    _values[(configKey, '')] = next;
    return next;
  }

  @override
  Future<bool> deleteSnapshot(ConfigEnum configKey, LocalConfigSnapshot expected) async {
    if (_values[(configKey, '')] != expected) {
      return false;
    }
    _values.remove((configKey, ''));
    return true;
  }
}

class _NoBlockRules extends LocalBlockRuleService {
  @override
  Future<List<T>> executeRules<T>(List<T> items) async => items;
}

class _QuietLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

class _ImagePicker extends FilePicker {
  PlatformFile? file;
  final types = <FileType>[];

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    types.add(type);
    return file == null ? null : FilePickerResult([file!]);
  }
}
