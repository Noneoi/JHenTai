import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/favorite_write_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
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
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_favorite_dialog.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
import 'package:jhentai/src/widget/icon_text_button.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/favorite_form.dart';
import 'fixtures/favorite_pages.dart';
import 'fixtures/gallery_selection.dart';
import 'fixtures/linked_gallery_pages.dart';
import 'fixtures/pump_io.dart';

const _eh = 'e-hentai.org', _ex = 'exhentai.org';
const _ehNote = '  inland & forest  ', _exNote = '  estuary + coast\n苇  ';
const _gid = 71;
const _token = 'fixture001';
GalleryUrl _address(String host) => GalleryUrl(isEH: host == _eh, gid: _gid, token: _token);
String _title(String host) => host == _eh ? 'Inland field notes' : 'Estuary field notes';

class _Shelves {
  final entries = {
    _eh: (category: 2, note: _ehNote),
    _ex: (category: 5, note: _exNote),
  };
  final lists = <String>[];
  final forms = <(String, String)>[];
  bool refuseNextPost = false;

  String list(HttpRequest request) {
    final host = request.requestedUri.host;
    lists.add(host);
    final category = entries[host]!.category;
    return favoritePageHtml([(_gid, _title(host), 'Non-H')], folderAt: (_) => category)
        .replaceFirst(_address(_eh).url, _address(host).url)
        .replaceFirst(
            '<div class="fp">Sample folder</div>',
            [
              for (var i = 0; i < 10; i++) '<div class="fp"><div>${i == category ? 1 : 0}</div><div>Shelf $i</div></div>',
              '<div class="fp"><div>0</div><div>All</div></div>',
            ].join());
  }

  String detail(GalleryUrl gallery) {
    final category = entries[gallery.isEH ? _eh : _ex]!.category;
    return '${detailPageHtml(gallery)}<div id="fav"><div class="i" style="background-position:0px -${2 + category * 19}px"></div>'
        '<a id="favoritelink">Shelf $category</a></div>';
  }

  Future<bool> popup(HttpRequest request) async {
    final host = request.requestedUri.host;
    expectSync(request.uri.queryParameters, {'gid': '$_gid', 't': _token, 'act': 'addfav'});
    if (request.method == 'GET') {
      forms.add((host, 'GET'));
      request.response.write(favoritePopupHtml(_address(host), entries[host]));
    } else {
      expectSync(request.method, 'POST');
      final form = Uri.splitQueryString(await utf8.decoder.bind(request).join());
      forms.add((host, 'POST ${form['favcat']}'));
      if (refuseNextPost) {
        refuseNextPost = false;
        expectSync(form['favnote'], entries[host]!.note);
        request.response.statusCode = HttpStatus.serviceUnavailable;
        return false;
      }
      if (form['favcat'] == 'favdel') {
        entries.remove(host);
      } else {
        entries[host] = (category: int.parse(form['favcat']!), note: form['favnote']!);
      }
      request.response.write('<script>window.close();</script>');
    }
    return false;
  }

  void expectForms(String host, List<String> operations) {
    expect(forms, [for (final op in operations) (host, op)]);
    forms.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final width in [380.0, 1240.0]) {
    testWidgets('The detail heart, read later and returning card keep the selected site at ${width.toInt()}px', (tester) async {
      final fixture = (await tester.runAsync(GallerySelectionFixture.create))!;
      addTearDown(fixture.close);
      final site = (await tester.runAsync(() => FavoriteBrowseSite.start(allowEx: true)))!;
      addTearDown(site.close);
      final shelves = _Shelves();
      site
        ..favoritePage = shelves.list
        ..detail = shelves.detail
        ..popup = shelves.popup;
      ehSetting.site.value = 'EX';
      ehSetting.redirect2Eh.value = true;
      final oldDownloads = galleryDownloadService;
      final oldSearch = quickSearchService;
      final oldProgress = readProgressService;
      final oldHistory = searchHistoryService;
      final oldPrefs = preferenceSetting;
      final oldStyle = styleSetting;
      final oldAdvanced = advancedSetting;
      final oldFavorite = favoriteSetting;
      final oldBlock = localBlockRuleService;
      final oldToast = FToast().context;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(() {
        tester.view.reset();
        galleryDownloadService = oldDownloads;
        quickSearchService = oldSearch;
        readProgressService = oldProgress;
        searchHistoryService = oldHistory;
        preferenceSetting = oldPrefs;
        styleSetting = oldStyle;
        advancedSetting = oldAdvanced;
        favoriteSetting = oldFavorite;
        localBlockRuleService = oldBlock;
        FToast().context = oldToast;
        leftRouting = Routing();
        rightRouting = Routing();
      });

      final details = find.byType(DetailsPage);
      final heart = find.descendant(
          of: details,
          matching: find.byWidgetPredicate(
            (w) => w is IconTextButton && (w.icon.icon == Icons.favorite || w.icon.icon == Icons.favorite_border),
          ));
      Finder card(String host) => find.byWidgetPredicate((w) => w is EHGalleryListCard && w.gallery.title == _title(host), skipOffstage: false);
      Future<void> click(Finder target) async {
        await pumpUntil(tester, () => target.evaluate().length == 1);
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target.hitTestable(), kind: PointerDeviceKind.mouse);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      Future<void> changeFromCard(String host, int? folder, {bool stale = false}) async {
        final action = folder == null ? 'remove-favorite' : 'favorite';
        await click(find.byKey(ValueKey('gallery-$action-card-0-71'), skipOffstage: false));
        await click(folder == null ? find.widgetWithText(FilledButton, 'removeFromFavorites'.tr) : find.byKey(ValueKey('favorite-target-$folder')));
        final result = find.byKey(const ValueKey('favorite-result-0-71'));
        await pumpUntil(tester, () => result.evaluate().isNotEmpty);
        expect(find.descendant(of: result, matching: find.textContaining((stale ? 'favoriteSourceFolderChanged' : 'success').tr)), findsOneWidget);
        await click(find.widgetWithText(TextButton, MaterialLocalizations.of(tester.element(find.byType(AlertDialog))).closeButtonLabel));
        shelves.expectForms(host, ['GET', if (!stale) ...['POST ${folder ?? 'favdel'}', 'GET']]);
      }

      Future<void> loaded() => pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.success);
      Future<void> changed(int count) =>
          pumpUntil(tester, () => shelves.forms.length == count && DetailsPageLogic.current?.state.favoriteState == LoadingState.idle);
      Future<void> back() => click(find.descendant(of: details, matching: find.byType(BackButton)));
      Future<void> save() async {
        await click(find.descendant(of: details, matching: find.byType(PopupMenuButton<int>)));
        await click(find.text('addToReadLater'.tr));
      }

      Future<Map<String, String>> saved() async => {
            for (final row in await pumpOperation(tester, readLaterService.listEntries())) row.galleryUrl.url: row.title,
          };
      Future<int?> cachedFolder(String host) => pumpOperation(
          tester,
          ehRequest.readCachedDetailPage<int?>(
            galleryUrl: _address(host).url,
            parser: (headers, data) => EHSpiderParser.detailPage2GalleryAndDetailAndApikey(headers, data).galleryDetails.favoriteTagIndex,
          ));
      Future<void> openUrl(String host, {Gallery? cachedListing}) async {
        toRoute<void>(Routes.details, arguments: DetailsPageArgument(galleryUrl: _address(host), gallery: cachedListing), offAllBefore: false);
        await tester.pump();
        await loaded();
        // A cached response may beat the slide-in of the rightmost primary action.
        await pumpUntil(tester, () => heart.hitTestable().evaluate().length == 1);
      }

      try {
        styleSetting = StyleSetting()
          ..layout.value = LayoutMode.desktop
          ..listMode.value = ListMode.listWithoutTags;
        preferenceSetting = PreferenceSetting()
          ..defaultTab.value = TabBarIconNameEnum.favorite
          ..enableDefaultFavorite.value = true;
        advancedSetting = AdvancedSetting()
          ..inNoImageMode.value = true
          ..enableCheckClipboard.value = false;
        favoriteSetting = FavoriteSetting();
        localBlockRuleService = LocalBlockRuleService();
        await localBlockRuleService.doInitBean();
        userSetting.defaultFavoriteIndex.value = 2;
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        galleryDownloadService = Get.put<GalleryDownloadService>(fixture.service, permanent: true);
        Get.put<ArchiveDownloadService>(archiveDownloadService, permanent: true);
        Get.put<SuperResolutionService>(superResolutionService, permanent: true);
        readProgressService = Get.put(ReadProgressService(), permanent: true);
        quickSearchService = Get.put(QuickSearchService(), permanent: true);
        searchHistoryService = SearchHistoryService();
        await tester.pumpWidget(GetMaterialApp(
          locale: const Locale('en', 'US'),
          supportedLocales: const [Locale('en', 'US')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          translations: LocaleText(),
          navigatorObservers: [FullScreenPageObserver()],
          initialRoute: Routes.home,
          getPages: Routes.pages,
        ));
        await click(card(_ex));
        await loaded();
        final listing = tester.widget<EHGalleryListCard>(card(_ex)).gallery;
        final mirror = DetailsPageLogic.current!.state.galleryDetails!;
        expect(shelves.lists, everyElement(_ex));
        expect(site.details.map((g) => g.url), [_address(_eh).url]);
        expect(mirror.favoriteTagIndex, 2);
        expect(find.descendant(of: heart, matching: find.text('Shelf 5')), findsOneWidget);
        await save();
        expect(await saved(), {_address(_ex).url: _title(_ex)});
        shelves.expectForms(_ex, []);

        // The first write leaves the source unchanged. Checking it reads once; only the next click may write.
        final writes = ehRequest.favoriteWrites;
        final session = writes.currentSession!;
        final origin = listing.galleryUrl;
        final page = DetailsPageLogic.current!;
        shelves.refuseNextPost = true;
        await click(heart);
        await pumpUntil(tester, () => page.state.favoriteState == LoadingState.error);
        expect(writes.pendingVerification(session, origin), isNotNull);
        shelves.expectForms(_ex, ['GET', 'POST 2', 'GET']);
        await click(heart);
        await pumpUntil(tester, () => writes.pendingVerification(session, origin) == null && page.state.favoriteState == LoadingState.error);
        shelves.expectForms(_ex, ['GET']);
        expect(shelves.entries[_ex], (category: 5, note: _exNote));

        // The target is already selected on EH. On EX this heart must move, keeping the EX note.
        await click(heart);
        await changed(3);
        shelves.expectForms(_ex, ['GET', 'POST 2', 'GET']);
        expect(shelves.entries[_ex], (category: 2, note: _exNote));

        preferenceSetting.enableDefaultFavorite.value = false;
        final chooser = find.byType(EHFavoriteDialog);
        Finder tile(int index) => find.descendant(of: chooser, matching: find.widgetWithText(ListTile, 'Shelf $index'));
        final note = find.descendant(of: chooser, matching: find.byType(TextField));
        final saveNote = find.descendant(of: chooser, matching: find.widgetWithText(TextButton, 'OK'));
        Future<void> openChooser() async {
          await click(heart);
          await pumpUntil(tester, () => note.evaluate().isNotEmpty);
        }

        // A second client moved this favorite while the detail still shows shelf 2.
        shelves.entries[_ex] = (category: 8, note: 'new source note');
        await openChooser();
        expect(tester.widget<ListTile>(tile(8)).selected, isTrue);
        expect(tester.widget<TextField>(note).controller!.text, 'new source note');
        await tester.enterText(note, _exNote);
        await click(saveNote);
        await changed(4);
        shelves.expectForms(_ex, ['GET', 'GET', 'POST 8', 'GET']);
        expect(shelves.entries[_ex], (category: 8, note: _exNote));

        // Even an unchanged OK must not undo a move made after the editor opened.
        await openChooser();
        shelves.entries[_ex] = (category: 5, note: _exNote);
        await click(saveNote);
        await pumpUntil(tester, () => page.state.favoriteState == LoadingState.error);
        shelves.expectForms(_ex, ['GET', 'GET']);
        expect(shelves.entries[_ex], (category: 5, note: _exNote));

        await openChooser();
        await click(tile(6));
        await changed(4);
        shelves.expectForms(_ex, ['GET', 'GET', 'POST 6', 'GET']);
        expect(mirror.favoriteTagIndex, 2);
        expect(await cachedFolder(_eh), 2);
        expect(await cachedFolder(_ex), isNull);
        expect(listing.favoriteTagIndex, 6);
        expect(listing.galleryUrl.url, _address(_ex).url);

        if (width > 600) {
          await changeFromCard(_ex, 8);
          expect(find.descendant(of: heart, matching: find.text('Shelf 8')), findsOneWidget);
          expect(mirror.favoriteTagIndex, 2);
        }
        await back();
        await changeFromCard(_ex, 7);
        expect(shelves.entries, {_eh: (category: 2, note: _ehNote), _ex: (category: 7, note: _exNote)});

        // A direct EX link has no listing to supply its current folder. Read it only on demand.
        await openUrl(_ex);
        expect(DetailsPageLogic.current!.state.gallery, isNull);
        shelves.expectForms(_ex, []);
        preferenceSetting.enableDefaultFavorite.value = true;
        userSetting.defaultFavoriteIndex.value = 7;
        expect(find.descendant(of: heart, matching: find.byIcon(Icons.favorite_border)), findsOneWidget);
        await click(heart);
        await changed(1);
        shelves.expectForms(_ex, ['GET']);
        expect(find.descendant(of: heart, matching: find.text('Shelf 7')), findsOneWidget);
        expect(shelves.entries[_ex], (category: 7, note: _exNote));
        await back();

        preferenceSetting.enableDefaultFavorite.value = false;
        await openUrl(_ex);
        await click(heart);
        await pumpUntil(tester, () => note.evaluate().isNotEmpty);
        expect(tester.widget<ListTile>(tile(7)).selected, isTrue);
        expect(tester.widget<TextField>(note).controller!.text, _exNote);
        await click(tile(3));
        await changed(4);
        shelves.expectForms(_ex, ['GET', 'GET', 'POST 3', 'GET']);
        expect(find.descendant(of: heart, matching: find.text('Shelf 3')), findsOneWidget);
        await back();

        // The active EX session cannot write to an explicitly opened EH address.
        preferenceSetting.enableDefaultFavorite.value = true;
        await pumpOperation(tester, ehRequest.removeCacheByGalleryUrlAndPage(_address(_eh).url, 0));
        site.detail = (gallery) => gallery.isEH ? '' : shelves.detail(gallery);
        final beforeFallback = site.details.length;
        await openUrl(_eh, cachedListing: listing);
        expect(DetailsPageLogic.current!.state.gallery, isNull);
        expect(site.details.skip(beforeFallback).map((g) => g.url), [_address(_eh).url, _address(_ex).url]);
        await click(heart);
        await pumpUntil(tester, () => DetailsPageLogic.current?.state.favoriteState == LoadingState.error);
        shelves.expectForms(_ex, []);
        await back();

        site.detail = shelves.detail;
        ehSetting.site.value = 'EH';
        await click(card(_eh));
        await loaded();
        expect(shelves.lists, contains(_eh));
        expect(find.descendant(of: heart, matching: find.text('Shelf 2')), findsOneWidget);
        await save();
        expect(await saved(), {_address(_ex).url: _title(_ex), _address(_eh).url: _title(_eh)});
        if (width > 600) {
          final source = DetailsPageLogic.current!.state;
          await changeFromCard(_eh, 6);
          expect(source.gallery!.favoriteTagIndex, 6);
          expect(source.galleryDetails!.favoriteTagIndex, 6);
          expect(find.descendant(of: heart, matching: find.text('Shelf 6')), findsOneWidget);
        }
        userSetting.defaultFavoriteIndex.value = 4;
        await click(heart);
        await changed(3);
        shelves.expectForms(_eh, ['GET', 'POST 4', 'GET']);
        expect(await cachedFolder(_ex), 3);
        expect(await cachedFolder(_eh), isNull);
        expect(shelves.entries, {_eh: (category: 4, note: _ehNote), _ex: (category: 3, note: _exNote)});

        preferenceSetting.enableDefaultFavorite.value = false;
        await click(heart);
        await pumpUntil(tester, () => note.evaluate().isNotEmpty);
        expect(tester.widget<TextField>(note).controller!.text, _ehNote);
        ehSetting.site.value = 'EX';
        await click(tile(8));
        shelves.expectForms(_eh, ['GET']);
        expect(shelves.entries, {_eh: (category: 4, note: _ehNote), _ex: (category: 3, note: _exNote)});
        await back();
        await pumpUntil(tester, () => card(_ex).hitTestable().evaluate().isNotEmpty);

        // A direct, same-site detail explicitly offers to add this gallery.
        ehSetting.redirect2Eh.value = false;
        await pumpOperation(tester, ehRequest.removeCacheByGalleryUrlAndPage(_address(_ex).url, 0));
        if (width > 600) {
          // The right column was opened directly and shares no row with the listing.
          await openUrl(_ex);
          final direct = DetailsPageLogic.current!;
          expect(direct.state.gallery, isNull);
          await changeFromCard(_ex, 6);
          expect(direct.state.galleryDetails!.favoriteTagIndex, 6);
          expect(find.descendant(of: heart, matching: find.text('Shelf 6')), findsOneWidget);

          final alternate = _address(_ex).copyWith(token: 'fixture002');
          site.popup = (request) {
            expectSync(request.uri.queryParameters['t'], alternate.token);
            expectSync(request.method, 'GET');
            request.response.write(favoritePopupHtml(alternate, (category: 9, note: 'other edition')));
            return false;
          };
          final other = await pumpOperation(tester, writes.change([alternate], session: writes.currentSession, action: const FavoriteWriteAction.setCategory(9)));
          expect(other.items.single.isConfirmed, isTrue);
          site.popup = shelves.popup;
          expect(direct.displayedFavorite.index, 6);
          shelves.entries[_ex] = (category: 5, note: _exNote);
          await changeFromCard(_ex, null, stale: true);
          expect(direct.displayedFavorite.index, 6);
          shelves.entries[_ex] = (category: 6, note: _exNote);
          await changeFromCard(_ex, null);
          expect(direct.state.galleryDetails!.isFavorite, isFalse);
          expect(find.descendant(of: heart, matching: find.byIcon(Icons.favorite_border)), findsOneWidget);

          // With the old folder as default, the next click must add, never try to remove again.
          preferenceSetting.enableDefaultFavorite.value = true;
          userSetting.defaultFavoriteIndex.value = 6;
          await click(heart);
          await changed(3);
          shelves.expectForms(_ex, ['GET', 'POST 6', 'GET']);
          expect(shelves.entries[_ex], (category: 6, note: ''));
          preferenceSetting.enableDefaultFavorite.value = false;
          await back();
          expect(direct.isClosed, isTrue);
        }
        shelves.entries.remove(_ex);
        site.detail = (gallery) => '${detailPageHtml(gallery)}<div id="fav"><div class="i"></div><a id="favoritelink">Add to Favorites</a></div>';
        await openUrl(_ex);
        final listsBefore = shelves.lists.length;
        final longName = 'Long folder name with more than one line ' * 4;
        favoriteSetting.favoriteTagNames[9] = longName;
        await click(heart);
        expect(tile(3), findsOneWidget);
        expect(find.descendant(of: chooser, matching: find.text(longName)), findsOneWidget);
        expect(tester.widget<EHFavoriteDialog>(chooser).loadFavorite, isNull);
        shelves.expectForms(_ex, []);
        await click(find.descendant(of: chooser, matching: find.byIcon(Icons.edit_note)));
        await tester.enterText(note, _exNote);
        await click(tile(3));
        await changed(3);
        shelves.expectForms(_ex, ['GET', 'POST 3', 'GET']);
        expect(shelves.lists.length, listsBefore);
        expect(shelves.entries[_ex], (category: 3, note: _exNote));
        await back();

        // A second client already added it. Cold statistics are a separate request.
        shelves.entries[_ex] = (category: 8, note: _exNote);
        favoriteSetting = FavoriteSetting();
        await openUrl(_ex);
        await click(heart);
        final choices = find.descendant(of: chooser, matching: find.byWidgetPredicate((w) => w is ListTile && w.onTap != null));
        expect(choices, findsNWidgets(10));
        await pumpUntil(tester, () => favoriteSetting.inited && tile(3).evaluate().isNotEmpty);
        expect(shelves.lists.length, listsBefore + 1);
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
        expect(chooser, findsNothing);
        shelves.expectForms(_ex, []);
        await click(heart);
        await click(tile(6));
        await pumpUntil(tester, () => DetailsPageLogic.current!.state.favoriteState == LoadingState.error);
        shelves.expectForms(_ex, ['GET']);
        expect(shelves.entries[_ex], (category: 8, note: _exNote));
        await openChooser();
        expect(tester.widget<ListTile>(tile(8)).selected, isTrue);
        expect(tester.widget<TextField>(note).controller!.text, _exNote);
        await click(tile(6));
        await changed(4);
        shelves.expectForms(_ex, ['GET', 'GET', 'POST 6', 'GET']);
        expect(shelves.entries[_ex], (category: 6, note: _exNote));
        site.favoritePage = (request) => shelves.list(request).replaceFirst('Shelf 6', longName);
        await pumpOperation(tester, favoriteSetting.fetchDataFromEH());
        expect(find.descendant(of: heart, matching: find.text(longName)), findsOneWidget);
        await back();

        // A matching source URL without a favorite control is still inconclusive.
        site.detail = detailPageHtml;
        await openUrl(_ex);
        await openChooser();
        expect(tester.widget<TextField>(note).controller!.text, _exNote);
        shelves.expectForms(_ex, ['GET']);
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
        await back();

        await pumpOperation(tester, ehRequest.removeCacheByGalleryUrlAndPage(_address(_ex).url, 0));
        site.detail = (gallery) => detailPageHtml(gallery.copyWith(token: 'fixture002'));
        toRoute<void>(Routes.details, arguments: DetailsPageArgument(galleryUrl: _address(_ex)), offAllBefore: false);
        await pumpUntil(tester, () => DetailsPageLogic.current?.state.loadingState == LoadingState.error);
        expect(DetailsPageLogic.current!.state.galleryDetails, isNull);
        shelves.expectForms(_ex, []);
        await back();
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpOperation(tester, site.close());
        await pumpOperation(tester, fixture.close());
        await tester.pump(const Duration(seconds: 6));
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: !Platform.isMacOS);
  }
}
