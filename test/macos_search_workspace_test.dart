import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextField;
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
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/home_page.dart' show right;
import 'package:jhentai/src/pages/search/desktop/desktop_search_page.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';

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
      log = previousLog;
      styleSetting.actualLayout = oldLayout;
      advancedSetting.inNoImageMode.value = noImages;
    });
  });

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
    await searchHistoryService.applyBeanConfig(jsonEncode(['watercolor']));
    await _pumpWorkspace(tester);
    expect(_control('close-tab-0'), findsNothing);
    expect(requests.pages, isEmpty);
    await tester.enterText(_control('input'), 'atlas');
    await _tap(tester, 'submit');
    expect(requests.keywords, ['atlas']);
    expect(_visibleCardTitles(tester), contains('atlas 1'));
    expect(find.byWidgetPredicate((w) => w is Text && w.data?.replaceAll('\u200B', '') == 'atlas'), findsOneWidget);
    expect(find.descendant(of: _control('count'), matching: find.text('accurateCountTemplate'.trArgs(['64'])), matchRoot: true), findsOneWidget);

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
    quickSearchService.applyBeanConfig(jsonEncode({'River archive': original}));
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
    quickSearchService.applyBeanConfig(jsonEncode({'Original': original}));
    await _pumpWorkspace(tester);
    await _tap(tester, 'input');
    await _tap(tester, 'saved-Original');
    await tester.enterText(_control('input'), 'ink');
    await _save(tester, 'Original');
    expect(find.text('sameNameExists'.tr), findsOneWidget);
    expect(quickSearchService.quickSearchConfigs.keys, ['Original']);
    await tester.pump(const Duration(seconds: 3));
    await _save(tester, 'Ink study');
    final saved = quickSearchService.quickSearchConfigs['Ink study']!;
    expect(saved.toQueryParameters(), original.copyWith(keyword: 'ink').toQueryParameters());
    expect(requests.pages, hasLength(1));
    await tester.pump(const Duration(seconds: 3));
    await _save(tester, 'Another name');
    expect(find.textContaining('sameConfigExists'.tr), findsOneWidget);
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

  testWidgets('tag completion, pasted URLs and the existing search tools are reachable', (tester) async {
    final routes = <RouteSettings>[];
    quickSearchService.applyBeanConfig(jsonEncode({'Sketches': SearchConfig(keyword: 'sketch', language: 'chinese')}));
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
    expect(_control('remove-language'), findsNothing);
    expect(_input(tester).controller!.text, isEmpty);
    await _tap(tester, 'more');
    expect(tester.widget<PopupMenuItem>(_control('save')).enabled, isFalse);
    await _tap(tester, 'manage');
    expect(routes.last.name, Routes.quickSearch);
    expect(find.byType(QuickSearchPage), findsOneWidget);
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

  testWidgets('a failed image search cannot replace an unfiltered saved search', (tester) async {
    quickSearchService.applyBeanConfig(jsonEncode({'Atlas': SearchConfig(keyword: 'atlas'), 'Everything': SearchConfig()}));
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
    quickSearchService.applyBeanConfig(jsonEncode({'Chinese atlas': saved}));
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
    quickSearchService.applyBeanConfig(jsonEncode({'Artists': saved}));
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
      expect(requests.requestedTags, contains(keyword));
      if (keyword == 'clear') {
        await tester.enterText(field, '');
      } else {
        await tester.tapAt(const Offset(2, 2));
      }
      await _renderFrames(tester);
      response.complete([EHRawTag(namespace: 'artist', key: keyword)]);
      await _renderFrames(tester);
      expect(find.byType(SearchSuggestionList), findsNothing);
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
    quickSearchService.applyBeanConfig(jsonEncode({'Everything': SearchConfig()}));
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

Future<void> _save(WidgetTester tester, String name) async {
  await _tap(tester, 'more');
  await _tap(tester, 'save');
  await tester.enterText(_control('save-name'), name);
  await _tap(tester, 'save-confirm');
}

Future<void> _pumpWorkspace(WidgetTester tester, {double width = 960, Brightness brightness = Brightness.light, List<RouteSettings>? routes}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 720);
  addTearDown(tester.view.reset);
  const locale = Locale('en', 'US');
  await tester.pumpWidget(GetMaterialApp(
    locale: locale,
    supportedLocales: const [locale],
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

class _GalleryRequests extends EHRequest {
  final pages = <({SearchConfig? query, String? nextGid, DateTime? seek, String? url})>[];
  Iterable<String?> get keywords => pages.map((page) => page.query?.keyword);
  late final lookup = Completer<String>();
  final uploadedNames = <String>[];
  bool hasNextPage = false;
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
    pages.add((query: searchConfig?.copyWith(), nextGid: nextGid, seek: seek, url: url));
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
  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser) async {
    requestedTags.add(keyword);
    final pending = pendingTags[keyword];
    if (pending != null) {
      return await pending.future as T;
    }
    return (keyword == 'riv' ? [EHRawTag(namespace: 'artist', key: 'river')] : <EHRawTag>[]) as T;
  }
}

class _MemoryConfig extends LocalConfigService {
  final _values = <(ConfigEnum, String), String>{};

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => _values[(configKey, subConfigKey)];

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async {
    _values[(configKey, subConfigKey)] = value;
    return 1;
  }
}

class _NoBlockRules extends LocalBlockRuleService {
  @override
  Future<List<T>> executeRules<T>(List<T> items) async => items;
}

class _QuietLog extends LogService {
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
