import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_category_tag.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';

const _platforms = TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android});

Finder get _tags => find.byType(EHGalleryCategoryTag);
Finder get _keyword => find.descendant(of: find.byKey(const ValueKey('search-config-keyword')), matching: find.byType(TextField));
Finder get _pages => find.byType(CupertinoTextField);

TextEditingController _page(WidgetTester t, int index) => t.widget<CupertinoTextField>(_pages.at(index)).controller!;

Iterable<String> _enabled(WidgetTester t) => t.widgetList<EHGalleryCategoryTag>(_tags).where((tag) => tag.enabled).map((tag) => tag.category);

double _contrast(Color foreground, Color background) {
  final text = Color.alphaBlend(foreground, background).computeLuminance() + 0.05;
  final fill = background.computeLuminance() + 0.05;
  return text > fill ? text / fill : fill / text;
}

void _checkTags(WidgetTester t, List<Color> colors, {required bool favorites}) {
  expect(_tags, findsNWidgets(colors.length));
  for (var i = 0; i < colors.length; i++) {
    final finder = _tags.at(i);
    final tag = t.widget<EHGalleryCategoryTag>(finder);
    final label = find.descendant(of: finder, matching: find.byType(Text));
    final container = t.widget<Container>(find.descendant(of: finder, matching: find.byType(Container)));
    final color = (container.decoration! as BoxDecoration).color!;
    if (tag.enabled) {
      expect(color, colors[i]);
    }
    final background = Color.alphaBlend(color, Theme.of(t.element(finder)).dialogTheme.backgroundColor!);
    final foreground = t.renderObject<RenderParagraph>(label).text.style!.color!;
    expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5), reason: tag.category);
    expect(
      t.getSemantics(label),
      isSemantics(
        label: tag.category,
        isButton: true,
        hasSelectedState: true,
        isSelected: tag.enabled,
        hasTapAction: true,
        hasLongPressAction: !favorites,
      ),
    );
  }
}

Future<void> _mount(
  WidgetTester t, {
  double width = 800,
  double scale = 1,
  Locale locale = const Locale('en', 'US'),
  Brightness brightness = Brightness.light,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 680);
  addTearDown(t.view.reset);
  await t.pumpWidget(GetMaterialApp(
    theme: ThemeConfig.theme(brightness == Brightness.dark ? UIConfig.defaultDarkThemeColor : UIConfig.defaultLightThemeColor, brightness),
    translations: LocaleText(),
    locale: locale,
    supportedLocales: [locale],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: const Scaffold(),
  ));
}

Future<Map<String, dynamic>?> _open(SearchConfig original, {String? name}) {
  return Get.dialog<Map<String, dynamic>>(EHSearchConfigDialog(
    type: name == null ? EHSearchConfigDialogType.filter : EHSearchConfigDialogType.add,
    currentSearch: true,
    quickSearchName: name,
    searchConfig: original,
  ));
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(target), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(target.hitTestable());
  await t.pumpAndSettle();
}

Future<SearchConfig> _confirm(WidgetTester t, Future<Map<String, dynamic>?> result) async {
  await _tap(t, find.byTooltip('OK'.tr));
  expect(find.byType(EHSearchConfigDialog), findsNothing);
  return (await result)!['searchConfig'] as SearchConfig;
}

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _DelayedTags tags;
  setUp(() {
    final previous = tagTranslationService;
    tags = _DelayedTags();
    tagTranslationService = tags;
    addTearDown(() => tagTranslationService = previous);
  });
  tearDown(Get.reset);

  for (final brightness in Brightness.values) {
    testWidgets('selected and unselected filters remain readable and actionable in ${brightness.name} mode', (t) async {
      await _mount(t, brightness: brightness);
      final result = _open(SearchConfig(), name: 'Colors');
      await t.pumpAndSettle();
      final colors = [for (final category in SearchCategory.values) UIConfig.galleryCategoryColor[category.name]!];
      _checkTags(t, colors, favorites: false);
      await t.longPress(_tags.first);
      await t.pump();
      await _tap(t, _tags.first);
      expect(_enabled(t), isEmpty);
      _checkTags(t, colors, favorites: false);
      await _tap(t, find.text('favorite'.tr));
      _checkTags(t, UIConfig.favoriteTagColor, favorites: true);
      await _tap(t, _tags.first);
      _checkTags(t, UIConfig.favoriteTagColor, favorites: true);
      await _tap(t, find.byTooltip('cancel'.tr));
      expect(await result, isNull);
    }, variant: mac);
  }

  for (final (width, scale, locale) in const [
    (280.0, 1.5, Locale('ru', 'RU')),
    (320.0, 1.25, Locale('zh', 'CN')),
    (900.0, 1.0, Locale('en', 'US')),
  ]) {
    testWidgets('filter title and controls stay centered and reachable at $width in $locale', (t) async {
      await _mount(t, width: width, scale: scale, locale: locale);
      final result = _open(SearchConfig(minimumRating: 4));
      await t.pumpAndSettle();
      final title = find.text('filter'.tr);
      expect(t.getCenter(title).dx, closeTo(width / 2, .5));
      final style = t.renderObject<RenderParagraph>(title).text.style!;
      expect(style.decoration, isNot(TextDecoration.underline));
      expect(_contrast(style.color!, Theme.of(t.element(title)).dialogTheme.backgroundColor!), greaterThanOrEqualTo(4.5));
      final close = find.byTooltip('cancel'.tr).hitTestable();
      final reset = find.byTooltip('reset'.tr).hitTestable();
      expect(t.getCenter(reset).dx - t.getCenter(close).dx, lessThanOrEqualTo(kMinInteractiveDimension));
      expect(t.getCenter(find.byTooltip('OK'.tr).hitTestable()).dx, greaterThan(width / 2));
      expect(t.getTopLeft(find.text('pagesBetween'.tr)).dx, closeTo(t.getTopLeft(find.text('minimumRating'.tr)).dx, .5));
      if (locale.languageCode == 'zh') {
        for (final key in ['onlySearchExpungedGalleries', 'onlyShowGalleriesWithTorrents']) {
          final paragraph = t.renderObject<RenderParagraph>(find.text(key.tr));
          final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: key.tr.length));
          expect(boxes.map((box) => box.top).toSet(), hasLength(1));
        }
      }
      await _tap(t, reset);
      expect((await _confirm(t, result)).minimumRating, 1);
    }, variant: mac);
  }

  testWidgets('each localized category toggles, long presses and right clicks in the original two-column order', (t) async {
    await _mount(t, width: 360, locale: const Locale('zh', 'CN'));
    final source = SearchConfig(keyword: 'paper');
    final result = _open(source);
    await t.pumpAndSettle();
    final names = SearchCategory.values.map((category) => category.name.tr).toList();
    expect(_enabled(t), names);
    for (var i = 0; i < names.length; i++) {
      if (i.isOdd) {
        final left = t.getCenter(_tags.at(i - 1));
        final right = t.getCenter(_tags.at(i));
        expect(left.dx, lessThan(right.dx));
        expect(left.dy, right.dy);
      }
      await t.longPress(_tags.at(i));
      await t.pump();
      expect(_enabled(t), [names[i]]);
      final next = (i + 1) % names.length;
      await t.tap(_tags.at(next));
      await t.pump();
      expect(_enabled(t), unorderedEquals([names[i], names[next]]));
      await t.tap(_tags.at(i), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await t.pump();
      expect(_enabled(t), [names[i]]);
    }
    final config = await _confirm(t, result);
    expect(config.toQueryParameters(), {'f_cats': 1022, 'f_search': 'paper'});
    expect(source.toQueryParameters(), {'f_cats': 0, 'f_search': 'paper'});
  }, variant: mac);

  testWidgets('page edits preserve the caret, composition and leading zeros through resize and filter changes', (t) async {
    await _mount(t);
    final source = SearchConfig(pageAtLeast: 5, pageAtMost: 50);
    final result = _open(source);
    await t.pumpAndSettle();
    final lower = _page(t, 0);
    final upper = _page(t, 1);
    expect([lower.text, upper.text], ['5', '50']);
    await t.ensureVisible(_pages.first);
    await t.showKeyboard(_pages.first);
    const editing = TextEditingValue(text: '0x12', selection: TextSelection.collapsed(offset: 2), composing: TextRange(start: 1, end: 2));
    t.testTextInput.updateEditingValue(editing);
    await t.pump();
    t.view.physicalSize = const Size(320, 560);
    await t.pumpAndSettle();
    expect(_page(t, 0), same(lower));
    expect(lower.value, editing);
    t.testTextInput.updateEditingValue(editing.copyWith(composing: TextRange.empty));
    await t.pump();
    expect(lower.value, const TextEditingValue(text: '012', selection: TextSelection.collapsed(offset: 1)));
    await t.enterText(_pages.last, '0p09');
    expect(upper.text, '009');
    t.testTextInput.updateEditingValue(const TextEditingValue(
      text: '0x09',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 1, end: 2),
    ));
    await t.pump();
    expect(upper.text, '0x09');
    await t.showKeyboard(_pages.first);
    expect(upper.text, '009');
    await _tap(t, _tags.at(1));
    expect(_page(t, 0), same(lower));
    expect(_page(t, 1), same(upper));
    expect([lower.text, upper.text], ['012', '009']);
    final edited = await _confirm(t, result);
    expect((edited.pageAtLeast, edited.pageAtMost), (12, 9));
    expect(edited.toQueryParameters(), {'f_cats': 4, 'f_spf': 12});
    expect((source.pageAtLeast, source.pageAtMost), (5, 50));
    expect(() => lower.addListener(() {}), throwsFlutterError);
    expect(() => upper.addListener(() {}), throwsFlutterError);
  }, variant: _platforms);

  testWidgets('reset clears focused inputs, tags and pending replies while preserving route and publication order', (t) async {
    await _mount(t);
    final source = SearchConfig.nonHOnly(
      searchType: SearchType.watched,
      publishDateOrder: PublishDateOrder.oldestFirst,
      pageAtLeast: 5,
      pageAtMost: 60,
      language: 'japanese',
      tags: [aiGeneratedExclusion],
    );
    final result = _open(source);
    await t.pumpAndSettle();
    final lower = _page(t, 0);
    final upper = _page(t, 1);
    final keyword = t.widget<TextField>(_keyword).controller!;
    await t.enterText(_keyword, 'draft');
    await t.pump(const Duration(milliseconds: 350));
    expect(tags.inputs, ['draft']);
    await _tap(t, find.byTooltip('reset'.tr));
    tags.reply(0, 'obsolete');
    await t.pumpAndSettle();
    expect(find.textContaining('obsolete', findRichText: true), findsNothing);
    expect(_enabled(t), hasLength(10));
    for (final controller in [keyword, lower, upper]) {
      expect(controller.value, const TextEditingValue(selection: TextSelection.collapsed(offset: 0)));
    }
    expect(_page(t, 0), same(lower));
    expect(_page(t, 1), same(upper));
    await t.enterText(_pages.last, '081');
    final config = await _confirm(t, result);
    expect(config.searchType, SearchType.watched);
    expect(config.publishDateOrder, PublishDateOrder.oldestFirst);
    expect(config.toQueryParameters(), {'f_cats': 0, 'f_spt': 81});
    expect(config.tags, isNull);
    expect(source.hasStructuredAiExclusion, isTrue);
  }, variant: _platforms);

  testWidgets('moving focus to a range field invalidates pending suggestions without a pointer tap', (t) async {
    await _mount(t);
    final result = _open(SearchConfig());
    await t.pumpAndSettle();
    await t.enterText(_keyword, 'draft');
    await t.pump(const Duration(milliseconds: 350));
    expect(tags.inputs, ['draft']);
    await t.showKeyboard(_pages.first);
    await t.pumpAndSettle();
    tags.reply(0, 'left the editor');
    await t.pumpAndSettle();
    expect(find.textContaining('left the editor', findRichText: true, skipOffstage: false), findsNothing);
    expect((await _confirm(t, result)).keyword, 'draft');
  }, variant: _platforms);

  testWidgets('only the current suggestion can edit a draft and closing discards a late reply', (t) async {
    await _mount(t);
    final source = SearchConfig();
    final result = _open(source);
    await t.pumpAndSettle();
    await t.showKeyboard(_keyword);
    const composing = TextEditingValue(text: '海', selection: TextSelection.collapsed(offset: 1), composing: TextRange(start: 0, end: 1));
    t.testTextInput.updateEditingValue(composing);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump(const Duration(milliseconds: 350));
    expect(t.widget<TextField>(_keyword).controller!.value, composing);
    expect(tags.inputs, isEmpty);

    Future<void> type(String input) async {
      await t.enterText(_keyword, input);
      await t.pump(const Duration(milliseconds: 350));
    }

    await type('first');
    await type('海  ri');
    expect(tags.inputs, ['first', '海  ri']);
    tags.reply(1, 'river map');
    await t.pumpAndSettle();
    tags.reply(0, 'stale');
    await t.pumpAndSettle();
    expect(find.textContaining('stale', findRichText: true), findsNothing);
    await _tap(t, find.textContaining('river map', findRichText: true));
    expect(t.widget<TextField>(_keyword).controller!.value, const TextEditingValue(text: '海  ', selection: TextSelection.collapsed(offset: 3)));

    await type('pending');
    expect(tags.inputs.last, 'pending');
    final edited = await _confirm(t, result);
    tags.reply(tags.inputs.length - 1, 'after close');
    await t.pumpAndSettle();
    expect(find.textContaining('after close', findRichText: true), findsNothing);
    expect(edited.computeFullKeywords(), r'pending artist:"river map$"');
    expect(source.tags, isNull);
  }, variant: _platforms);

  testWidgets('quick search retains hidden range and folder selections with long text in a narrow window', (t) async {
    final previous = favoriteSetting;
    addTearDown(() => favoriteSetting = previous);
    favoriteSetting = FavoriteSetting();
    final longName = 'Заметки для коллекции ' * 8;
    favoriteSetting.favoriteTagNames[9] = longName;
    await _mount(t, width: 320, scale: 1.5, locale: const Locale('ru', 'RU'));
    final source = SearchConfig(
      keyword: 'draft  text',
      tags: [TagData(namespace: 'artist', key: longName)],
      language: 'custom language ' * 6,
      searchFavoriteCategoryIndex: 9,
    );
    final result = _open(source, name: 'Initial name');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), longName);
    await t.pumpAndSettle();
    await t.ensureVisible(_pages.first);
    await t.enterText(_pages.first, '007');
    final lower = _page(t, 0);
    await _tap(t, find.text('favorite'.tr));
    expect(_pages, findsNothing);
    expect(_enabled(t), [longName]);
    await _tap(t, _tags.last);
    expect(_enabled(t), hasLength(10));
    await _tap(t, _tags.first);
    expect(_enabled(t), ['Favorite 0']);
    await _tap(t, find.text('watched'.tr));
    expect(_page(t, 0), same(lower));
    expect(lower.text, '007');
    await _tap(t, find.text('favorite'.tr));
    expect(_enabled(t), ['Favorite 0']);
    final config = await _confirm(t, result);
    expect((await result)!['quickSearchName'], longName);
    expect(config.pageAtLeast, 7);
    expect(config.keyword, source.keyword);
    expect(config.language, source.language);
    expect(config.tags, source.tags);
    expect(config.toQueryParameters(), {'f_search': '${source.computeFullKeywords()} language:"${source.language}"', 'favcat': 0});
    expect(source.searchFavoriteCategoryIndex, 9);
  }, variant: _platforms);
}

class _DelayedTags extends TagTranslationService {
  final inputs = <String>[];
  final _pending = <Completer<List<TagAutoCompletionMatch>>>[];

  @override
  bool get isReady => true;

  @override
  Future<List<TagAutoCompletionMatch>> searchTags(String searchText, {int? limit}) {
    inputs.add(searchText);
    final request = Completer<List<TagAutoCompletionMatch>>();
    _pending.add(request);
    return request.future;
  }

  void reply(int index, String key) {
    final text = inputs[index];
    _pending[index].complete([
      (
        searchText: text,
        matchStart: text.lastIndexOf(' ') + 1,
        matchEnd: text.length,
        tagData: TagData(namespace: 'artist', key: key),
        operator: null,
        namespaceMatch: null,
        translatedNamespaceMatch: null,
        keyMatch: null,
        tagNameMatch: null,
        score: 0.0,
      ),
    ]);
  }
}
