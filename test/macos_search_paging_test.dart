import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/simple/simple_dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_resume_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/search_util.dart';
import 'package:jhentai/src/widget/eh_gallery_category_tag.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/eh_gallery_waterflow_card.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:jhentai/src/widget/eh_tag.dart';
import 'package:jhentai/src/widget/eh_tag_dialog.dart';
import 'package:jhentai/src/widget/search_tag_library_dialog.dart';

import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';
import 'fixtures/ranklist_pages.dart';

void main() {
  test('result page actions and detail tag selection have labels in each supported language', () {
    for (final locale in LocaleText().keys.values) {
      expect(locale['previousSearchPage'], isNotEmpty);
      expect(locale['nextSearchPage'], isNotEmpty);
      expect(locale['selectMultipleTags'], isNotEmpty);
    }
  });

  testWidgets('Mac detail tabs use the actual search result and leave editor shortcuts alone', (t) async {
    final w = _Window(t, wide: true, oldest: false);
    await w.mount();
    try {
      w.site.detail = (gallery) => '${detailPageHtml(gallery)}${_otherTags(['linen'])}';
      await w.click(find.byIcon(Icons.search).hitTestable().first);
      await t.enterText(w.input, 'Paper');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntil(t, () => w.logic.state.galleries.length == 36);
      await w.frames();
      final rows = w.logic.state.galleryViewport.visibleGalleries.where((row) => w.cards(row).hitTestable().evaluate().isNotEmpty).take(2).toList();
      await w.click(w.cards(rows.first).hitTestable());
      await pumpUntil(t, () => DetailsPageLogic.current?.state.galleryDetails != null);
      final first = DetailsPageLogic.current!;
      await w.click(_selectTags);
      await w.click(find.text('linen'));
      expect(_selectedTags(1), findsOneWidget);
      await t.tap(w.cards(rows.last).hitTestable(), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await w.frames();
      await w.click(find.text('openInNewDetailTab'.tr));
      await pumpUntil(t, () => DetailsPageLogic.current?.state.galleryDetails?.galleryUrl.gid == rows.last.gid);
      final second = DetailsPageLogic.current!;
      expect(second.argument.searchSource?.config.keyword, 'Paper');
      expect(_selectTags, findsOneWidget);
      expect(find.byTooltip(rows.first.title), findsOneWidget);
      await t.enterText(w.input, 'New draft');
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await w.press(LogicalKeyboardKey.keyW);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(DetailsPageLogic.current, same(second));
      expect(second.isClosed, isFalse);
      await w.click(find.byTooltip(rows.first.title));
      expect(DetailsPageLogic.current, same(first));
      expect(first.argument.searchSource?.config.keyword, 'Paper');
      expect(_selectedTags(1), findsOneWidget);
      expect(w.requests, hasLength(1));
    } finally {
      await w.close();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('detail tag selection links aliases, checks limits and restores single click after cancel', (t) async {
    final w = _Window(t, wide: false, oldest: false);
    await w.mount(locale: const Locale('ru', 'RU'));
    try {
      const labels = ['paper', 'foil', 'ink', 'pencil', 'canvas', 'frame'];
      final longest = 'k' * (200 - r'other:"$"'.length);
      const alias = '<div id="td_o:paper" class="gt"><a class="tup">paper</a></div>';
      final tags = _otherTags([...labels, 'bad+key', longest], extra: alias);
      w.site.detail = (gallery) => '${detailPageHtml(gallery)}$tags';
      await _openTaggedDetails(w, 671);
      final cancel = find.widgetWithText(TextButton, 'cancel'.tr);
      await w.click(_selectTags);
      expect(t.getRect(_selectedTags(0)).overlaps(t.getRect(cancel)), isFalse);
      await w.click(find.text('bad+key'));
      expect(find.text('localTagInvalid'.tr), findsOneWidget);
      expect(t.widget<FilledButton>(_selectedTags(0)).onPressed, isNull);
      await w.click(find.text(longest));
      expect(_selectedTags(1), findsOneWidget);
      expect(find.text('localTagInvalid'.tr), findsNothing);
      await w.click(find.text('paper'));
      expect(find.text('localTagQueryTooLong'.trParams({'limit': '200'})), findsOneWidget);
      expect(_selectedTags(1), findsOneWidget);
      await w.click(cancel);
      await w.click(_selectTags);
      final full = find.widgetWithText(EHTag, 'paper');
      final abbreviated = find.widgetWithText(EHTag, 'paper↑');
      await w.click(abbreviated);
      expect(_selectedTags(1), findsOneWidget);
      expect(t.widget<EHTag>(full).selected, isTrue);
      expect(t.widget<EHTag>(abbreviated).selected, isTrue);
      await w.click(full);
      expect(_selectedTags(0), findsOneWidget);
      expect(t.widget<EHTag>(abbreviated).selected, isFalse);
      for (final label in labels) {
        await w.click(find.text(label));
      }
      expect(find.text('localTagTooMany'.trParams({'limit': '5'})), findsOneWidget);
      expect(_selectedTags(5), findsOneWidget);
      expect(t.widget<EHTag>(find.widgetWithText(EHTag, 'frame')).selected, isFalse);
      expect(t.widget<EHTag>(abbreviated).selected, isTrue);
      await w.click(abbreviated);
      expect(_selectedTags(4), findsOneWidget);
      expect(t.widget<EHTag>(full).selected, isFalse);
      await w.click(find.text('frame'));
      expect(_selectedTags(5), findsOneWidget);
      expect(find.text('localTagTooMany'.trParams({'limit': '5'})), findsNothing);
      await w.click(cancel);
      expect(w.requests, isEmpty);
      await w.click(find.text('paper'));
      await pumpUntil(t, () => w.requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
      expect(w.requests.single['f_search'], r'other:"paper$"');
      expect(w.logic.state.searchConfig.keyword, r'other:"paper$"');
      expect(await pumpOperation(t, localTagSubscriptionService.listTags()), isEmpty);
    } finally {
      await w.close();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('detail tag selection is scoped to a gallery response across navigation, refresh and relayout', (t) async {
    final w = _Window(t, wide: true, oldest: false);
    await w.mount();
    try {
      w.site.detail = (gallery) => '${detailPageHtml(gallery)}${_otherTags(['paper', 'foil'])}';
      await _openTaggedDetails(w, 672);
      final first = DetailsPageLogic.current!;
      await w.click(_selectTags);
      await w.click(find.text('paper'));
      await _openTaggedDetails(w, 673);
      await w.click(_selectTags);
      expect(_selectedTags(0), findsOneWidget);
      await w.click(find.text('foil'));
      backRoute(currentRoute: Routes.details);
      await w.frames();
      expect(DetailsPageLogic.current, same(first));
      first.onTagVoted(first.state.galleryDetails!.tags['other']!.first, true, false);
      await w.frames();
      expect(t.widget<EHTag>(find.widgetWithText(EHTag, 'paper↑')).selected, isTrue);
      expect(t.widget<EHTag>(find.widgetWithText(EHTag, 'foil')).selected, isFalse);
      await pumpOperation(t, first.handleRefresh());
      await w.frames();
      await w.click(_selectTags);
      expect(_selectedTags(0), findsOneWidget);
      await w.click(find.text('foil'));
      t.view.physicalSize = const Size(380, 800);
      await pumpUntil(t, () => styleSetting.actualLayout == LayoutMode.mobileV2 && _selectTags.evaluate().isNotEmpty);
      await w.frames();
      expect(DetailsPageLogic.current!.state.galleryUrl.gid, 672);
      await w.click(_selectTags);
      expect(_selectedTags(0), findsOneWidget);
      expect(w.requests, isEmpty);
      // Relayout also started the mobile home loads. Finish them before closing the loopback server.
      final dashboard = Get.find<DashboardPageLogic>().state;
      await pumpUntil(t, () => dashboard.galleries.isNotEmpty && dashboard.popularGalleries.isNotEmpty);
    } finally {
      await w.close();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

  testWidgets('non-Mac detail tags retain single-click search without a selection action', (t) async {
    final w = _Window(t, wide: false, oldest: false);
    await w.mount();
    try {
      w.site.detail = (gallery) => '${detailPageHtml(gallery)}${_otherTags(['paper', 'foil'])}';
      await _openTaggedDetails(w, 674);
      expect(_selectTags, findsNothing);
      await w.click(find.text('foil'));
      await pumpUntil(t, () => w.requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
      expect(w.requests.single['f_search'], r'other:"foil$"');
    } finally {
      await w.close();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows), skip: !Platform.isMacOS);

  for (final wide in [true, false]) {
    testWidgets('detail tag selection opens one exact, saveable search on the original site, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      final previousLibrary = tagTranslationService;
      tagTranslationService = TagTranslationService()..loadingState.value = LoadingState.success;
      await window.mount(allowEx: true);
      try {
        await _searchTagsFromDetails(window);
      } finally {
        tagTranslationService = previousLibrary;
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('Home opens a category search from a result and an independent detail, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      await window.mount(allowEx: true);
      try {
        await _searchCategoryFromDetails(window);
      } finally {
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('Home merges and expands tag suggestions while editing the active term, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      final previousLibrary = tagTranslationService;
      tagTranslationService = TagTranslationService();
      await window.mount();
      try {
        await _searchWithSuggestions(window);
      } finally {
        tagTranslationService = previousLibrary;
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('local tag completion keeps the explicit operator and surrounding text, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      final previousLibrary = tagTranslationService;
      tagTranslationService = TagTranslationService();
      await window.mount();
      try {
        await _completeTagAfterOperator(window);
      } finally {
        tagTranslationService = previousLibrary;
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('restored search keeps its site when changing AI exclusion, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      await window.mount(allowEx: true);
      try {
        await _editRestoredSearch(window);
      } finally {
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    testWidgets('Home selects local tags, edits a saved search and restores its results, wide=$wide', (t) async {
      final window = _Window(t, wide: wide, oldest: false);
      final previousLibrary = tagTranslationService;
      tagTranslationService = TagTranslationService();
      await window.mount();
      try {
        await _searchWithTags(window);
      } finally {
        tagTranslationService = previousLibrary;
        await window.close();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);

    for (final oldest in [false, true]) {
      testWidgets('Home screen keys and adjacent search pages, wide=$wide oldest=$oldest', (t) async {
        final window = _Window(t, wide: wide, oldest: oldest);
        await window.mount();
        try {
          await window.exerciseHome();
          await window.search();
          await window.exerciseResults();
          await window.exerciseFocusAndDeparture();
        } finally {
          await window.close();
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
    }
  }
}

Finder get _selectTags => find.text('selectMultipleTags'.tr);
Finder _selectedTags(int count) => find.widgetWithText(FilledButton, 'localTagSearchSelected'.trParams({'count': '$count'}));

String _otherTags(List<String> labels, {String extra = ''}) => '''
  <div id="taglist"><table><tbody><tr><td class="tc">other:</td><td>
    ${labels.map((label) => '<div id="td_other:$label" class="gt"><a>$label</a></div>').join()}
    $extra
  </td></tr></tbody></table></div>''';

Future<void> _openTaggedDetails(_Window w, int gid, {bool isEH = true}) async {
  final gallery = selectionGallery(gid, isEH: isEH);
  toRoute(Routes.details, arguments: DetailsPageArgument(galleryUrl: gallery.galleryUrl), preventDuplicates: false, offAllBefore: false);
  await pumpUntil(w.t, () {
    final state = DetailsPageLogic.current?.state;
    return state?.galleryDetails?.galleryUrl.gid == gid && state?.loadingState == LoadingState.success;
  });
  await w.frames();
}

Future<void> _searchTagsFromDetails(_Window w) async {
  final t = w.t;
  preferenceSetting.enableTagZHTranslation.value = true;
  preferenceSetting.showGalleryTagVoteStatus.value = true;
  for (final (namespace, key) in [('artist', 'ink book'), ('artist', 'ink pen'), ('group', 'ink book'), ('circle', 'ink book')]) {
    final tag = TagData(namespace: namespace, key: key, tagName: namespace == 'circle' ? '墨书社' : '墨书');
    await pumpOperation(t, appDb.into(appDb.tag).insert(tag));
  }
  final hosts = <String>[];
  w.site.detail = (gallery) => '''${detailPageHtml(gallery)}
    <div id="taglist"><table><tbody><tr><td class="tc">artist:</td><td>
      <div id="td_artist:ink_book" class="gtl"><a class="tup">ink book</a></div>
      <div id="td_artist:ink_book" class="gt"><a class="tdn">ink book</a></div>
      <div id="td_artist:ink_pen" class="gt"><a>ink pen</a></div>
    </td></tr><tr><td class="tc">group:</td><td>
      <div id="td_group:ink_book" class="gt"><a>ink book</a></div>
    </td></tr><tr><td class="tc">circle:</td><td>
      <div id="td_circle:ink_book" class="gt"><a>ink book</a></div>
    </td></tr></tbody></table></div>''';
  w.site.searchPage = (request) {
    final params = request.uri.queryParameters;
    if (params.containsKey('f_search')) {
      hosts.add(request.requestedUri.host);
      w.requests.add(params);
    }
    return w.page(w.range(701, 12));
  };
  ehSetting.site.value = w.wide ? 'EH' : 'EX';
  await _openTaggedDetails(w, 670, isEH: !w.wide);
  // The EX address redirects to EH to load the detail, but the search still belongs to EX.
  expect(w.site.details.single.isEH, isTrue);
  final artist = find.widgetWithText(EHTag, '墨书↑');
  final duplicate = find.widgetWithText(EHTag, '墨书↓');
  final pen = find.byWidgetPredicate((widget) => widget is EHTag && widget.tag.tagData.key == 'ink pen');
  final group = find.byWidgetPredicate((widget) => widget is EHTag && widget.tag.tagData.namespace == 'group');
  final circle = find.widgetWithText(EHTag, '墨书社');
  expect(t.widget<EHTag>(artist).showTagStatus, isTrue);
  expect(t.widget<EHTag>(artist).selected, isNull);
  await w.click(_selectTags);
  expect(t.widget<FilledButton>(_selectedTags(0)).onPressed, isNull);
  await w.click(artist);
  expect(_selectedTags(1), findsOneWidget);
  expect(find.descendant(of: duplicate, matching: find.byIcon(Icons.check_box_rounded)), findsOneWidget);
  expect(t.widget<EHTag>(pen).selected, isFalse);
  expect(t.widget<EHTag>(group).selected, isFalse);
  await w.click(duplicate);
  expect(_selectedTags(0), findsOneWidget);
  Focus.of(t.element(find.text('墨书↑'))).requestFocus();
  await w.frames();
  await w.press(LogicalKeyboardKey.space);
  expect(_selectedTags(1), findsOneWidget);
  if (w.wide) {
    await t.tap(group, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  } else {
    await t.longPress(group);
  }
  await pumpUntil(t, () => find.text('localTagSubscribe'.tr).evaluate().isNotEmpty);
  await w.frames();
  await w.click(find.descendant(of: find.byType(EHTagDialog), matching: find.byIcon(Icons.close)));
  expect(_selectedTags(1), findsOneWidget);
  await w.click(group);
  expect(_selectedTags(2), findsOneWidget);
  expect(t.widget<EHTag>(circle).selected, isTrue);
  await w.click(circle);
  expect(_selectedTags(1), findsOneWidget);
  expect(t.widget<EHTag>(group).selected, isFalse);
  await w.click(circle);
  expect(t.widget<EHTag>(group).selected, isTrue);
  await w.click(pen);
  expect(w.requests, isEmpty);
  expect(await pumpOperation(t, localTagSubscriptionService.listTags()), isEmpty);
  await w.click(_selectedTags(3));
  await pumpUntil(t, () => w.requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
  await w.frames();
  const query = r'artist:"ink book$" group:"ink book$" artist:"ink pen$"';
  expect(hosts, [w.wide ? 'exhentai.org' : 'e-hentai.org']);
  expect(w.requests, [
    {'f_search': query, 'f_cats': '0'}
  ]);
  final config = w.logic.state.searchConfig;
  expect(config.searchType, SearchType.gallery);
  expect(config.tags!.map((tag) => tag.namespace), ['artist', 'group', 'artist']);
  expect(config.tags![1].tagName, '墨书社');
  expect(config.keyword, isNull);
  if (w.wide) {
    expect(_selectTags, findsOneWidget);
    expect(t.widget<EHTag>(artist).selected, isNull);
  }
  const name = 'Ink notes';
  await w.saveQuickSearch(name);
  expect(quickSearchService.quickSearchConfigs[name]!.computeFullKeywords(), query);
  expect(w.requests, hasLength(1));
  expect(await pumpOperation(t, localTagSubscriptionService.listTags()), isEmpty);
}

Future<void> _searchCategoryFromDetails(_Window w) async {
  final t = w.t;
  final opened = _captureBrowser(t);
  w.site.detail = (gallery) => '${detailPageHtml(gallery, pages: 20)}'
      '<div id="taglist"><table><tbody><tr><td class="tc">other:</td><td><div id="td_other:paper_foil" class="gt"><a>paper foil</a></div></td></tr></tbody></table></div>';
  final queries = <Map<String, String>>[];
  final hosts = <String>[];
  await pumpUntil(t, () => (w.wide ? Get.find<GalleryPageLogic>().state.galleries : Get.find<DashboardPageLogic>().state.galleries).isNotEmpty);
  w.site.searchPage = (request) {
    final params = request.uri.queryParameters;
    if (params['f_search'] != null || params['f_cats'] != '0') {
      queries.add(params);
      hosts.add(request.headers.value(HttpHeaders.hostHeader)!);
    }
    return w.page(w.range(240, 12));
  };
  final preset = SearchConfig(
    keyword: 'Field notes',
    tags: const [TagData(namespace: 'artist', key: 'paper')],
    language: 'english',
    pageAtLeast: 8,
    minimumRating: 3,
    includeNonH: false,
    includeMisc: false,
    publishDateOrder: PublishDateOrder.oldestFirst,
  );
  await pumpOperation(t, quickSearchService.addQuickSearch('Atlas', preset));
  await w.click(w.wide ? w.key('home-quick-search') : find.byTooltip('quickSearch'.tr).hitTestable().first);
  await w.click(find.widgetWithText(ListTile, 'Atlas').hitTestable());
  await pumpUntil(t, () => queries.isNotEmpty && w.logic.state.galleries.isNotEmpty);
  await w.frames();
  final source = w.logic;
  final original = {
    'f_search': r'Field notes artist:"paper$" language:"english"',
    'f_cats': '257',
    'f_spf': '8',
    'f_srdd': '3',
  };
  expect(queries, [original]);
  if (w.wide) {
    await t.enterText(w.input, 'Another draft');
    await t.pump();
    await w.press(LogicalKeyboardKey.escape);
  }
  final visible = source.state.galleryViewport.visibleGalleries.firstWhere((g) => w.cards(g).hitTestable().evaluate().isNotEmpty);
  // The badge on an ordinary card uses the card's usual detail action.
  final cardBadge = find.descendant(of: w.cards(visible), matching: find.byType(EHGalleryCategoryTag, skipOffstage: false), skipOffstage: false);
  await t.ensureVisible(cardBadge);
  await w.click(cardBadge);
  await pumpUntil(t, () => DetailsPageLogic.current?.state.loadingState == LoadingState.success);
  await w.frames();
  final detail = DetailsPageLogic.current!;
  final badge = w.key('details-search-category');
  expect(detail.state.galleryDetails!.tags['other']?.single.tagData.key, 'paper foil');
  final tag = find.byWidgetPredicate((widget) => widget is EHTag && widget.tag.tagData.key == 'paper foil', skipOffstage: false);
  await t.ensureVisible(tag);
  await w.frames();
  await t.tap(tag, buttons: kSecondaryMouseButton);
  await pumpUntil(t, () => find.byType(EHTagDialog).evaluate().isNotEmpty);
  final guide = find.text('openTagTranslationGuide'.tr);
  expect(guide, findsNothing);
  expect(find.text('copyOriginalTagKey'.tr), findsOneWidget);
  await pumpOperation(t, appDb.into(appDb.tag).insert(const TagData(namespace: 'artist', key: 'paper foil', tagName: '纸')));
  await pumpUntil(t, () => guide.evaluate().isNotEmpty);
  expect(opened, isEmpty);
  await t.ensureVisible(guide);
  await w.click(guide);
  await pumpUntil(t, () => opened.isNotEmpty);
  expect(opened.single, Uri.parse('https://github.com/EhTagTranslation/Database#参与翻译'));
  await pumpOperation(t, appDb.into(appDb.tag).insert(const TagData(namespace: 'other', key: 'Paper Foil', tagName: '纸箔')));
  await pumpUntil(t, () => guide.evaluate().isEmpty);
  await w.click(find.descendant(of: find.byType(EHTagDialog), matching: find.byIcon(Icons.close)));
  detail.state.scrollController.jumpTo(0);
  await w.frames();
  final oldTabCount = w.wide ? Get.find<DesktopSearchPageLogic>().state.tabs.length : null;
  if (w.wide) {
    Focus.of(t.element(find.descendant(of: badge, matching: find.text('Non-H')))).requestFocus();
    await w.frames();
    await w.press(LogicalKeyboardKey.enter);
  } else {
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    final center = t.getCenter(badge);
    await mouse.down(center);
    await mouse.up();
    await mouse.removePointer();
    await w.frames();
  }
  await pumpUntil(t, () => queries.length >= 2 && w.logic != source && w.logic.state.galleries.isNotEmpty);
  await w.frames();
  expect(queries, [original, {...original, 'f_cats': '767'}]);
  expect(hosts, ['e-hentai.org', 'e-hentai.org']);
  expect(w.logic.state.searchConfig.publishDateOrder, PublishDateOrder.oldestFirst);
  expect(w.logic.state.galleries.first.gid, source.state.galleries.first.gid);
  expect(w.site.details, hasLength(1));
  if (w.wide) {
    final workspace = Get.find<DesktopSearchPageLogic>();
    expect(workspace.state.tabs.length, oldTabCount! + 1);
    expect(badge, findsOneWidget);
    await w.click(w.key('macos-search-close-tab-${workspace.state.currentTabIndex}'));
  } else {
    await w.click(find.widgetWithIcon(IconButton, Icons.arrow_back).hitTestable());
    expect(badge, findsOneWidget);
  }
  expect(DetailsPageLogic.current, same(detail));
  backRoute(currentRoute: Routes.details);
  await w.frames();
  expect(w.logic, same(source));
  expect(source.state.searchConfig.isSameQueryAs(preset), isTrue);
  if (w.wide) {
    expect(t.widget<EditableText>(w.input).controller.text, 'Another draft');
  }
  expect(queries, hasLength(2));

  // A pasted detail has its own site and no query, despite the open filter and opposite site setting.
  final detailHost = w.wide ? 'exhentai.org' : 'e-hentai.org';
  ehSetting.site.value = w.wide ? 'EH' : 'EX';
  await w.click(w.input);
  await t.enterText(w.input, 'https://$detailHost/g/650/fixture001/');
  await pumpUntil(t, () => find.text('openGallery'.tr).hitTestable().evaluate().isNotEmpty);
  await w.click(find.text('openGallery'.tr).hitTestable());
  await pumpUntil(t, () => DetailsPageLogic.current?.state.galleryDetails?.galleryUrl.gid == 650);
  await w.frames();
  expect(DetailsPageLogic.current!.state.galleryUrl.isEH, !w.wide);
  await w.click(badge);
  await pumpUntil(t, () => hosts.length >= 3 && w.logic != source && w.logic.state.galleries.isNotEmpty);
  await w.frames();
  expect(hosts, ['e-hentai.org', 'e-hentai.org', detailHost]);
  expect(queries.last, {'f_cats': '767'});
  expect(w.logic.state.searchConfig.publishDateOrder, PublishDateOrder.newestFirst);
  // In the wide window the normal detail redirect fetched EH for the EX address.
  expect(w.site.details.map((detail) => detail.isEH), [true, true]);

  await w.click(_filterButton(w));
  final expunged = find.widgetWithText(ListTile, 'onlySearchExpungedGalleries'.tr);
  await Scrollable.ensureVisible(t.element(expunged), alignment: .5);
  await w.frames();
  await w.click(find.descendant(of: expunged, matching: find.byType(Switch)).hitTestable());
  await w.click(_confirmFilter);
  await pumpUntil(t, () => queries.length >= 4 && w.logic.state.galleries.isNotEmpty);
  expect(hosts.last, detailHost);
  expect(queries.last, {'f_cats': '767', 'f_sh': 'on'});
}

Finder _filterButton(_Window w) => w.wide ? w.key('macos-search-filter') : find.byIcon(Icons.filter_alt_outlined).hitTestable();

Finder get _confirmFilter => find.descendant(of: find.byType(EHSearchConfigDialog), matching: find.byTooltip('OK'.tr));

Future<void> _completeTagAfterOperator(_Window w) async {
  final t = w.t;
  await pumpOperation(t, appDb.into(appDb.tag).insert(const TagData(namespace: 'artist', key: 'paper boat', tagName: '纸舟')));
  preferenceSetting.enableTagZHTranslation.value = true;
  tagTranslationService.timeStamp.value = 'local';
  await w.click(find.byIcon(Icons.search).hitTestable().first);
  final editor = w.wide ? w.input : _field('keyword');
  if (!w.wide) {
    await t.enterText(w.input, 'Notebook');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(t, () => w.requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
    await w.click(_filterButton(w));
  }

  final operator = w.wide ? '-' : '~';
  final input = 'paper ${operator}boaX letter';
  await t.ensureVisible(editor);
  await t.tap(editor);
  t.testTextInput.updateEditingValue(TextEditingValue(text: input, selection: TextSelection.collapsed(offset: input.indexOf('X'))));
  final row = find.byKey(const ValueKey('macos-search-tag-artist:paper boat'));
  await pumpUntil(t, () => row.evaluate().isNotEmpty);
  await t.ensureVisible(row);
  await w.click(row);
  if (w.wide) {
    await t.testTextInput.receiveAction(TextInputAction.search);
  } else {
    await w.click(_confirmFilter);
  }
  await pumpUntil(t, () => w.requests.any((request) => request['f_search']!.contains('paper boat')) && w.logic.state.galleries.isNotEmpty);
  expect(w.requests.last['f_search'], w.wide ? r'paper -artist:"paper boat$" letter' : r'paper  letter ~artist:"paper boat$"');
}

Future<void> _editRestoredSearch(_Window w) async {
  final t = w.t;
  const text = r'title:"Field  -o:ai_generated$  notes"';
  final requests = <(String, Map<String, String>)>[];
  w.site.searchPage = (request) {
    final query = request.uri.queryParameters;
    if (query.containsKey('f_search')) {
      requests.add((request.headers.value(HttpHeaders.hostHeader)!, query));
    }
    return w.page(w.range(100, 15));
  };
  ehSetting.site.value = 'EX';
  await pumpOperation(t, quickSearchService.addQuickSearch('Field notes', SearchConfig(keyword: text, pageAtLeast: 4)));
  await w.click(w.wide ? w.key('home-quick-search') : find.byTooltip('quickSearch'.tr).hitTestable().first);
  await w.click(find.widgetWithText(ListTile, 'Field notes').hitTestable());
  await pumpUntil(t, () => requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
  final position = (await pumpOperation(t, w.logic.saveSearchResumePosition(w.logic.state.galleries.first)))!;
  final stored = (await pumpOperation(t, searchResumeService.listPositions())).single;
  expect(stored.id, position.id);
  ehSetting.site.value = 'EH';
  openSearchResumePosition(stored);
  await pumpUntil(t, () => requests.length >= 2 && w.logic.searchResumeResult.value != null);
  await w.frames();

  final aiSwitch = find.byKey(const ValueKey('macos-exclude-ai-generated'));
  for (final enabled in [true, false]) {
    await w.click(_filterButton(w));
    await Scrollable.ensureVisible(t.element(aiSwitch), alignment: .5);
    await w.frames();
    expect(t.widget<SwitchListTile>(aiSwitch).value, !enabled);
    await w.click(aiSwitch.hitTestable());
    await w.click(_confirmFilter);
    await pumpUntil(t, () => requests.length >= (enabled ? 3 : 4) && w.logic.state.galleries.isNotEmpty);
    await w.frames();
  }
  expect(requests.map((request) => (request.$1, request.$2['f_search'], request.$2['f_spf'])), [
    ('exhentai.org', text, '4'),
    ('exhentai.org', text, '4'),
    ('exhentai.org', '$text -other:"ai generated\$"', '4'),
    ('exhentai.org', text, '4'),
  ]);
  expect((await pumpOperation(t, searchResumeService.listPositions())).single.encode(), stored.encode());

  final restored = w.logic;
  await newSearch(rewriteSearchConfig: SearchConfig(keyword: 'New notebook'), forceNewRoute: true);
  await pumpUntil(t, () => requests.length == 5 && w.logic != restored && w.logic.state.galleries.isNotEmpty);
  expect((requests.last.$1, requests.last.$2['f_search']), ('e-hentai.org', 'New notebook'));
}

List<Uri> _captureBrowser(WidgetTester t) {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger = t.binding.defaultBinaryMessenger;
  final opened = <Uri>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'launch');
    expect(call.arguments['headers'], isEmpty);
    expect(call.arguments['useWebView'], isFalse);
    expect(call.arguments['useSafariVC'], isFalse);
    opened.add(Uri.parse(call.arguments['url'] as String));
    return true;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return opened;
}

Future<void> _searchWithSuggestions(_Window w) async {
  final t = w.t;
  final opened = _captureBrowser(t);
  const rawKey = 'River C++ & /?x#% 水';
  await pumpOperation(t, appDb.batch((batch) => batch.insertAll(appDb.tag, [
        const TagData(namespace: 'artist', key: 'slate'),
        const TagData(namespace: 'artist', key: 'river map', tagName: '河图'),
        const TagData(namespace: 'group', key: 'river map', tagName: '河图社'),
        for (var i = 0; i < 104; i++) TagData(namespace: 'artist', key: 'plate ${i.toString().padLeft(3, '0')}'),
        const TagData(namespace: 'group', key: 'plate studio'),
      ])));
  preferenceSetting.enableTagZHTranslation.value = true;
  tagTranslationService.timeStamp.value = 'fixture';
  final posts = <String>[];
  final oldReply = Completer<void>();
  final oldReplySent = Completer<void>();
  addTearDown(() {
    if (!oldReply.isCompleted) {
      oldReply.complete();
    }
  });
  w.site.tagSuggestions = (request, text) async {
    posts.add(text);
    if (text == 'sl') {
      await oldReply.future;
      request.response.write('{"tags":{"1":{"ns":"group","tn":"old result"}}}');
      await request.response.close();
      oldReplySent.complete();
      return true;
    } else if (text == 'rive') {
      request.response.write('{"tags":{"1":{"ns":"a","tn":"River Map"},"2":{"ns":"group","tn":"river folio"},"3":{"ns":"a","tn":"$rawKey"}}}');
    } else if (text == 'plate') {
      request.response.statusCode = HttpStatus.serviceUnavailable;
    }
    return false;
  };
  await w.click(find.byIcon(Icons.search).hitTestable().first);
  await t.enterText(w.input, 'sl');
  final tags = w.logic.macosTagSuggestions;
  final lookup = find.byKey(const ValueKey('macos-lookup-site-tags'));
  Finder row(String namespace, String key) => find.byKey(ValueKey('macos-search-tag-$namespace:$key'));
  await pumpUntil(t, () => row('artist', 'slate').evaluate().isNotEmpty);
  expect(posts, isEmpty);
  Focus.of(t.element(find.descendant(of: lookup, matching: find.text('lookupSiteTagSuggestions'.tr)))).requestFocus();
  await w.frames();
  await w.press(LogicalKeyboardKey.enter);
  await pumpUntil(t, () => posts.isNotEmpty);
  expect(find.text('lookingUpSiteTags'.tr), findsOneWidget);
  expect(row('artist', 'slate'), findsOneWidget);

  await t.tap(w.input);
  const draft = 'title:"Field notes" ~riveX language:english';
  final caret = draft.indexOf('X');
  t.testTextInput.updateEditingValue(TextEditingValue(text: draft, selection: TextSelection.collapsed(offset: caret)));
  await pumpUntil(t, () => row('artist', 'river map').evaluate().isNotEmpty);
  oldReply.complete();
  await pumpOperation(t, oldReplySent.future);
  await w.frames();
  await w.click(lookup);
  await pumpUntil(t, () => find.text('siteTagsChecked'.tr).evaluate().isNotEmpty);
  expect(posts, ['sl', 'rive']);
  expect(row('group', 'old result'), findsNothing);
  expect(row('artist', 'river map'), findsOneWidget);
  expect(find.descendant(of: row('artist', 'river map'), matching: find.text('~河图', findRichText: true)), findsOneWidget);
  expect(row('group', 'river map'), findsOneWidget);
  expect(find.descendant(of: row('artist', 'river map'), matching: find.byTooltip('originalSearchTag'.tr)), findsNothing);
  final originalTag = find.descendant(of: row('artist', rawKey.toLowerCase()), matching: find.byTooltip('originalSearchTag'.tr));
  await t.ensureVisible(originalTag);
  await w.click(originalTag);
  final editorLink = find.text('openTagTranslationEditor'.tr);
  await pumpUntil(t, () => editorLink.evaluate().isNotEmpty);
  expect(opened, isEmpty);
  String? copied;
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied = call.arguments['text'] as String;
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  final copy = find.text('copyOriginalTagKey'.tr);
  await t.ensureVisible(copy);
  await w.click(copy);
  expect(copied, rawKey);
  expect(opened, isEmpty);
  await t.ensureVisible(editorLink);
  await pumpUntil(t, () => editorLink.hitTestable().evaluate().isNotEmpty);
  await w.click(editorLink);
  await pumpUntil(t, () => opened.isNotEmpty);
  final url = opened.single;
  expect((url.origin, url.path, url.fragment), ('https://ehtt.vercel.app', '/edit/artist/*new', ''));
  expect(url.queryParameters, {'namespace': 'artist', 'raw': rawKey});
  await t.ensureVisible(originalTag);
  await w.click(originalTag);
  expect(t.widget<EditableText>(w.input).controller.text, draft);
  await t.ensureVisible(row('group', 'river folio'));
  await w.click(row('group', 'river folio'));
  final editor = t.widget<EditableText>(w.input).controller;
  expect(editor.text, r'title:"Field notes" ~group:"river folio$" language:english');
  expect(editor.selection.extentOffset, editor.text.indexOf('language:english'));

  await t.enterText(w.input, 'plate');
  await pumpUntil(t, () => tags.hasMoreLocal);
  expect(tags.matches.length, w.wide ? 3 : 100);
  await w.click(lookup);
  await pumpUntil(t, () => find.text('siteTagLookupFailed'.tr).evaluate().isNotEmpty);
  await w.click(find.byKey(const ValueKey('macos-tag-namespace-priority')));
  final group = find.widgetWithText(ChoiceChip, 'group'.tr);
  await t.ensureVisible(group);
  Focus.of(t.element(find.descendant(of: group, matching: find.text('group'.tr)))).requestFocus();
  await w.frames();
  await w.press(LogicalKeyboardKey.space);
  expect(tags.matches.first.match.tagData.namespace, 'group');
  expect(row('group', 'plate studio'), findsOneWidget);
  final saved = await pumpOperation(t, localConfigService.read(configKey: ConfigEnum.preferenceSetting));
  expect(jsonDecode(saved!)['tagSuggestionNamespacePriorities'], ['group']);
  final reopened = PreferenceSetting()..applyBeanConfig(saved);
  expect(reopened.tagSuggestionNamespacePriorities.value, [EHNamespace.group]);

  final before = tags.matches.map((row) => row.match.tagData).toSet();
  final more = find.text('moreSuggestedLocalTags'.tr);
  final scrollable = Scrollable.of(t.element(lookup)).position;
  scrollable.jumpTo(scrollable.maxScrollExtent);
  await w.frames();
  await t.ensureVisible(more);
  await w.click(more);
  final added = tags.matches.firstWhere((row) => !before.contains(row.match.tagData)).match.tagData;
  final addedRow = row(added.namespace, added.key);
  await t.ensureVisible(addedRow);
  await w.click(addedRow);
  final selected = '${added.namespace}:"${added.key}\$"';
  expect(editor.text.trim(), selected);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await pumpUntil(t, () => w.requests.isNotEmpty && w.logic.state.galleries.isNotEmpty);
  await w.frames();
  expect(w.requests, [{'f_search': selected, 'f_cats': '0'}]);
  await w.click(w.input);
  await t.enterText(w.input, 'plate');
  await pumpUntil(t, () => row('group', 'plate studio').evaluate().isNotEmpty);
  expect(tags.matches.first.match.tagData.namespace, 'group');
  expect(posts, ['sl', 'rive', 'plate']);
}

const _manual = r'title:"Field Notes" -group:"hand drawn$"';
const _selectedTerms = r'-artist:"paper 52$" group:"paper 52$"';
const _editedTerms = r'-artist:"paper 52$" ~group:"paper 52$"';

Finder _field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label.tr);

Future<void> _selectLibraryTerms(_Window w) async {
  final t = w.t;
  final browser = find.byType(SearchTagLibraryDialog);
  final open = find.widgetWithText(TextButton, 'browseLocalSearchTags'.tr);
  await t.ensureVisible(open);
  await w.click(open);
  await pumpUntil(t, () => find.text('searchTagLibraryNotInstalled'.trParams({'setting': 'enableTagZHTranslation'.tr})).evaluate().isNotEmpty);
  await w.press(LogicalKeyboardKey.escape);
  expect(browser, findsNothing);
  expect(find.byType(EHSearchConfigDialog), findsOneWidget);

  await pumpOperation(
      t,
      appDb.batch((batch) => batch.insertAll(appDb.tag, [
            for (var i = 0; i < 53; i++) TagData(namespace: 'artist', key: 'paper ${i.toString().padLeft(2, '0')}'),
            const TagData(namespace: 'artist', key: 'river view'),
            const TagData(namespace: 'group', key: 'paper 52', tagName: '纸张'),
          ])));
  await w.click(open);
  Finder row(String ns, String text) => find.byKey(ValueKey((namespace: ns, key: text)));
  await pumpUntil(t, () => row('artist', 'paper 00').evaluate().isNotEmpty);
  final list = t.widget<CustomScrollView>(find.descendant(of: browser, matching: find.byType(CustomScrollView))).controller!;
  list.jumpTo(list.position.maxScrollExtent);
  await w.frames();
  final more = find.text('moreLocalSearchTags'.tr);
  await t.ensureVisible(more);
  await w.click(more);
  await pumpUntil(t, () => more.evaluate().isEmpty);
  list.jumpTo(list.position.maxScrollExtent);
  await w.frames();
  await w.click(row('artist', 'paper 52'));
  list.jumpTo(0);
  await w.frames();
  await w.click(find.descendant(of: browser, matching: find.byType(DropdownButton<String>)));
  await w.click(find.text('group'.tr).hitTestable().last);

  final search = find.descendant(of: browser, matching: find.byType(TextField));
  await t.enterText(search, 'no such paper');
  await pumpUntil(t, () => find.text('noLocalSearchTags'.tr).evaluate().isNotEmpty);
  await t.tap(search);
  const partial = TextEditingValue(text: '纸zh', selection: TextSelection.collapsed(offset: 3), composing: TextRange(start: 1, end: 3));
  t.testTextInput.updateEditingValue(partial);
  await t.pump();
  expect(t.widget<TextField>(search).controller!.value, partial);
  await w.press(LogicalKeyboardKey.escape);
  expect(t.widget<TextField>(search).controller!.value, partial);
  await t.enterText(search, '纸张');
  await pumpUntil(t, () => row('group', 'paper 52').evaluate().isNotEmpty);
  await w.click(row('group', 'paper 52'));
  await w.click(find.text('addSearchTagsCount'.trParams({'count': '2'})));
  expect(browser, findsNothing);
  expect(find.byType(InputChip), findsNWidgets(2));
}

Future<void> _changeCondition(_Window w, int index, String label) async {
  final chip = find.byType(InputChip).at(index);
  await w.t.ensureVisible(chip);
  await w.click(chip);
  await w.click(find.widgetWithText(MenuItemButton, label));
}

Future<void> _searchWithTags(_Window w) async {
  final t = w.t;
  w.site.searchPage = (request) {
    final p = request.uri.queryParameters;
    if (p['f_search'] != null) {
      w.requests.add(p);
    }
    return p['next'] == '72' ? w.page(w.range(73, 36), previous: '36') : w.page(w.range(10, 36), next: '72');
  };
  final filter = w.wide ? w.key('macos-search-filter') : find.byIcon(Icons.filter_alt_outlined).hitTestable();
  final confirm = find.descendant(of: find.byType(EHSearchConfigDialog), matching: find.byTooltip('OK'.tr));
  Future<void> action(Finder item) async {
    await w.click(w.menu);
    await t.ensureVisible(item);
    await w.click(item);
  }

  Future<void> results(int n) async {
    await pumpUntil(t, () => w.requests.length >= n && w.logic.state.loadingState != LoadingState.loading && w.logic.state.galleries.isNotEmpty);
    await w.frames();
    expect(w.requests, hasLength(n));
  }

  await w.click(find.byIcon(Icons.search).hitTestable().first);
  await t.tap(w.input);
  const composingTitle = TextEditingValue(text: '纸zh', selection: TextSelection.collapsed(offset: 3), composing: TextRange(start: 1, end: 3));
  t.testTextInput.updateEditingValue(composingTitle);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pump();
  expect(t.widget<EditableText>(w.input).controller.value, composingTitle);
  expect(w.requests, isEmpty);
  await t.enterText(w.input, _manual);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await results(1);
  await w.click(filter);
  final firstRequestCount = w.site.requests.length;
  await _selectLibraryTerms(w);
  await _changeCondition(w, 0, "${'excludeSearchTag'.tr} (-)");

  // Keyboard selection replaces the active term. Enter during composition leaves the editor alone.
  preferenceSetting.enableTagZHTranslation.value = true;
  tagTranslationService.timeStamp.value = 'fixture';
  final keyword = _field('keyword');
  await t.ensureVisible(keyword);
  await w.frames();
  await t.tap(keyword);
  final typedOperator = w.wide ? '~' : '-';
  final tail = w.wide ? '' : ' atlas';
  final draft = '$_manual ${typedOperator}riv${w.wide ? '' : 'X'}$tail';
  final caret = draft.indexOf('riv') + 3;
  final selection = TextSelection.collapsed(offset: caret);
  final composition = TextEditingValue(text: draft, selection: selection, composing: TextRange(start: caret - 3, end: caret));
  t.testTextInput.updateEditingValue(composition);
  await t.testTextInput.receiveAction(TextInputAction.done);
  await w.frames();
  expect(t.widget<TextField>(keyword).controller!.value, composition);
  t.testTextInput.updateEditingValue(TextEditingValue(text: draft, selection: selection));
  await pumpUntil(t, () => find.byKey(const ValueKey('macos-search-tag-artist:river view')).evaluate().isNotEmpty);
  await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await w.press(LogicalKeyboardKey.enter);
  final remaining = '$_manual $tail';
  expect(t.widget<TextField>(keyword).controller!.value, TextEditingValue(text: remaining, selection: const TextSelection.collapsed(offset: _manual.length + 1)));
  expect(w.site.requests, hasLength(firstRequestCount));
  final ai = find.byKey(const ValueKey('macos-exclude-ai-generated'));
  await t.ensureVisible(ai);
  await w.click(ai);
  expect(t.widget<SwitchListTile>(ai).value, isTrue);
  await w.click(ai);
  expect(t.widget<SwitchListTile>(ai).value, isFalse);
  expect(t.widget<TextField>(keyword).controller!.text, remaining);
  final manualExclusion = '$remaining  -O:ai_generated\$';
  await t.enterText(keyword, manualExclusion);
  await w.frames();
  expect(t.widget<SwitchListTile>(ai).value, isTrue);
  expect(t.widget<SwitchListTile>(ai).onChanged, isNull);
  expect(t.widget<TextField>(keyword).controller!.text, manualExclusion);
  await t.enterText(keyword, remaining);
  await w.frames();
  expect(t.widget<SwitchListTile>(ai).onChanged, isNotNull);
  await Scrollable.ensureVisible(t.element(ai), alignment: .5);
  await t.pump();
  await w.click(ai);
  expect(t.widget<SwitchListTile>(ai).value, isTrue);
  await w.click(confirm);
  await results(2);
  final suggested = typedOperator + r'artist:"river view$"';
  const exclusion = r'-other:"ai generated$"';
  final original = '$remaining $_selectedTerms $suggested $exclusion';
  final edited = '$remaining $_editedTerms $suggested $exclusion';
  expect(w.requests.last['f_search'], original);
  expect(w.wide ? find.text('-${'artist'.tr}:paper 52') : find.textContaining(r'-artist:"paper 52$"'), findsWidgets);

  const name = 'Field archive';
  final beforeSave = w.site.requests.length;
  await w.saveQuickSearch(name);
  if (w.wide) {
    await action(find.byKey(const ValueKey('macos-search-manage')));
  } else {
    await w.click(find.byTooltip('quickSearch'.tr));
  }
  final preset = find.widgetWithText(ListTile, name).hitTestable();
  await pumpUntil(t, () => preset.evaluate().isNotEmpty);
  expect(quickSearchService.quickSearchConfigs[name]!.toQueryParameters()['f_search'], original);
  await w.click(find.descendant(of: preset, matching: find.byTooltip('edit'.tr)));
  await _changeCondition(w, 1, "${'anySearchTag'.tr} (~)");
  await w.click(confirm);
  await pumpUntil(t, () => quickSearchService.quickSearchConfigs[name]!.toQueryParameters()['f_search'] == edited);
  final saved = await pumpOperation(t, localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch));
  expect(w.site.requests, hasLength(beforeSave));
  await w.click(preset);
  await results(3);
  expect(w.requests.last['f_search'], edited);
  await w.move(true);
  await results(4);
  expect(w.requests.last['next'], '72');

  final pause = find.byKey(const ValueKey('search-suspend-filters'));
  final expunged = find.byKey(const ValueKey('search-expunged-only'));
  await action(pause);
  await results(5);
  expect(w.requests.last, {'f_cats': '0', 'f_search': remaining.trim()});
  final beforeCancel = w.site.requests.length;
  Future<LocalConfigSnapshot?> defaults() => pumpOperation(
      t,
      localConfigService.readSnapshot(
        configKey: ConfigEnum.searchConfig,
        subConfigKey: SearchPageLogicMixin.searchPageConfigKey,
      ));
  final originalDefaults = await defaults();
  await w.click(w.wide ? filter : find.byIcon(Icons.filter_alt_off_outlined).hitTestable());
  await t.enterText(_field('keyword'), 'unsubmitted');
  await w.frames();
  await w.click(find.descendant(of: find.byType(EHSearchConfigDialog), matching: find.byTooltip('cancel'.tr)));
  expect(w.logic.searchFiltersSuspended, isTrue);
  expect(w.site.requests, hasLength(beforeCancel));
  expect(await defaults(), originalDefaults);

  await action(expunged);
  await results(6);
  expect(w.requests.last, {'f_cats': '0', 'f_search': remaining.trim(), 'f_sh': 'on'});
  await action(expunged);
  await results(7);
  await action(pause);
  await results(8);
  expect(w.requests.last, {'f_cats': '0', 'f_search': edited});
  final beforeUnchanged = w.site.requests.length;
  await w.click(filter);
  await w.click(confirm);
  expect(w.site.requests, hasLength(beforeUnchanged));

  // Applying the temporary shortcut over an existing f_sh must keep both its filter and its current page.
  await w.click(filter);
  final alreadyExpunged = find.descendant(of: find.widgetWithText(ListTile, 'onlySearchExpungedGalleries'.tr), matching: find.byType(Switch));
  await t.ensureVisible(alreadyExpunged);
  await w.frames();
  await w.click(alreadyExpunged);
  await w.click(confirm);
  await results(9);
  final firstGallery = w.logic.state.galleries.first;
  final cursor = w.logic.state.nextGid;
  final beforeShortcut = w.site.requests.length;
  await w.click(w.menu);
  expect(find.text('enabledInSearchFilters'.tr), findsOneWidget);
  await w.click(expunged);
  expect(w.logic.searchExpungedOnly, isTrue);
  await action(expunged);
  expect(w.logic.searchExpungedOnly, isFalse);
  expect(w.logic.state.searchConfig.onlySearchExpungedGalleries, isTrue);
  expect(w.logic.state.galleries.first, same(firstGallery));
  expect(w.logic.state.nextGid, cursor);
  expect(w.site.requests, hasLength(beforeShortcut));
  await w.click(filter);
  await Scrollable.ensureVisible(t.element(ai), alignment: .5);
  await w.frames();
  expect(t.widget<SwitchListTile>(ai).value, isTrue);
  await w.click(ai.hitTestable());
  await w.click(confirm);
  await results(10);
  expect(w.requests.last['f_search'], '$remaining $_editedTerms $suggested');
  expect(w.logic.state.searchConfig.keyword, remaining);
  expect(quickSearchService.quickSearchConfigs[name]!.toQueryParameters()['f_search'], edited);
  expect(await pumpOperation(t, localConfigService.readSnapshot(configKey: ConfigEnum.quickSearch)), saved);
  expect(t.takeException(), isNull);
}

class _Window {
  _Window(this.t, {required this.wide, required this.oldest});
  final WidgetTester t;
  final bool wide;
  final bool oldest;
  late final GallerySelectionFixture fixture;
  late final FavoriteBrowseSite site;
  final requests = <Map<String, String>>[];
  Completer<void>? hold;
  bool failNext = false;
  bool failPrevious = false;
  late final config = SearchConfig(keyword: 'Paper', publishDateOrder: oldest ? PublishDateOrder.oldestFirst : PublishDateOrder.newestFirst);
  String get after => oldest ? 'prev' : 'next';
  String get before => oldest ? 'next' : 'prev';
  SearchPageLogicMixin get logic => wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
  Finder key(String name) => find.byKey(ValueKey(name), skipOffstage: false).hitTestable();
  Finder get input => find.byType(EditableText).hitTestable().first;
  Finder get menu => key(wide ? 'macos-search-more' : 'search-position-menu');
  ScrollController get scroll => logic.state.scrollController;

  String page(Iterable<int> ids, {String? previous, String? next, String? last}) {
    final rows = oldest ? ids.toList().reversed : ids;
    final raw = favoritePageHtml(
      [for (final gid in rows) (gid, 'Paper $gid', 'Manga')],
      prev: oldest ? next : previous,
      next: oldest ? previous : next,
    ).replaceAll('/favorites.php?', '/?');
    return last == null ? raw : '$raw<a id="ulast" href="/?prev=$last">Last</a>';
  }

  Iterable<int> range(int start, int count) => Iterable.generate(count, (i) => start + i);

  Future<void> mount({bool allowEx = false, Locale locale = const Locale('en', 'US')}) async {
    fixture = (await t.runAsync(GallerySelectionFixture.create))!;
    addTearDown(fixture.close);
    site = (await t.runAsync(() => FavoriteBrowseSite.start(allowEx: allowEx)))!;
    addTearDown(site.close);
    final oldDownloads = galleryDownloadService, oldProgress = readProgressService, oldQuick = quickSearchService, oldHistory = searchHistoryService;
    final oldStyle = styleSetting, oldPrefs = preferenceSetting, oldAdvanced = advancedSetting, oldToast = FToast().context;
    addTearDown(() {
      t.view.reset();
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      quickSearchService = oldQuick;
      searchHistoryService = oldHistory;
      styleSetting = oldStyle;
      preferenceSetting = oldPrefs;
      advancedSetting = oldAdvanced;
      FToast().context = oldToast;
      leftRouting = Routing();
      rightRouting = Routing();
    });
    site
      ..ranklist = fixtureRanklistHtml(RanklistType.day, 0, 1, [(1, 'Daily paper', 'english')])
      ..popular = page(range(20, 2))
      ..detail = ((gallery) => detailPageHtml(gallery, pages: 20))
      ..searchPage = (request) async {
        final p = request.uri.queryParameters;
        if (p['f_search'] == null) {
          return page(range(3000, 72));
        }
        requests.add(p);
        if (p['f_search'] == 'Empty') {
          return page([]);
        }
        if (p['f_search'] == 'Gap') {
          return p[after] == '901' ? page([5000]) : page([], next: '901');
        }
        if (p['f_search'] != 'Paper') {
          return page(range(4000, 36));
        }
        if (p['seek'] != null) {
          return page(range(200, 36), previous: '111', next: '333');
        }
        if (p[before] == '111') {
          if (failPrevious) {
            failPrevious = false;
            request.response.statusCode = HttpStatus.serviceUnavailable;
            return '';
          }
          return page([...range(100, 36), 200], next: '222');
        }
        if (p[after] == '222') {
          await hold?.future;
          return page([135, ...range(200, 36)], previous: '111', next: '333');
        }
        if (p[after] == '333') {
          if (failNext) {
            failNext = false;
            if (oldest) {
              return '<form><input type="password"></form>';
            }
            request.response.statusCode = HttpStatus.serviceUnavailable;
            return '';
          }
          return page([235], previous: '222', next: '444');
        }
        if (p[after] == '444') {
          return page([900], previous: '333', next: '555');
        }
        if (p[after] == '555') {
          return page([], previous: '444');
        }
        if (p['prev'] == '999' || !oldest) {
          return page(range(100, 36), next: '222');
        }
        return page([999], previous: '222', last: '999');
      };
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(wide ? 1240 : 380, 800);
    styleSetting = StyleSetting()
      ..layout.value = LayoutMode.desktop
      ..listMode.value = ListMode.listWithoutTags;
    preferenceSetting = PreferenceSetting()..simpleDashboardMode.value = !wide && oldest;
    advancedSetting = AdvancedSetting()
      ..inNoImageMode.value = true
      ..enableCheckClipboard.value = false;
    galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
    Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    readProgressService = Get.put(ReadProgressService(), permanent: true);
    quickSearchService = QuickSearchService();
    searchHistoryService = SearchHistoryService();
    await pumpOperation(t, quickSearchService.initBean());
    await pumpOperation(t, searchHistoryService.initBean());
    await pumpOperation(t, quickSearchService.addQuickSearch('Paper', config));
    await t.pumpWidget(GetMaterialApp(
        initialRoute: Routes.home,
        getPages: Routes.pages,
        navigatorObservers: [FullScreenPageObserver()],
        translations: LocaleText(),
        locale: locale,
        supportedLocales: [locale],
        localizationsDelegates: GlobalMaterialLocalizations.delegates));
    await frames();
    expect(styleSetting.actualLayout, wide ? LayoutMode.desktop : LayoutMode.mobileV2);
  }

  Future<void> frames() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> click(Finder f) async {
    await t.tap(f);
    await frames();
  }

  Future<void> saveQuickSearch(String name) async {
    await click(menu);
    final save = wide ? find.byKey(const ValueKey('macos-search-save')) : find.text('saveAsQuickSearch'.tr);
    await t.ensureVisible(save);
    await click(save);
    await t.enterText(wide ? key('macos-search-save-name') : _field('quickSearchName'), name);
    await click(wide ? key('macos-search-save-confirm') : _confirmFilter);
    await pumpUntil(t, () => quickSearchService.quickSearchConfigs.containsKey(name));
  }

  Future<void> press(LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await frames();
  }

  Future<void> wheel(ScrollController c, double dy) async {
    final view = find.byWidgetPredicate((w) => w is CustomScrollView && w.controller == c);
    final rect = t.getRect(view);
    await t.sendEventToBinding(PointerScrollEvent(position: rect.topLeft + Offset(rect.width * .3, rect.height * .25), scrollDelta: Offset(0, dy)));
    await frames();
  }

  Future<void> screenKeys(ScrollController c, String where, {double fraction = 1}) async {
    final start = c.offset;
    final height = c.position.viewportDimension;
    final count = requests.length;
    await press(LogicalKeyboardKey.pageDown);
    expect(c.offset, closeTo(start + height * fraction, 1), reason: '$where down; focus ${FocusManager.instance.primaryFocus}');
    await press(LogicalKeyboardKey.pageUp);
    expect(c.offset, closeTo(start, 1), reason: '$where up');
    expect(requests, hasLength(count));
  }

  List<FocusNode> inside(ScrollController c) => FocusManager.instance.rootScope.traversalDescendants
      .where((node) => node.context != null && Scrollable.maybeOf(node.context!)?.position == c.position)
      .toList();

  Future<void> exerciseHome() async {
    final c = wide
        ? Get.find<GalleryPageLogic>().state.scrollController
        : oldest
            ? Get.find<SimpleDashboardPageLogic>().state.scrollController
            : Get.find<DashboardPageLogic>().state.scrollController;
    await pumpUntil(t, () => c.hasClients && c.position.maxScrollExtent > 2500);
    await frames();
    await screenKeys(c, 'home');
    await press(LogicalKeyboardKey.pageUp);
    expect(c.offset, 0);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(LogicalKeyboardKey.pageDown);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(c.offset, 0);
    await wheel(c, 100);
    expect(c.offset, greaterThan(0));
    await screenKeys(c, 'home after wheel');
    if (!wide && !oldest) {
      final child = inside(c).first;
      child.requestFocus();
      await frames();
      await screenKeys(c, 'focused dashboard child', fraction: .8);
      expect(child.hasPrimaryFocus, isTrue);
    }
  }

  Future<void> search() async {
    if (oldest) {
      styleSetting.crossAxisCountInWaterFallFlow.value = 2;
      styleSetting.listMode.value = ListMode.waterfallFlowSmall;
    }
    if (oldest) {
      await click(wide ? key('home-quick-search') : find.byTooltip('quickSearch'.tr).hitTestable().first);
      await click(find.widgetWithText(ListTile, 'Paper').hitTestable());
    } else {
      await click(find.byIcon(Icons.search).hitTestable().first);
      await t.enterText(input, 'Paper');
      await t.testTextInput.receiveAction(TextInputAction.search);
    }
    await pumpUntil(t, () => logic.state.galleries.length == 36);
    await frames();
    expect(requests, hasLength(oldest ? 2 : 1));
    expect(logic.state.galleries.first.gid, 100);
    await screenKeys(scroll, 'search after submit');
    await wheel(scroll, 100);
    await screenKeys(scroll, 'search after wheel');
    // Stay in the same layout and use the resized viewport on the next key press.
    t.view.physicalSize = Size(wide ? 1240 : 380, 670);
    await frames();
    await screenKeys(scroll, 'resized search');
    final selection = key('gallery-download-select');
    await click(selection);
    final row = logic.state.galleryViewport.visibleGalleries
        .map((g) => key('gallery-download-row-${logic.state.galleries.indexOf(g)}-${g.gid}'))
        .firstWhere((f) => f.evaluate().isNotEmpty);
    await click(row);
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    await screenKeys(scroll, 'selection');
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(selection, findsOneWidget);
  }

  Future<void> move(bool forward, {bool keyboard = false}) async {
    await click(menu);
    final item = key(forward ? 'search-next-page' : 'search-previous-page');
    expect(t.widget<PopupMenuItem<VoidCallback>>(item).enabled, isTrue);
    if (keyboard) {
      final node = FocusManager.instance.rootScope.traversalDescendants
          .firstWhere((node) => node.context?.findAncestorWidgetOfExactType<PopupMenuItem<VoidCallback>>()?.key == t.widget(item).key);
      node.requestFocus();
      await frames();
      await press(LogicalKeyboardKey.enter);
    } else {
      await click(item);
    }
  }

  Future<void> disabled(bool forward) async {
    await click(menu);
    expect(t.widget<PopupMenuItem<VoidCallback>>(key(forward ? 'search-next-page' : 'search-previous-page')).enabled, isFalse,
        reason: 'anchor=${logic.visiblePageAnchor?.gallery?.gid}, cursor=${logic.state.nextGid}');
    Navigator.of(t.element(key(forward ? 'search-next-page' : 'search-previous-page'))).pop();
    await frames();
  }

  Future<void> landed(int gid) async {
    await pumpUntil(t, () => logic.visiblePageAnchor?.gallery?.gid == gid);
    await frames();
    final row = logic.state.galleries.singleWhere((item) => item.gid == gid);
    final card = cards(row);
    final viewport = find.byWidgetPredicate((w) => w is CustomScrollView && w.controller == scroll);
    expect(t.getRect(card).overlaps(t.getRect(viewport)), isTrue, reason: 'gid $gid, card ${t.getRect(card)}, viewport ${t.getRect(viewport)}');
  }

  Finder cards(Gallery row) =>
      find.byWidgetPredicate((w) => (w is EHGalleryListCard && identical(w.gallery, row)) || (w is EHGalleryWaterFlowCard && identical(w.gallery, row)),
          skipOffstage: false);

  Future<void> exerciseResults() async {
    await disabled(false);
    final initial = requests.length;
    hold = Completer<void>();
    await move(true, keyboard: !wide);
    await pumpUntil(t, () => requests.length > initial);
    await disabled(true);
    expect(requests, hasLength(initial + 1));
    if (wide && !oldest) {
      await wheel(scroll, 60);
      final userOffset = scroll.offset;
      hold!.complete();
      hold = null;
      await pumpUntil(t, () => logic.state.galleries.length == 72);
      await frames();
      expect(scroll.offset, userOffset);
      await move(true);
    } else {
      hold!.complete();
      hold = null;
    }
    await landed(200);
    expect(requests.skip(initial).map((p) => p[after]), ['222']);
    expect(logic.state.galleries, hasLength(72));
    final second = scroll.offset;
    await move(false, keyboard: wide);
    await landed(100);
    expect(scroll.offset, lessThan(second));
    await move(true);
    await landed(200);
    expect(requests, hasLength(initial + 1));
    failNext = true;
    await move(true);
    await pumpUntil(t, () => logic.state.loadingState == LoadingState.error);
    expect(requests.last[after], '333');
    await move(true);
    await pumpUntil(t, () => logic.state.nextGid == '444');
    expect(requests, hasLength(initial + 3));
    expect(logic.state.galleries, hasLength(72));
    await move(true);
    await landed(900);
    await t.pump(const Duration(seconds: 5));
    await frames();
    expect(requests, hasLength(initial + 4));
    if (wide) {
      await move(true);
    } else {
      await wheel(scroll, 100);
    }
    await pumpUntil(t, () => logic.state.nextGid == null);
    await disabled(true);
    expect(requests.skip(initial).map((p) => p[after]), ['222', '333', '333', '444', '555']);
    expect(logic.state.galleries.length, 73);
    await move(false);
    await landed(200);
    final old = logic.visiblePageAnchor!;
    await pumpOperation(t, logic.jumpPage(DateTime(2024, 5, 12)));
    await frames();
    expect(requests.last['seek'], '2024-05-12');
    expect(logic.canMoveSearchPage(old, forward: true), isFalse);
    if (oldest) {
      failPrevious = true;
      final count = requests.length;
      await move(false);
      await pumpUntil(t, () => requests.length == count + 1 && logic.state.loadingState != LoadingState.loading);
      expect(logic.state.firstGalleryIndex, 0);
      expect(logic.state.prevGid, '111');
    }
    await move(false);
    await landed(100);
    expect(requests.last[before], '111');
    expect(logic.state.firstGalleryIndex, -36);
    await move(true);
    await landed(200);
    await move(false);
    await landed(100);
    await disabled(false);
  }

  Future<void> exerciseFocusAndDeparture() async {
    final source = logic;
    final start = scroll.offset;
    final count = requests.length;
    await click(input);
    const draft = TextEditingValue(text: 'Paper', selection: TextSelection.collapsed(offset: 5), composing: TextRange(start: 2, end: 5));
    t.testTextInput.updateEditingValue(draft);
    await frames();
    await press(LogicalKeyboardKey.pageDown);
    await press(LogicalKeyboardKey.pageUp);
    final edit = t.widget<EditableText>(input);
    expect(edit.focusNode.hasFocus, isTrue);
    expect(edit.controller.value.text, draft.text);
    expect(edit.controller.value.composing, draft.composing);
    if (wide) {
      expect(scroll.offset, start);
    }
    t.testTextInput.updateEditingValue(draft.copyWith(composing: TextRange.empty));
    await frames();
    if (wide) {
      await press(LogicalKeyboardKey.arrowDown);
      expect(edit.focusNode.hasFocus, isFalse);
      expect(key('macos-search-panel'), findsOneWidget);
      await press(LogicalKeyboardKey.pageDown);
      await press(LogicalKeyboardKey.pageUp);
      expect(scroll.offset, start);
      await press(LogicalKeyboardKey.escape);
    } else {
      final suggestion = find.byKey(const PageStorageKey('suggestionBody')).hitTestable();
      expect(suggestion, findsOneWidget);
      final suggestionOffset = scroll.offset;
      await press(LogicalKeyboardKey.pageDown);
      expect(scroll.offset, suggestionOffset);
      final suggestionFocus = inside(scroll).first;
      suggestionFocus.requestFocus();
      await frames();
      await press(LogicalKeyboardKey.pageDown);
      await press(LogicalKeyboardKey.pageUp);
      expect(suggestionFocus.hasPrimaryFocus, isTrue);
      expect(suggestion, findsOneWidget);
    }
    expect(requests, hasLength(count));
    await click(input);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(t, () => requests.length > count && source.state.galleries.firstOrNull?.gid == 100 && source.state.galleries.length == 36);
    await frames();
    if (wide) {
      final row = source.state.galleryViewport.visibleGalleries.firstWhere((row) => cards(row).hitTestable().evaluate().isNotEmpty);
      await click(cards(row).hitTestable());
      await pumpUntil(t, () => DetailsPageLogic.current?.state.galleryDetails != null);
      await frames();
      expect(rightRouting.current, Routes.details);
      final right = DetailsPageLogic.current!.state.scrollController;
      final leftBefore = scroll.offset;
      await press(LogicalKeyboardKey.pageDown);
      expect(scroll.offset, leftBefore);
      right.jumpTo(0);
      await frames();
      final rightFocus = inside(right).first;
      rightFocus.requestFocus();
      await frames();
      await screenKeys(right, 'focused details', fraction: .8);
      expect(scroll.offset, leftBefore);
      backRoute(currentRoute: Routes.details);
      await frames();
    }
    final old = source.visiblePageAnchor!;
    final initial = requests.length;
    hold = Completer<void>();
    await move(true);
    await pumpUntil(t, () => requests.length == initial + 1);
    if (!oldest) {
      await t.enterText(input, 'Ink');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await frames();
    } else if (wide) {
      await click(find.byIcon(Icons.home_outlined).hitTestable().first);
    } else {
      await click(find.widgetWithIcon(IconButton, Icons.arrow_back).hitTestable());
    }
    hold!.complete();
    hold = null;
    if (!oldest) {
      await pumpUntil(t, () => logic.state.galleries.firstOrNull?.gid == 4000);
      expect(logic.state.galleries[old.position].gid, isNot(old.gallery!.gid));
      expect(source.canMoveSearchPage(old, forward: true), isFalse);
      expect(requests.skip(initial).map((p) => p['f_search']), ['Paper', 'Ink']);
      expect(scroll.offset, 0);
      await t.enterText(input, 'Empty');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntil(t, () => logic.state.loadingState == LoadingState.noData);
      await frames();
      await disabled(false);
      await disabled(true);
      expect(requests.last['f_search'], 'Empty');
      final emptyStart = requests.length;
      await t.enterText(input, 'Gap');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntil(t, () => logic.state.nextGid == '901');
      await frames();
      await disabled(false);
      await move(true);
      await landed(5000);
      await disabled(true);
      expect(requests.skip(emptyStart).map((p) => p[after]), [null, '901']);
    } else {
      await pumpUntil(t, () => source.isClosed || source.state.loadingState != LoadingState.loading);
      expect(requests.skip(initial).map((p) => p[after]), ['222']);
      if (wide) {
        expect(source.state.scrollController.offset, 0);
      }
    }
    final end = requests.length;
    await t.pump(const Duration(seconds: 5));
    expect(requests, hasLength(end));
  }

  Future<void> close() async {
    if (hold?.isCompleted == false) {
      hold!.complete();
    }
    await t.pumpWidget(const SizedBox.shrink());
    await pumpOperation(t, site.close());
    await pumpOperation(t, fixture.close());
    await t.pump(const Duration(seconds: 6));
  }
}
