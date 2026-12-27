import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/popular/popular_page.dart';
import 'package:jhentai/src/pages/popular/popular_page_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/gallery_favorite_total.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late GallerySelectionFixture fixture;

  test('popular filtering, rank tag scope and the count with its timestamp are localized', () {
    for (final labels in LocaleText().keys.values) {
      for (final key in [
        'popularHide',
        'popularHideScope',
        'popularHidden',
        'popularAllHidden',
        'popularShowAll',
        'popularNextPage',
        'rankHiddenTags',
        'rankHiddenScope',
        'rankAllHidden',
        'galleryTotal',
        'galleryTotalUnknown',
        'galleryTotalDetails'
      ]) {
        expect(labels[key], isNotEmpty, reason: key);
      }
      expect(labels['popularHidden'], contains('@count'));
      expect(labels['galleryTotalDetails'], contains('@time'));
      expect(labels['galleryTotalDetails'], contains('@count'));
      expect(labels['galleryTotal'], contains('@count'));
    }
  });

  Future<PopularPageLogic> mount(WidgetTester t, {double width = 390, Locale locale = const Locale('en', 'US'), Set<String> hidden = const {}}) async {
    final prefs = preferenceSetting;
    final oldStyle = styleSetting;
    final oldAdvanced = advancedSetting;
    final oldToast = FToast().context;
    addTearDown(() {
      t.view.reset();
      preferenceSetting = prefs;
      styleSetting = oldStyle;
      advancedSetting = oldAdvanced;
      FToast().context = oldToast;
    });
    preferenceSetting = PreferenceSetting()..hiddenPopularCategories = hidden;
    styleSetting = StyleSetting()
      ..actualLayout = LayoutMode.mobileV2
      ..listMode.value = ListMode.listWithoutTags;
    advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 650);
    await t.pumpWidget(GetMaterialApp(
      locale: locale,
      supportedLocales: [locale],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      translations: LocaleText(),
      home: const PopularPage(),
    ));
    FToast().init(t.element(find.byType(PopularPage)));
    final logic = Get.find<PopularPageLogic>();
    await pumpUntil(t, () => logic.state.loadingState != LoadingState.loading);
    await t.pump(const Duration(milliseconds: 400));
    return logic;
  }

  Future<void> click(WidgetTester t, Finder target) async {
    await t.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  group('Popular', () {
    setUp(() async {
      fixture = await GallerySelectionFixture.create();
      addTearDown(fixture.close);
    });

    testWidgets('cancel, multi-select, save, reset and use the visible read-later action without detail requests', (t) async {
      final rows = [selectionGallery(1), selectionGallery(2)..category = 'Manga', selectionGallery(3)..category = 'Western'];
      int requests = 0;
      fixture.network.page = (query, _) {
        expect(query.searchType, SearchType.popular);
        requests++;
        return GalleryPageInfo(galleries: rows);
      };
      final logic = await mount(t, width: 380, locale: const Locale('ru', 'RU'));
      final open = find.text('popularHide'.tr);
      Finder chip(String category) => find.widgetWithText(FilterChip, category);
      await click(t, open);
      expect(find.text('popularHideScope'.tr), findsOneWidget);
      await click(t, chip('Manga'));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(logic.visibleGalleries, rows);
      await click(t, open);
      await click(t, chip('Non-H'));
      await click(t, chip('Western'));
      await click(t, find.text('OK'.tr));
      await pumpUntil(t, () => logic.visibleGalleries.length == 1);
      await t.pump();
      final visible = rows[1];
      expect(logic.visibleGalleries.single, same(visible));
      expect(logic.gallerySelectionPosition(visible, 0), 1);
      expect(logic.gallerySelectionPosition(rows.first, 0), isNull);
      expect(logic.isCurrentGalleryAt(0, rows.first), isFalse);
      final stored = await pumpOperation(t, localConfigService.read(configKey: ConfigEnum.preferenceSetting));
      final restored = PreferenceSetting()..applyBeanConfig(stored!);
      expect(restored.hiddenPopularCategories, {'Non-H', 'Western'});
      await pumpOperation(t, logic.handleAddToReadLater(t.element(find.byType(PopularPage)), rows.first, 0));
      await click(t, find.byKey(const ValueKey('gallery-read-later-card-0-2'), skipOffstage: false));
      await pumpUntil(t, () => find.text('inReadLater'.tr).evaluate().isNotEmpty);
      final entries = await pumpOperation(t, readLaterService.listEntries());
      expect(entries.single.galleryUrl.url, visible.galleryUrl.url);
      await t.pump(const Duration(seconds: 5));
      await click(t, find.text('popularHidden'.trParams({'count': '2'})));
      await click(t, find.text('reset'.tr));
      await click(t, find.text('OK'.tr));
      await pumpUntil(t, () => logic.visibleGalleries.length == 3);
      expect(logic.visibleGalleries, rows);
      expect(fixture.network.detailRequests, isEmpty);
      expect(requests, 1);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await pumpOperation(t, fixture.close());
    }, variant: mac);

    testWidgets('hidden and short pages wait for a click, scrolling a full page loads once, and all hidden restores', (t) async {
      final requests = <String?>[];
      fixture.network.page = (_, next) {
        requests.add(next);
        return switch (next) {
          null => GalleryPageInfo(galleries: [selectionGallery(1)], nextGid: '1'),
          '1' => GalleryPageInfo(galleries: [selectionGallery(2)..category = 'Manga'], nextGid: '2'),
          '2' => GalleryPageInfo(galleries: List.generate(16, (i) => selectionGallery(i + 3)..category = 'Manga'), nextGid: '18'),
          '18' => GalleryPageInfo(galleries: [selectionGallery(19)], nextGid: '19'),
          _ => throw StateError('Unexpected page'),
        };
      };
      final logic = await mount(t, width: 530, hidden: {'Non-H'});
      expect(requests, [null]);
      expect(find.text('popularAllHidden'.tr), findsOneWidget);
      final next = find.text('popularNextPage'.tr);
      await click(t, next);
      await pumpUntil(t, () => logic.visibleGalleries.length == 1);
      await t.pumpAndSettle();
      expect(requests, [null, '1']);
      await click(t, next);
      await pumpUntil(t, () => logic.visibleGalleries.length == 17);
      await t.pumpAndSettle();
      final controller = logic.state.scrollController;
      controller.jumpTo(controller.position.maxScrollExtent - 100);
      await t.pump();
      await t.drag(find.byType(CustomScrollView).first, const Offset(0, -250));
      await pumpUntil(t, () => logic.state.nextGid == '19');
      await t.pumpAndSettle();
      expect(requests, [null, '1', '2', '18']);
      await pumpOperation(t, logic.hideCategories({'Non-H', 'Manga'}));
      await t.pumpAndSettle();
      expect(find.text('popularAllHidden'.tr), findsOneWidget);
      await click(t, find.text('popularShowAll'.tr));
      await pumpUntil(t, () => logic.visibleGalleries.length == 19);
      expect(requests, [null, '1', '2', '18']);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await pumpOperation(t, fixture.close());
    }, variant: mac);

    testWidgets('Android ignores saved Mac categories and keeps the original card and toolbar', (t) async {
      fixture.network.page = (_, __) => GalleryPageInfo(galleries: [selectionGallery(1)]);
      final logic = await mount(t, hidden: {'Non-H'});
      expect(logic.visibleGalleries, hasLength(1));
      expect(find.byType(EHGalleryListCard, skipOffstage: false), findsOneWidget);
      expect(find.byType(GalleryFavoriteTotalLabel), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      await t.pumpWidget(const SizedBox());
      await pumpOperation(t, fixture.close());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
