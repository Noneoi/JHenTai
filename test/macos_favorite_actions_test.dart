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
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/favorite/favorite_page.dart';
import 'package:jhentai/src/pages/favorite/favorite_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/favorite_write_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_tag_subscription_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_later_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/search_util.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';

import 'fixtures/favorite_form.dart';
import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/pump_io.dart';

const _normal = 'fixture001';
const _other = 'fixture002';
const _note = '  Notes & <文字> + café\n🐈  ';

class _Shelf {
  final entries = <(int, String), ({int category, String note})>{
    (71, _normal): (category: 2, note: _note),
    (74, _normal): (category: 2, note: 'second note'),
    (76, _normal): (category: 9, note: 'popular note'),
  };
  final reads = <(int, String)>[];
  final posts = <(int, String, String)>[];
  Completer<void>? holdRead;
  Completer<void>? holdPost;
  var loseNextReceipt = false;
  var hideNextNote = false;
  var published = false;

  List<int> get counts {
    final count = List.filled(10, 0);
    for (final item in entries.values) {
      count[item.category]++;
    }
    return count;
  }

  String favorites(Map<String, String> query) {
    if (query['inline_set'] == 'fs_p') {
      published = true;
    }
    final rows = switch (query['prev']) {
      '905' => [(75, 'Volume 1', 'Non-H')],
      _ => [(71, 'Volume 10', 'Non-H'), (74, 'Volume 2', 'Non-H'), (73, 'Other type', 'Manga')],
    };
    return withCounts(favoritePageHtml(rows, prev: query['prev'] == null ? '905' : null, published: published));
  }

  String withCounts(String page) {
    final stats = counts;
    return page.replaceFirst(
        '<div class="fp">Sample folder</div>',
        [
          for (var i = 0; i < 10; i++) '<div class="fp"><div>${stats[i]}</div><div>Shelf $i</div></div>',
          '<div class="fp"><div>0</div><div>All</div></div>',
        ].join());
  }

  String search(Map<String, String> query) {
    if (query['f_search'] == 'many') {
      return favoritePageHtml([for (var i = 0; i < 26; i++) (100 + i, 'Issue $i', 'Manga')]);
    }
    if (query['f_search'] == 'blocked') {
      return favoritePageHtml([(99, 'Hidden', 'Manga')]);
    }
    if (query['f_search'] == 'replacement') {
      return favoritePageHtml([(71, 'New result with the same GID', 'Manga')], tokenAt: (_) => _other);
    }
    return favoritePageHtml([
      (71, 'Notebook', 'Non-H'),
      (72, 'First listing', 'Manga'),
      (72, 'Repeated listing', 'Manga'),
      (71, 'Different token', 'Manga'),
    ], tokenAt: (i) => i == 3 ? _other : _normal);
  }

  Future<bool> popup(HttpRequest request) async {
    expectSync(request.cookies.map((c) => (c.name, c.value)), contains(('ipb_pass_hash', 'synthetic-fixture-hash')));
    final query = request.uri.queryParameters;
    expectSync(query['act'], 'addfav');
    final gid = int.parse(query['gid']!);
    final token = query['t']!;
    final key = (gid, token);
    final gallery = GalleryUrl(isEH: true, gid: gid, token: token);
    if (request.method == 'GET') {
      reads.add(key);
      await holdRead?.future;
      request.response.write(favoritePopupHtml(gallery, entries[key], omitNote: hideNextNote));
      hideNextNote = false;
      return false;
    }
    expectSync(request.method, 'POST');
    expectSync(request.headers.contentType?.mimeType, 'application/x-www-form-urlencoded');
    final fields = Uri.splitQueryString(await utf8.decoder.bind(request).join());
    expectSync(fields.keys, unorderedEquals(['favcat', 'favnote', 'apply', 'update']));
    final category = fields['favcat']!;
    posts.add((gid, token, category));
    if (category == 'favdel') {
      entries.remove(key);
    } else {
      entries[key] = (category: int.parse(category), note: fields['favnote']!);
    }
    await holdPost?.future;
    if (loseNextReceipt) {
      loseNextReceipt = false;
      hideNextNote = true;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.destroy();
      return true;
    }
    request.response.write('<script>window.close();</script>');
    return false;
  }
}

Finder _key(String id) => find.byKey(ValueKey(id), skipOffstage: false);

extension _FavoriteControls on WidgetTester {
  Future<void> control(Finder target) async {
    expect(target, findsOneWidget);
    await ensureVisible(target);
    await pump();
    await tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
    await pump();
    await pump(const Duration(milliseconds: 420));
    await pump();
  }

  Future<void> checkFirstTwo() async {
    await control(_key('gallery-download-select'));
    await control(_key('gallery-download-row-0-71'));
    await control(_key('gallery-download-row-1-74'));
  }

  Future<void> favoriteAction(String label) async {
    await control(_key('gallery-manage-favorites'));
    await control(find.widgetWithText(ListTile, label.tr));
  }

  Future<void> commitFavoriteAction(bool remove) => control(remove ? find.widgetWithText(FilledButton, 'removeFromFavorites'.tr) : _key('favorite-target-6'));

  Future<void> favoriteReceipt(int index, int gid, String label) async {
    final receipt = _key('favorite-result-$index-$gid');
    await pumpUntil(this, () => receipt.evaluate().isNotEmpty && find.byType(LinearProgressIndicator).hitTestable().evaluate().isEmpty);
    expect(find.descendant(of: receipt, matching: find.textContaining(label.tr)), findsOneWidget);
  }

  Future<void> closeFavoriteReceipt() => control(find.widgetWithText(TextButton, MaterialLocalizations.of(element(find.byType(AlertDialog))).closeButtonLabel));
}

void _membershipTest(String name, Future<void> Function(WidgetTester, FavoritePageLogic, FavoriteBrowseSite, _Shelf) check,
    {bool allFolders = false, bool allowEx = false}) {
  testWidgets(name, (tester) async {
    final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
    final site = (await tester.runAsync(() => FavoriteBrowseSite.start(allowEx: allowEx)))!;
    final shelf = _Shelf();
    shelf.entries[(71, _other)] = (category: 2, note: 'different token');
    shelf.entries[(81, _normal)] = (category: 2, note: 'following page');
    final oldDownloads = galleryDownloadService;
    final oldProgress = readProgressService;
    final oldFavorites = favoriteSetting;
    final oldAdvanced = advancedSetting;
    final oldStyle = styleSetting;
    try {
      galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
      Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      readProgressService = Get.put(ReadProgressService(), permanent: true);
      favoriteSetting = FavoriteSetting();
      advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
      styleSetting = StyleSetting()..listMode.value = ListMode.listWithoutTags;
      site.popup = shelf.popup;
      site.reply = (query) {
        // The server cursor overlaps the first page and repeats its pre-write snapshot.
        final next = query['next'] == '720-4';
        return shelf.withCounts(favoritePageHtml([
          (71, 'Coast', 'Manga'),
          (74, 'City', 'Non-H'),
          (71, 'Alternate edition', 'Manga'),
          if (next) (81, 'Estuary', 'Manga'),
        ], next: next ? null : '720-4', tokenAt: (i) => i == 2 ? _other : _normal));
      };
      await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
      await tester.pumpWidget(GetMaterialApp(
        locale: const Locale('en', 'US'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        translations: LocaleText(),
        navigatorObservers: [FullScreenPageObserver()],
        home: const FavoritePage(),
      ));
      final logic = Get.find<FavoritePageLogic>();
      await pumpUntil(tester, () => _key('gallery-favorite-card-0-71').hitTestable().evaluate().isNotEmpty);
      if (!allFolders) {
        await tester.control(find.byTooltip('filter'.tr));
        await tester.control(find.text('Shelf 2'));
        await tester.control(find.widgetWithIcon(IconButton, Icons.check));
        await pumpUntil(tester, () => logic.loadedPageCount == 1 && site.queries.last['favcat'] == '2');
        await pumpUntil(tester, () => _key('gallery-favorite-card-0-71').hitTestable().evaluate().isNotEmpty);
      }
      await check(tester, logic, site, shelf);
      expect(tester.takeException(), isNull);
    } finally {
      if (shelf.holdPost case final pending? when !pending.isCompleted) {
        pending.complete();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpOperation(tester, site.close());
      await pumpOperation(tester, fixture.close());
      galleryDownloadService = oldDownloads;
      readProgressService = oldProgress;
      favoriteSetting = oldFavorites;
      advancedSetting = oldAdvanced;
      styleSetting = oldStyle;
      await tester.pump(const Duration(seconds: 6));
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _membershipTest('Remove a filtered card by address, then the last row and load the next page', (tester, logic, site, shelf) async {
    final address = logic.visibleGalleries.last.galleryUrl.url;
    await pumpOperation(tester, readLaterService.add(galleryUrl: address, title: 'Local copy'));
    final remove = _key('gallery-remove-favorite-card-0-71');
    await tester.control(remove);
    expect(find.widgetWithText(ListTile, logic.visibleGalleries.first.galleryUrl.url), findsOneWidget);
    expect(find.text('confirmRemoveFavorites'.trParams({'count': '1'})), findsOneWidget);
    await tester.control(find.widgetWithText(TextButton, 'cancel'.tr));
    expect(shelf.reads, isEmpty);
    expect(shelf.posts, isEmpty);

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 680);
    addTearDown(tester.view.reset);
    await tester.control(_key('favorite-loaded-category'));
    await tester.control(find.widgetWithText(PopupMenuItem<String>, 'Manga'.tr));
    await tester.control(find.widgetWithText(FilterChip, 'favoriteTitleOrder'.tr));
    styleSetting.listMode.value = ListMode.waterfallFlowSmall;
    styleSetting.crossAxisCountInWaterFallFlow.value = 6;
    await tester.pumpAndSettle();
    expect(logic.visibleGalleries.map((row) => row.token), [_other, _normal]);
    expect(tester.getRect(_key('gallery-favorite-card-0-71')).overlaps(tester.getRect(remove)), isFalse);
    await tester.control(remove);
    expect(find.widgetWithText(ListTile, address), findsOneWidget);
    final confirm = find.widgetWithText(FilledButton, 'removeFromFavorites'.tr);
    await tester.tap(confirm);
    await tester.tap(confirm);
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.closeFavoriteReceipt();
    expect(shelf.posts, [(71, _other, 'favdel')]);
    expect(logic.visibleGalleries.single.token, _normal);
    expect(logic.loadedGalleryCount, 2);
    expect(await pumpOperation(tester, readLaterService.contains(address)), isTrue);

    await tester.control(remove);
    await tester.commitFavoriteAction(true);
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.closeFavoriteReceipt();
    expect(logic.visibleGalleries, isEmpty);
    expect(logic.loadedGalleryCount, 1);
    expect(find.text('favoriteNoLoadedMatches'.tr), findsOneWidget);
    expect(remove, findsNothing);
    await tester.control(_key('favorite-loaded-category'));
    await tester.control(find.widgetWithText(PopupMenuItem<String>, 'favoriteAllCategories'.tr));
    await tester.control(_key('gallery-remove-favorite-card-0-74'));
    await tester.commitFavoriteAction(true);
    await tester.favoriteReceipt(0, 74, 'success');
    await tester.closeFavoriteReceipt();
    expect(logic.loadedGalleryCount, 0);
    expect(_key('gallery-download-select'), findsNothing);
    expect(favoriteSetting.favoriteCounts, shelf.counts);
    expect(shelf.posts, [(71, _other, 'favdel'), (71, _normal, 'favdel'), (74, _normal, 'favdel')]);
    await tester.control(find.text('tapZoneActionNextPage'.tr));
    await pumpUntil(tester, () => logic.loadedPageCount == 2);
    expect(logic.visibleGalleries.single.gid, 81);
    expect(_key('gallery-remove-favorite-card-0-81'), findsOneWidget);
  });

  _membershipTest('Batch removal keeps only the failed selection for a confirmed retry', (tester, logic, site, shelf) async {
    expect(find.text('selectFavorites'.tr), findsOneWidget);
    await tester.checkFirstTwo();
    final remove = _key('gallery-remove-favorites');
    expect(find.text('batchRemoveFavorites'.tr), findsOneWidget);
    expect(find.text('downloadSelectedCount'.trParams({'count': '2'})), findsOneWidget);
    expect(_key('gallery-remove-favorite-card-0-71'), findsNothing);
    await tester.control(remove);
    expect(find.text('confirmRemoveFavorites'.trParams({'count': '2'})), findsOneWidget);
    await tester.control(find.widgetWithText(TextButton, 'cancel'.tr));
    expect(shelf.reads, isEmpty);
    expect(shelf.posts, isEmpty);

    shelf.hideNextNote = true;
    await tester.control(remove);
    await tester.commitFavoriteAction(true);
    await tester.favoriteReceipt(0, 71, 'favoriteFormUnavailable');
    await tester.favoriteReceipt(1, 74, 'success');
    await tester.closeFavoriteReceipt();
    expect(shelf.posts, [(74, _normal, 'favdel')]);
    expect(shelf.entries[(71, _normal)]!.note, _note);
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    await tester.control(remove);
    expect(find.text('confirmRemoveFavorites'.trParams({'count': '1'})), findsOneWidget);
    expect(find.widgetWithText(ListTile, logic.visibleGalleries.first.galleryUrl.url), findsOneWidget);
    await tester.commitFavoriteAction(true);
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.closeFavoriteReceipt();
    expect(shelf.posts, [(74, _normal, 'favdel'), (71, _normal, 'favdel')]);
    expect(favoriteSetting.favoriteCounts, shelf.counts);
    expect(logic.visibleGalleries.single.token, _other);
    expect(remove, findsNothing);
    expect(site.metadata, isEmpty);
  });

  _membershipTest('Direct batch removal enforces the limit and abandons confirmation on logout', (tester, logic, site, shelf) async {
    styleSetting.listMode.value = ListMode.waterfallFlowSmall;
    styleSetting.crossAxisCountInWaterFallFlow.value = 6;
    site.reply = (_) => favoritePageHtml([for (int i = 0; i < 26; i++) (100 + i, 'Issue $i', 'Manga')]);
    await pumpOperation(tester, logic.submitFavoriteKeyword('many'));
    await tester.control(_key('gallery-download-select'));
    for (var i = 0; i < 26; i++) {
      await tester.control(_key('gallery-download-row-$i-${100 + i}'));
    }
    final remove = _key('gallery-remove-favorites');
    await tester.control(remove);
    expect(find.text('favoriteSelectionLimit'.trParams({'limit': '25'})), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'removeFromFavorites'.tr), findsNothing);
    await tester.control(find.widgetWithText(TextButton, 'cancel'.tr));
    await tester.control(_key('gallery-download-row-25-125'));
    await tester.control(remove);
    expect(find.text('confirmRemoveFavorites'.trParams({'count': '25'})), findsOneWidget);
    userSetting.ipbMemberId.value = null;
    await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(remove, findsNothing);
    expect(logic.visibleGalleries, isEmpty);
    expect(shelf.reads, isEmpty);
    expect(shelf.posts, isEmpty);
  });

  _membershipTest('Rename opens only the current site settings and refreshes names without replacing the query', (tester, logic, site, shelf) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['headers'], isEmpty);
      expect(call.arguments['useWebView'], isFalse);
      opened.add(call.arguments['url'] as String);
      return opened.length == 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final before = site.requests.length;
    final first = logic.visibleGalleries.first;
    final rename = find.widgetWithText(TextButton, 'renameFavoriteFolders'.tr, skipOffstage: false);
    final settings = find.widgetWithText(TextButton, 'siteSetting'.tr);
    final refresh = find.widgetWithText(FilledButton, 'refreshFavoriteNames'.tr);
    await tester.control(rename);
    expect(find.textContaining('e-hentai.org'), findsOneWidget);
    expect(find.textContaining('Favorite 0–9'), findsOneWidget);
    await tester.control(settings);
    expect(opened, ['https://e-hentai.org/uconfig.php']);
    expect(site.requests.length, before);
    final name = 'Field studies 田野记录 ' * 8;
    final response = Completer<String>();
    final reply = site.reply;
    site.reply = (_) => response.future;
    await tester.control(refresh);
    await pumpUntil(tester, () => site.requests.length > before);
    expect(tester.widget<FilledButton>(refresh).onPressed, isNull);
    response.complete(shelf.withCounts(favoritePageHtml([])).replaceFirst('Shelf 2', name));
    await pumpUntil(tester, () => find.text('favoriteNamesRefreshed'.tr).evaluate().isNotEmpty);
    expect(favoriteSetting.favoriteTagNames[2], name);
    expect(find.text('2 · $name'), findsOneWidget);
    site.reply = (_) => favoritePageHtml([]);
    await tester.control(refresh);
    await pumpUntil(tester, () => find.text('favoriteNamesRefreshFailed'.tr).evaluate().isNotEmpty);
    expect(favoriteSetting.favoriteTagNames[2], name);
    expect(site.requests.skip(before), List.filled(2, ('GET', '/favorites.php')));
    expect(logic.visibleGalleries.first, same(first));
    expect(logic.listedFavoriteFolder, 2);
    await tester.closeFavoriteReceipt();
    expect(find.text(name), findsOneWidget);
    await tester.control(_key('gallery-favorite-card-0-71'));
    expect(find.widgetWithText(ListTile, name), findsOneWidget);
    await tester.control(find.widgetWithText(TextButton, 'cancel'.tr));

    await tester.control(rename);
    site.reply = reply;
    ehSetting.site.value = 'EX';
    await pumpUntil(tester, () => find.text('favoriteSourceChanged'.tr).evaluate().isNotEmpty && logic.loadedPageCount == 1);
    expect(refresh, findsNothing);
    expect(settings, findsNothing);
    await tester.closeFavoriteReceipt();
    await tester.control(rename);
    await tester.control(settings);
    expect(opened.last, 'https://exhentai.org/uconfig.php');
    expect(find.text('favoriteSettingsOpenFailed'.tr), findsOneWidget);
    expect(shelf.posts, isEmpty);
  }, allowEx: true);

  for (final remove in [false, true]) {
    final change = remove ? 'removeFromFavorites' : 'moveToFavoriteFolder';
    _membershipTest('Two checked folder rows complete $change and stay out of overlapping pages', (tester, logic, site, shelf) async {
      final listReads = site.queries.length;
      await tester.checkFirstTwo();
      await tester.favoriteAction(change);
      if (remove) {
        await tester.control(find.widgetWithText(TextButton, 'cancel'.tr));
        expect(shelf.reads, isEmpty);
        expect(shelf.posts, isEmpty);
        expect(logic.loadedGalleryCount, 3);
        await tester.favoriteAction(change);
      }
      await tester.commitFavoriteAction(remove);
      await tester.favoriteReceipt(0, 71, 'success');
      await tester.favoriteReceipt(1, 74, 'success');
      await tester.closeFavoriteReceipt();
      final target = remove ? 'favdel' : '6';
      expect(shelf.posts, [(71, _normal, target), (74, _normal, target)]);
      expect(shelf.entries[(71, _normal)], remove ? isNull : (category: 6, note: _note));
      expect(shelf.entries[(74, _normal)], remove ? isNull : (category: 6, note: 'second note'));
      expect(logic.visibleGalleries.single.token, _other);
      expect(logic.loadedGalleryCount, 1);
      expect(logic.scannedGalleryCount, 3);
      expect(logic.state.nextGid, '720-4');
      expect(site.queries.length, listReads);
      await tester.control(find.text('tapZoneActionNextPage'.tr));
      await pumpUntil(tester, () => logic.loadedPageCount == 2);
      expect(site.queries.last, {'favcat': '2', 'next': '720-4'});
      expect(logic.scannedGalleryCount, 7);
      expect(logic.visibleGalleries.map((row) => (row.gid, row.token)), [(71, _other), (81, _normal)]);
      expect(logic.isLoadedRangeComplete, isTrue);
    });
  }

  for (final entry in ['card', 'batch', 'menu']) {
    _membershipTest('All favorites protects the original folder for each address via $entry', (tester, logic, site, shelf) async {
      // Same GID, different tokens and colors. The middle row has no folder marker.
      shelf.entries[(71, _other)] = (category: 0, note: 'alternate');
      site.reply = (_) {
        final keys = [(71, _normal), (74, _normal), (71, _other)].where(shelf.entries.containsKey).toList();
        return shelf.withCounts(favoritePageHtml(
          [for (final (gid, token) in keys) (gid, 'Book $gid $token', 'Manga')],
          tokenAt: (i) => keys[i].$2,
          folderAt: (i) => keys[i].$1 == 74 ? null : shelf.entries[keys[i]]!.category,
        ));
      };
      await pumpOperation(tester, logic.handleRefresh());
      expect(logic.listedFavoriteFolder, isNull);
      expect(logic.visibleGalleries.map((row) => row.favoriteTagIndex), [2, null, 0]);
      final first = logic.visibleGalleries.first;
      final single = entry == 'card';
      if (single) {
        await tester.control(_key('gallery-remove-favorite-card-0-71'));
      } else {
        await tester.checkFirstTwo();
        await tester.control(_key('gallery-download-row-2-71'));
        if (entry == 'menu') {
          await tester.favoriteAction('removeFromFavorites');
        } else {
          await tester.control(_key('gallery-remove-favorites'));
        }
      }
      expect(shelf.reads, isEmpty);
      expect(shelf.posts, isEmpty);
      // Another device moved the first book. A live update may also have changed the row under the dialog.
      const moved = (category: 0, note: 'new note on the other device');
      shelf.entries[(71, _normal)] = moved;
      if (entry == 'batch') {
        first.favoriteTagIndex = moved.category;
      }
      await tester.commitFavoriteAction(true);
      await tester.favoriteReceipt(0, 71, 'favoriteSourceFolderChanged');
      expect(shelf.entries[(71, _normal)], moved);
      if (!single) {
        await tester.favoriteReceipt(1, 74, 'success');
        await tester.favoriteReceipt(2, 71, 'success');
      }
      expect(shelf.posts, [if (!single) ...[(74, _normal, 'favdel'), (71, _other, 'favdel')]]);
      expect(shelf.reads, [
        (71, _normal),
        if (!single) ...[(74, _normal), (74, _normal), (71, _other), (71, _other)]
      ]);
      await tester.closeFavoriteReceipt();
      if (!single) {
        expect(logic.visibleGalleries.single, same(first));
        expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
      }
      // Refresh and confirm the new state explicitly. Completed rows must never be submitted again.
      await pumpOperation(tester, logic.handleRefresh());
      expect(logic.visibleGalleries.first.favoriteTagIndex, 0);
      await tester.control(_key('gallery-remove-favorite-card-0-71'));
      await tester.commitFavoriteAction(true);
      await tester.favoriteReceipt(0, 71, 'success');
      expect(shelf.posts, [if (!single) ...[(74, _normal, 'favdel'), (71, _other, 'favdel')], (71, _normal, 'favdel')]);
      await tester.closeFavoriteReceipt();
    }, allFolders: true);
  }

  _membershipTest('All favorites keeps a moved row until its removal is verified', (tester, logic, site, shelf) async {
    final first = logic.visibleGalleries.first;
    await tester.control(_key('gallery-favorite-card-0-71'));
    await tester.control(_key('favorite-target-2'));
    await tester.favoriteReceipt(0, 71, 'favoriteUnchanged');
    expect(shelf.posts, isEmpty);
    await tester.closeFavoriteReceipt();
    await tester.control(_key('gallery-favorite-card-0-71'));
    await tester.control(_key('favorite-target-6'));
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.closeFavoriteReceipt();
    expect(logic.visibleGalleries.first, same(first));
    expect((first.favoriteTagIndex, first.favoriteTagName), (6, 'Shelf 6'));
    expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
    await tester.control(_key('gallery-download-select'));
    await tester.control(_key('gallery-download-row-0-71'));
    await tester.favoriteAction('removeFromFavorites');
    shelf.loseNextReceipt = true;
    await tester.commitFavoriteAction(true);
    await tester.favoriteReceipt(0, 71, 'favoriteUnverified');
    expect(shelf.entries[(71, _normal)], isNull);
    expect(logic.visibleGalleries.first, same(first));
    expect(first.favoriteTagIndex, 6);
    final posts = List.of(shelf.posts);
    await tester.control(find.widgetWithText(TextButton, 'verifyFavoriteStatus'.tr));
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.closeFavoriteReceipt();
    expect(shelf.posts, posts);
    expect(logic.visibleGalleries.map((row) => (row.gid, row.token)), [(74, _normal), (71, _other)]);
    expect(logic.isCurrentGalleryAt(0, first), isFalse);
  }, allFolders: true);

  _membershipTest('A mixed folder batch keeps unverified and unsubmitted rows distinct', (tester, logic, site, shelf) async {
    site.popup = (request) {
      if (request.method == 'POST' && request.uri.queryParameters['gid'] == '74') {
        shelf.loseNextReceipt = true;
      }
      return shelf.popup(request);
    };
    await tester.checkFirstTwo();
    await tester.control(_key('gallery-download-row-2-71'));
    await tester.favoriteAction('moveToFavoriteFolder');
    await tester.commitFavoriteAction(false);
    await tester.favoriteReceipt(0, 71, 'success');
    await tester.favoriteReceipt(1, 74, 'favoriteUnverified');
    await tester.favoriteReceipt(2, 71, 'galleryNotSubmitted');
    expect(logic.visibleGalleries.map((row) => (row.gid, row.token)), [(74, _normal), (71, _other)]);
    await tester.control(find.widgetWithText(TextButton, 'verifyFavoriteStatus'.tr));
    await tester.favoriteReceipt(1, 74, 'success');
    await tester.favoriteReceipt(2, 71, 'galleryNotSubmitted');
    await tester.closeFavoriteReceipt();
    expect(logic.visibleGalleries.single.token, _other);
    expect(shelf.posts, [(71, _normal, '6'), (74, _normal, '6')]);
    expect(shelf.entries[(71, _other)], (category: 2, note: 'different token'));
  });

  for (final action in ['removeFromFavorites', 'moveToFavoriteFolder', 'chooseFavoriteFolder']) {
    _membershipTest('A stale folder cannot $action after another client moves the book', (tester, logic, site, shelf) async {
      final first = logic.visibleGalleries.first;
      final card = action == 'chooseFavoriteFolder';
      if (card) {
        await tester.control(_key('gallery-favorite-card-0-71'));
      } else {
        await tester.checkFirstTwo();
        await tester.favoriteAction(action);
      }
      // An independent client writes to the same HTTP shelf while the confirmation is open.
      final other = FavoriteWriteService(ehRequest);
      final moved = await pumpOperation(tester, other.change([first.galleryUrl], session: other.currentSession, action: const FavoriteWriteAction.move(5)));
      expect(moved.items.single.isConfirmed, isTrue);
      final reads = shelf.reads.length;
      await tester.commitFavoriteAction(action == 'removeFromFavorites');
      await pumpUntil(tester, () => _key('favorite-result-0-71').evaluate().isNotEmpty);
      expect(shelf.entries[(71, _normal)], (category: 5, note: _note));
      await tester.favoriteReceipt(0, 71, 'favoriteSourceFolderChanged');
      if (!card) {
        await tester.favoriteReceipt(1, 74, 'success');
      }
      expect(shelf.posts, [(71, _normal, '5'), if (!card) (74, _normal, action == 'removeFromFavorites' ? 'favdel' : '6')]);
      expect(shelf.reads.skip(reads), [
        (71, _normal),
        if (!card) ...[(74, _normal), (74, _normal)]
      ]);
      expect(logic.visibleGalleries, contains(first));
    });
  }

  _membershipTest('A confirmed change in another view keeps the other checked download', (tester, logic, site, shelf) async {
    await tester.checkFirstTwo();
    await tester.control(_key('gallery-download-confirm'));
    expect(find.byType(EHDownloadDialog), findsOneWidget);
    final first = logic.visibleGalleries.first;
    final service = ehRequest.favoriteWrites;
    final moved = await pumpOperation(tester, service.change([first.galleryUrl], session: service.currentSession, action: const FavoriteWriteAction.move(6)));
    expect(moved.items.single.isConfirmed, isTrue);
    expect(logic.loadedGalleryCount, 2);
    expect(logic.visibleGalleries, isNot(contains(first)));
    await pumpUntil(tester, () => find.byType(EHDownloadDialog).evaluate().isEmpty && _key('gallery-download-row-0-71').hitTestable().evaluate().isEmpty);
    final survivor = _key('gallery-download-row-1-74');
    expect(find.text('downloadSelectedCount'.trParams({'count': '1'})), findsOneWidget);
    expect(find.descendant(of: survivor, matching: find.byIcon(Icons.check_box, skipOffstage: false), skipOffstage: false), findsOneWidget);
    await tester.control(_key('gallery-download-confirm'));
    await tester.control(find.descendant(of: find.byType(EHDownloadDialog), matching: find.text('OK'.tr)));
    await pumpUntil(tester, () => _key('gallery-download-result-0-74').evaluate().isNotEmpty);
    final saved = (await pumpOperation(tester, GalleryDao.selectGalleries())).single;
    expect((saved.gid, saved.galleryUrl), (74, 'https://e-hentai.org/g/74/fixture001/'));
    expect(site.metadata, [
      [74]
    ]);
  });

  _membershipTest('A replacement query owns rows received while an older write is pending', (tester, logic, site, shelf) async {
    final old = logic.visibleGalleries.first;
    final service = ehRequest.favoriteWrites;
    final hold = shelf.holdPost = Completer<void>();
    final write = service.change([old.galleryUrl], session: service.currentSession, action: const FavoriteWriteAction.move(6));
    await pumpUntil(tester, () => shelf.posts.isNotEmpty);
    await pumpOperation(tester, logic.submitFavoriteKeyword('replacement'));
    final current = logic.visibleGalleries.first;
    expect(current, isNot(same(old)));
    expect(current.galleryUrl.url, old.galleryUrl.url);
    hold.complete();
    expect((await pumpOperation(tester, write)).items.single.isConfirmed, isTrue);
    expect(logic.visibleGalleries.first, same(current));
    expect(current.favoriteTagIndex, isNull);
  });

  _membershipTest('A searched folder needs a fresh site listing to restore a removed address', (tester, logic, site, shelf) async {
    await pumpOperation(tester, logic.submitFavoriteKeyword('coast'));
    final coast = logic.visibleGalleries.first;
    final service = ehRequest.favoriteWrites;
    Future<void> change(GalleryUrl address, FavoriteWriteAction action) async {
      final result = await pumpOperation(tester, service.change([address], session: service.currentSession, action: action));
      expect(result.items.single.isConfirmed, isTrue);
    }

    await change(coast.galleryUrl, const FavoriteWriteAction.move(6));
    final overlapping = Completer<String>();
    site.reply = (query) {
      if (query['next'] == '720-4') {
        return overlapping.future;
      }
      return favoritePageHtml([(71, 'Coast', 'Manga')]);
    };
    final pending = logic.loadMore();
    await pumpUntil(tester, () => site.queries.last['next'] == '720-4');
    try {
      await change(coast.galleryUrl, const FavoriteWriteAction.move(2));
      await change(coast.galleryUrl.copyWith(gid: 88), const FavoriteWriteAction.add(2));
      expect(logic.visibleGalleries, isNot(contains(coast)));
    } finally {
      overlapping.complete(favoritePageHtml([(71, 'Coast', 'Manga')], next: '810-2'));
      await pumpOperation(tester, pending);
    }
    expect(logic.visibleGalleries, isNot(contains(coast)));
    await pumpOperation(tester, logic.loadMore());
    expect(site.queries.last, {'favcat': '2', 'f_search': 'coast', 'next': '810-2'});
    expect(logic.visibleGalleries, contains(coast));
    expect(coast.favoriteTagIndex, 2);
    expect(logic.visibleGalleries.map((row) => row.gid), isNot(contains(88)));
  });

  test('favorite actions and outcomes are translated in every supported locale', () {
    final strings = LocaleText().keys;
    expect(strings.length, 6);
    for (final locale in strings.values) {
      for (final key in [
        'selectGalleries',
        'selectFavorites',
        'batchRemoveFavorites',
        'renameFavoriteFolders',
        'refreshFavoriteNames',
        'favoriteFolderNamesHint',
        'favoriteNamesRefreshed',
        'favoriteNamesRefreshFailed',
        'favoriteSettingsOpenFailed',
        'chooseFavoriteFolder',
        'manageFavorites',
        'addToFavoriteFolder',
        'moveToFavoriteFolder',
        'removeFromFavorites',
        'favoriteChangeResults',
        'favoriteUnchanged',
        'favoriteUnverified',
        'verifyFavoriteStatus',
        'previousFavoriteChange',
        'favoriteSourceChanged',
        'favoriteInOtherFolder',
        'notInFavorites',
        'favoriteStateChanged',
        'favoriteSourceFolderChanged',
        'favoriteAccessDenied',
        'favoriteQuotaReached',
        'favoriteRateLimited',
        'favoriteFormUnavailable',
        'favoriteConnectionFailed',
        'favoriteStopped',
        'favoriteStopRemaining',
      ]) {
        expect(locale[key], isNotEmpty, reason: key);
      }
      expect(locale['favoriteSelectionLimit'], contains('@limit'));
      expect(locale['confirmRemoveFavorites'], contains('@count'));
      expect(locale['favoriteFolderNamesHint'], contains('@site'));
      expect(locale['favoriteFolderNamesHint'], contains('@refresh'));
    }
  });

  for (final width in [380.0, 1240.0]) {
    testWidgets('Home checks favorite changes, guards the source and reopens an unknown receipt at ${width.toInt()}px', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(FavoriteBrowseSite.start))!;
      addTearDown(site.close);
      final shelf = _Shelf();
      site
        ..popup = shelf.popup
        ..popular = favoritePageHtml([(76, 'Weekly notebook', 'Manga')])
        ..reply = shelf.favorites
        ..search = shelf.search;

      final oldDownloads = galleryDownloadService;
      final oldQuickSearch = quickSearchService;
      final oldHistory = searchHistoryService;
      final oldProgress = readProgressService;
      final oldStyle = styleSetting;
      final oldPrefs = preferenceSetting;
      final oldAdvanced = advancedSetting;
      final oldFavorites = favoriteSetting;
      final oldBlock = localBlockRuleService;
      final oldToast = FToast().context;
      styleSetting = StyleSetting()
        ..layout.value = LayoutMode.desktop
        ..listMode.value = ListMode.listWithoutTags;
      preferenceSetting = PreferenceSetting()..defaultTab.value = TabBarIconNameEnum.history;
      advancedSetting = AdvancedSetting()
        ..inNoImageMode.value = true
        ..enableCheckClipboard.value = false;
      favoriteSetting = FavoriteSetting();
      localBlockRuleService = LocalBlockRuleService();
      final wide = width > 600;
      final locale = wide ? const Locale('en', 'US') : const Locale('ru', 'RU');
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        galleryDownloadService = oldDownloads;
        quickSearchService = oldQuickSearch;
        searchHistoryService = oldHistory;
        readProgressService = oldProgress;
        styleSetting = oldStyle;
        preferenceSetting = oldPrefs;
        advancedSetting = oldAdvanced;
        favoriteSetting = oldFavorites;
        localBlockRuleService = oldBlock;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });

      Finder key(String id) => find.byKey(ValueKey(id), skipOffstage: false);
      Finder button(int index, int gid) => key('gallery-favorite-card-$index-$gid');
      Finder save(int index, int gid) => key('gallery-read-later-card-$index-$gid');
      Finder row(int index, int gid) => key('gallery-download-row-$index-$gid');
      final select = find.byKey(const ValueKey('gallery-download-select'));
      final manage = find.byKey(const ValueKey('gallery-manage-favorites'));
      final dialog = find.byType(AlertDialog);
      Future<void> frames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      Future<void> click(Finder target) async {
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
        await frames();
      }

      Future<void> mountWindow() async {
        galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
        Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
        Get.put<SuperResolutionService>(superResolutionService, permanent: true);
        readProgressService = Get.put(ReadProgressService(), permanent: true);
        quickSearchService = Get.put(QuickSearchService(), permanent: true);
        searchHistoryService = SearchHistoryService();
        await tester.pumpWidget(GetMaterialApp(
          locale: locale,
          supportedLocales: [locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          translations: LocaleText(),
          navigatorObservers: [FullScreenPageObserver()],
          initialRoute: Routes.home,
          getPages: Routes.pages,
        ));
        await frames();
        expect(find.byType(HomePage), findsOneWidget);
      }

      Future<void> openTab(String name, IconData icon) async {
        if (wide) {
          await click(find.widgetWithIcon(IconButton, icon).first);
        } else {
          await click(find.widgetWithIcon(IconButton, Icons.menu).first);
          await click(find.widgetWithText(ListTile, name.tr));
        }
      }

      Future<void> search(String query) async {
        final field = wide ? key('macos-search-input') : find.byType(TextField).first;
        await tester.enterText(field, query);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await frames();
      }

      void status(int index, int gid, String label) {
        expect(find.descendant(of: key('favorite-result-$index-$gid'), matching: find.textContaining(label.tr)), findsOneWidget);
      }

      Future<void> results() async {
        await pumpUntil(
            tester, () => find.text('favoriteChangeResults'.tr).evaluate().isNotEmpty && find.byType(LinearProgressIndicator).hitTestable().evaluate().isEmpty);
        await frames();
      }

      Future<void> closeResult() => click(find.widgetWithText(TextButton, MaterialLocalizations.of(tester.element(dialog)).closeButtonLabel));
      Future<void> action(String label) async {
        await click(manage);
        await click(find.widgetWithText(ListTile, label.tr));
      }

      Future<void> moveFirst() async {
        await click(select);
        await click(row(0, 71).hitTestable());
        await action('moveToFavoriteFolder');
      }

      try {
        const localTag = TagData(namespace: 'artist', key: 'field notes');
        await pumpOperation(tester, localTagSubscriptionService.add(localTag));
        await localBlockRuleService.doInitBean();
        final rule = await pumpOperation(
            tester,
            localBlockRuleService.upsertBlockRule(
              LocalBlockRule(
                  groupId: 'hidden',
                  target: LocalBlockTargetEnum.gallery,
                  attribute: LocalBlockAttributeEnum.gid,
                  pattern: LocalBlockPatternEnum.equal,
                  expression: '99'),
            ));
        expect(rule.success, isTrue);
        expect(ehRequest.favoriteSession, isNotNull);
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        expect(site.queries, [{}]);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await mountWindow();
        await openTab('popular', Icons.whatshot_outlined);
        await pumpUntil(tester, () => save(0, 76).hitTestable().evaluate().isNotEmpty);
        expect(select, findsNothing);
        expect(button(0, 76), findsNothing);
        final beforePopular = List.of(site.requests);
        await click(save(0, 76));
        expect((await pumpOperation(tester, readLaterService.listEntries())).single.title, 'Weekly notebook');
        expect(site.requests, beforePopular);
        expect(dialog, findsNothing);
        await openTab('search', Icons.search);
        await search('notebooks');
        await pumpUntil(tester, () => save(0, 71).hitTestable().evaluate().isNotEmpty);
        final BasePageLogic searchLogic = wide ? Get.find<DesktopSearchPageLogic>().currentTabLogic : SearchPageMobileV2Logic.current!;
        // The desktop workspace drops exact duplicate addresses during publication.
        expect(searchLogic.visibleGalleries, hasLength(wide ? 3 : 4));
        expect(key('macos-search-download-71').hitTestable(), findsWidgets);
        expect(button(0, 71), findsNothing);

        // Keyboard activation saves the listing without opening details or the site form.
        final beforeSave = List.of(site.requests);
        final bookmark = find.descendant(of: save(0, 71), matching: find.byIcon(Icons.bookmark_add_outlined, skipOffstage: false), skipOffstage: false);
        Focus.of(tester.element(bookmark)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await frames();
        final saved = await pumpOperation(tester, readLaterService.listEntries());
        expect(saved.map((entry) => entry.title), ['Notebook', 'Weekly notebook']);
        expect(saved.first.galleryUrl.url, searchLogic.visibleGalleries.first.galleryUrl.url);
        expect(dialog, findsNothing);
        expect(site.requests, beforeSave);
        expect(shelf.reads, isEmpty);
        expect(shelf.posts, isEmpty);
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, isNull);
        await moveFirst();
        await click(key('favorite-target-5'));
        await results();
        status(0, 71, 'success');
        expect(shelf.posts, [(71, _normal, '5')]);
        expect(shelf.entries[(71, _normal)], (category: 5, note: _note));
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, 5);
        expect(searchLogic.visibleGalleries.last.favoriteTagIndex, isNull);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();
        expect(site.details, isEmpty);
        styleSetting.listMode.value = ListMode.waterfallFlowSmall;
        styleSetting.crossAxisCountInWaterFallFlow.value = 6;
        await frames();
        final download = key('macos-search-download-71').hitTestable().first;
        expect(tester.getRect(save(0, 71)).overlaps(tester.getRect(download)), isFalse);
        final beforeGrid = List.of(site.requests);
        await click(save(0, 71));
        await click(save(wide ? 2 : 3, 71));
        final fromGrid = await pumpOperation(tester, readLaterService.listEntries());
        expect(fromGrid.map((entry) => entry.title), ['Different token', 'Notebook', 'Weekly notebook']);
        expect(fromGrid.first.galleryUrl.url, searchLogic.visibleGalleries.last.galleryUrl.url);
        expect(site.requests, beforeGrid);
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, 5);
        expect(dialog, findsNothing);
        await moveFirst();
        await click(key('favorite-target-5'));
        await results();
        status(0, 71, 'favoriteUnchanged');
        expect(shelf.posts.length, 1);
        await closeResult();
        styleSetting.crossAxisCountInWaterFallFlow.value = null;
        styleSetting.listMode.value = ListMode.listWithoutTags;
        await frames();

        await click(select);
        expect(save(0, 71), findsNothing);
        expect(button(0, 71), findsNothing);
        for (final (index, gallery) in searchLogic.visibleGalleries.indexed) {
          await click(row(index, gallery.gid));
        }
        await action('addToFavoriteFolder');
        await click(key('favorite-target-3'));
        await results();
        status(0, 71, 'failed');
        status(0, 71, 'favoriteInOtherFolder');
        status(1, 72, 'success');
        if (!wide) {
          status(2, 72, 'galleryNotSubmitted');
          status(2, 72, 'duplicateGallerySelection');
        }
        status(wide ? 2 : 3, 71, 'success');
        expect(shelf.posts, [(71, _normal, '5'), (72, _normal, '3'), (71, _other, '3')]);
        expect(searchLogic.visibleGalleries.map((row) => row.favoriteTagIndex), [5, 3, if (!wide) 3, 3]);
        await closeResult();

        await click(select);
        await click(row(1, 72));
        await action('removeFromFavorites');
        expect(find.text('confirmRemoveFavorites'.trParams({'count': '1'})), findsOneWidget);
        final readsBeforeCancel = shelf.reads.length;
        await click(find.widgetWithText(TextButton, 'cancel'.tr));
        expect(shelf.reads.length, readsBeforeCancel);
        expect(shelf.posts.length, 3);
        await action('removeFromFavorites');
        await click(find.widgetWithText(FilledButton, 'removeFromFavorites'.tr));
        await results();
        status(0, 72, 'success');
        expect(shelf.posts.last, (72, _normal, 'favdel'));
        expect(searchLogic.visibleGalleries.map((row) => row.favoriteTagIndex), [5, null, if (!wide) null, 3]);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();

        // Replacing the query during preflight must cancel before a POST to either token.
        shelf.holdRead = Completer();
        final beforeHold = shelf.reads.length;
        await moveFirst();
        await click(key('favorite-target-4'));
        await pumpUntil(tester, () => shelf.reads.length > beforeHold);
        searchLogic.state.searchConfig.keyword = 'replacement';
        final replacement = searchLogic.handleClearAndRefresh();
        await frames();
        shelf.holdRead!.complete();
        shelf.holdRead = null;
        await pumpOperation(tester, replacement);
        await frames();
        expect(dialog, findsNothing);
        expect(searchLogic.visibleGalleries.single.galleryUrl.token, _other);
        expect(searchLogic.visibleGalleries.single.favoriteTagIndex, isNull);
        expect(shelf.posts.length, 4);

        await moveFirst();
        Future<void> signIn(int id, String hash) async {
          await pumpOperation(tester, ehRequest.storeEHCookies([Cookie('ipb_member_id', '$id'), Cookie('ipb_pass_hash', hash)]));
          userSetting.ipbMemberId.value = id;
          userSetting.ipbPassHash.value = hash;
          await frames();
          expect(ehRequest.favoriteSession, isNotNull);
        }

        await signIn(992, 'second-fixture-hash');
        await frames();
        expect(dialog, findsNothing);
        await signIn(991, 'synthetic-fixture-hash');
        await moveFirst();
        ehSetting.site.value = 'EX';
        await frames();
        expect(dialog, findsNothing);
        ehSetting.site.value = 'EH';
        await frames();
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(shelf.posts.length, 4);
        await search('blocked');
        await pumpUntil(tester, () => searchLogic.visibleGalleries.firstOrNull?.blockedByLocalRules == true);
        await frames();
        expect(button(0, 99), findsNothing);
        expect(save(0, 99), findsNothing);
        await click(select);
        expect(row(0, 99), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await frames();

        if (!wide) {
          styleSetting.listMode.value = ListMode.waterfallFlowSmall;
          styleSetting.crossAxisCountInWaterFallFlow.value = 6;
          await search('many');
          await pumpUntil(tester, () => searchLogic.visibleGalleries.length == 26);
          await frames();
          await click(select);
          for (var i = 0; i < 25; i++) {
            await click(row(i, 100 + i));
          }
          await click(manage);
          expect(find.widgetWithText(ListTile, 'addToFavoriteFolder'.tr), findsOneWidget);
          await click(find.widgetWithText(TextButton, 'cancel'.tr));
          await click(row(25, 125));
          await click(manage);
          expect(find.text('favoriteSelectionLimit'.trParams({'limit': '25'})), findsOneWidget);
          expect(find.widgetWithText(ListTile, 'addToFavoriteFolder'.tr), findsNothing);
          expect(shelf.posts.length, 4);
          await click(find.widgetWithText(TextButton, 'cancel'.tr));
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          styleSetting.crossAxisCountInWaterFallFlow.value = null;
          styleSetting.listMode.value = ListMode.listWithoutTags;
          await frames();
        }

        await search('notebooks');
        await pumpUntil(tester, () => save(0, 71).hitTestable().evaluate().isNotEmpty);
        shelf.loseNextReceipt = true;
        await moveFirst();
        await click(key('favorite-target-6'));
        await results();
        status(0, 71, 'favoriteUnverified');
        expect(shelf.posts.length, 5);
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(searchLogic.visibleGalleries.first.favoriteTagIndex, isNull);
        expect(favoriteSetting.favoriteCounts[6], 0);
        await closeResult();

        // Recreate the entire window, including its navigator and source controllers.
        final oldNavigator = Get.key.currentState;
        final oldService = ehRequest.favoriteWrites;
        await tester.pumpWidget(const SizedBox.shrink());
        Get.reset();
        leftRouting = Routing();
        rightRouting = Routing();
        await mountWindow();
        expect(identical(Get.key.currentState, oldNavigator), isFalse);
        expect(ehRequest.favoriteWrites, same(oldService));
        await openTab('favorite', Icons.favorite_outline);
        final favorites = Get.find<FavoritePageLogic>();
        await pumpUntil(tester, () => button(0, 71).hitTestable().evaluate().isNotEmpty);
        expect(save(0, 71), findsNothing);
        final beforeVerify = shelf.reads.length;
        await click(button(0, 71));
        status(0, 71, 'previousFavoriteChange');
        expect(key('favorite-target-6'), findsNothing);
        await click(find.widgetWithText(TextButton, 'verifyFavoriteStatus'.tr));
        await results();
        status(0, 71, 'success');
        expect(shelf.reads.length, beforeVerify + 1);
        expect(shelf.posts.length, 5);
        expect(favorites.visibleGalleries.first.favoriteTagIndex, 6);
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        await closeResult();

        if (!wide) {
          preferenceSetting.defaultTab.value = TabBarIconNameEnum.favorite;
          await click(button(0, 71));
          tester.view.physicalSize = const Size(1240, 800);
          await frames();
          expect(styleSetting.actualLayout, LayoutMode.desktop);
          expect(dialog, findsNothing);
          tester.view.physicalSize = Size(width, 800);
          await frames();
          expect(styleSetting.actualLayout, LayoutMode.mobileV2);
          expect(shelf.posts.length, 5);
        }

        await click(select);
        await click(row(0, 71));
        await action('removeFromFavorites');
        await pumpOperation(tester, favorites.setFavoriteSortOrder(FavoriteSortOrder.publishedTime));
        await frames();
        expect(dialog, findsNothing);
        expect(favorites.state.favoriteSortOrder, FavoriteSortOrder.publishedTime);
        expect(shelf.posts.length, 5);
        await click(key('favorite-loaded-category'));
        await click(find.widgetWithText(PopupMenuItem<String>, 'Non-H'.tr));
        await click(select);
        await click(row(1, 74));
        await click(find.widgetWithText(FilterChip, 'favoriteTitleOrder'.tr));
        await click(find.text('tapZoneActionPrevPage'.tr));
        await pumpUntil(tester, () => favorites.loadedPageCount == 2);
        await frames();
        expect(favorites.visibleGalleries.map((row) => row.gid), [75, 74, 71]);
        Finder mark(Finder tile, IconData icon) => find.descendant(of: tile, matching: find.byIcon(icon, skipOffstage: false), skipOffstage: false);
        expect(mark(row(-1, 75), Icons.check_box_outline_blank), findsOneWidget);
        expect(mark(row(1, 74), Icons.check_box), findsOneWidget);
        expect(row(2, 73), findsNothing);
        await click(row(0, 71));
        if (!wide) {
          tester.view.physicalSize = const Size(340, 650);
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          await frames();
        }
        await action('moveToFavoriteFolder');
        shelf.holdPost = Completer();
        await click(key('favorite-target-8'));
        await pumpUntil(tester, () => shelf.posts.length == 6);
        if (wide) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await frames();
        } else {
          await click(find.widgetWithText(TextButton, 'favoriteStopRemaining'.tr));
        }
        shelf.holdPost!.complete();
        shelf.holdPost = null;
        await results();
        status(0, 74, 'success');
        status(1, 71, 'galleryNotSubmitted');
        expect(shelf.posts.last, (74, _normal, '8'));
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(shelf.entries[(74, _normal)], (category: 8, note: 'second note'));
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(shelf.posts, [(71, _normal, '5'), (72, _normal, '3'), (71, _other, '3'), (72, _normal, 'favdel'), (71, _normal, '6'), (74, _normal, '8')]);
        await closeResult();
        await click(select);
        await click(row(1, 74));
        await click(row(0, 71));
        await action('moveToFavoriteFolder');
        shelf.holdPost = Completer();
        await click(key('favorite-target-4'));
        await pumpUntil(tester, () => shelf.posts.length == 7);
        final confirmed = ehRequest.favoriteWrites.changes.firstWhere((change) => change.item.gallery.gid == 74 && change.item.category == 4);
        if (wide) {
          final home = Get.find<DesktopLayoutPageLogic>();
          home.handleTapTabBarButton(home.state.icons.indexWhere((icon) => icon.routeName == Routes.history));
        } else {
          Get.find<MobileLayoutPageV2Logic>().handleTapTabBarButtonByRouteName(Routes.history);
        }
        await frames();
        expect(dialog, findsNothing);
        shelf.holdPost!.complete();
        shelf.holdPost = null;
        await pumpOperation(tester, confirmed);
        await frames();
        expect(shelf.posts.length, 7);
        expect(await pumpOperation(tester, localTagSubscriptionService.listTags()), [localTag]);
        expect(shelf.posts.last, (74, _normal, '4'));
        expect(
            shelf.reads,
            unorderedEquals([
              ...List.filled(8, (71, _normal)),
              ...List.filled(2, (71, _other)),
              ...List.filled(4, (72, _normal)),
              ...List.filled(4, (74, _normal)),
            ]));
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(favoriteSetting.favoriteCounts, shelf.counts);
        expect(site.details, isEmpty);
        // A saved search can use the favorites endpoint from the regular search screen.
        final folderSearch = SearchConfig(searchType: SearchType.favorite, searchFavoriteCategoryIndex: 2, keyword: 'notebook');
        await pumpOperation(tester, newSearch(rewriteSearchConfig: folderSearch, savedSearchName: 'Shelf notebooks', forceNewRoute: true));
        await pumpUntil(tester, () => site.queries.last['favcat'] == '2' && save(0, 71).hitTestable().evaluate().isNotEmpty);
        expect(button(0, 71).hitTestable(), findsNothing);
        final beforeStale = shelf.reads.length;
        await moveFirst();
        await click(key('favorite-target-8'));
        await results();
        expect(shelf.posts.length, 7);
        expect(shelf.entries[(71, _normal)], (category: 6, note: _note));
        expect(shelf.reads.skip(beforeStale), [(71, _normal)]);
        status(0, 71, 'favoriteSourceFolderChanged');
        await closeResult();
        expect(tester.takeException(), isNull);
      } finally {
        shelf.holdRead?.complete();
        shelf.holdPost?.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
