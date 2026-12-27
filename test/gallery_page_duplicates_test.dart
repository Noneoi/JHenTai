import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Pages logic;
  late TagQueries reads;
  setUp(() {
    reads = useTestTagLibrary();
    logic = _Pages();
    addTearDown(logic.onDelete);
  });

  test('cross-page identity includes the site, gid and token and leaves the source and same-page repeats intact', () async {
    final loaded = selectionGallery(10);
    final repeat = selectionGallery(10);
    final otherSite = selectionGallery(10, isEH: false);
    final otherToken = loaded.copyWith(galleryUrl: loaded.galleryUrl.copyWith(token: 'changed001'));
    final first = selectionGallery(9);
    final second = selectionGallery(9);
    expect(repeat.galleryUrl, isNot(same(loaded.galleryUrl)));
    logic.state.galleries.add(loaded);
    final rows = List<Gallery>.unmodifiable([repeat, otherSite, first, otherToken, second]);
    expect(await logic.postHandleNewGalleries(rows), [otherSite, first, otherToken, second]);
    expect(await logic.postHandleNewGalleries(rows, cleanDuplicate: false), [repeat, otherSite, first, otherToken, second]);
    expect(logic.state.galleries, [loaded]);
  });

  test('the Mac desktop gallery search still collapses a repeated row within the page', () async {
    final platform = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = platform);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final tab = DesktopSearchPageTabLogic(NewSearchArgument(rewriteSearchConfig: SearchConfig()), false);
    addTearDown(tab.onDelete);
    final first = selectionGallery(12);
    final rows = [first, selectionGallery(12), selectionGallery(13)];
    expect(await tab.postHandleNewGalleries(rows), [first, rows.last]);
    expect(await tab.postHandleNewGalleries(rows, cleanDuplicate: false), rows);
    tab.state.searchConfig.searchType = SearchType.watched;
    expect(await tab.postHandleNewGalleries(rows), rows);
  });

  test('a small page against a long list and the reverse match the reference order for both duplicate policies', () async {
    final platform = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = platform);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final tab = DesktopSearchPageTabLogic(NewSearchArgument(rewriteSearchConfig: SearchConfig()), false);
    addTearDown(tab.onDelete);
    for (final (loadedCount, pageCount) in [(2000, 4), (4, 2000), (100, 100)]) {
      final loaded = List.generate(loadedCount, (i) => selectionGallery(i + 1));
      final last = loaded.last;
      final page = [
        selectionGallery(last.gid),
        last.copyWith(galleryUrl: last.galleryUrl.copyWith(isEH: false)),
        last.copyWith(galleryUrl: last.galleryUrl.copyWith(token: 'changed002')),
        for (var i = 0; i < pageCount; i++) selectionGallery(loadedCount + 1 + i ~/ 2),
        selectionGallery(1),
      ];
      final addresses = loaded.map((row) => row.galleryUrl.url).toSet();
      logic.state.galleries = loaded;
      tab.state.galleries = loaded;
      final ordinary = page.where((row) => !addresses.contains(row.galleryUrl.url)).toList();
      final desktop = page.where((row) => addresses.add(row.galleryUrl.url)).toList();
      expect(await logic.postHandleNewGalleries(page), ordinary);
      expect(await tab.postHandleNewGalleries(page), desktop);
      expect(await tab.postHandleNewGalleries([selectionGallery(1), selectionGallery(1)]), isEmpty);
      expect(page, hasLength(pageCount + 4));
    }
  });

  test('prepending and appending overlapping pages preserve positions and advance even an all-repeat cursor', () async {
    final selected = selectionGallery(10);
    logic.state
      ..galleries = [selected]
      ..prevGid = '11'
      ..nextGid = '9';
    final before = selectionGallery(11);
    final after = selectionGallery(9);
    logic.reply = Future.value(GalleryPageInfo(galleries: [before, selectionGallery(10)], prevGid: '12'));
    await logic.loadBefore();
    expect(logic.state.firstGalleryIndex, -1);
    expect(logic.gallerySelectionPosition(selected, 1), 0);
    final overlap = [selectionGallery(10), after];
    logic.reply = Future.value(GalleryPageInfo(galleries: overlap, nextGid: '8'));
    await logic.loadMore();
    expect(overlap, hasLength(2));
    logic.reply = Future.value(GalleryPageInfo(galleries: [selectionGallery(9)], nextGid: '7'));
    await logic.loadMore();
    expect(logic.requests, [('11', null), (null, '9'), (null, '8')]);
    expect(logic.state.galleries, [before, selected, after]);
    expect(logic.state.prevGid, '12');
    expect(logic.state.nextGid, '7');
    expect(logic.state.loadingState, LoadingState.idle);
    expect(logic.isCurrentGalleryAt(0, selected), isTrue);
  });

  test('a refresh owns the result even when an older continuation finishes later', () async {
    final stale = Completer<GalleryPageInfo>();
    logic.state
      ..galleries = [selectionGallery(3)]
      ..nextGid = '2';
    logic.reply = stale.future;
    final loading = logic.loadMore();
    final replacement = selectionGallery(3);
    logic.reply = Future.value(GalleryPageInfo(galleries: [replacement], nextGid: '4'));
    await logic.handleRefresh();
    stale.complete(GalleryPageInfo(galleries: [selectionGallery(2)], nextGid: '1'));
    await loading;
    expect(logic.state.galleries, [replacement]);
    expect(logic.state.nextGid, '4');
    expect(logic.state.loadingState, LoadingState.idle);
    expect(logic.state.refreshState, LoadingState.idle);
  });

  test('a page already translating when refreshed cannot append rows or advance the new cursor', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    reads.onTagRead = () {
      started.complete();
      return release.future;
    };
    final old = selectionGallery(2);
    old.tags['artist'] = [GalleryTag(tagData: const TagData(namespace: 'artist', key: 'old'))];
    logic.reply = Future.value(GalleryPageInfo(galleries: [old], nextGid: '1'));
    final pending = logic.loadMore();
    await started.future.timeout(const Duration(seconds: 5));
    final newest = selectionGallery(4);
    logic.reply = Future.value(GalleryPageInfo(galleries: [newest], nextGid: '3'));
    try {
      await logic.handleRefresh().timeout(const Duration(seconds: 5));
    } finally {
      release.complete();
    }
    await pending;
    expect(logic.state.galleries, [newest]);
    expect(logic.state.nextGid, '3');
    expect(logic.state.loadingState, LoadingState.idle);
  });
}

class _Pages extends GalleryPageLogic {
  late Future<GalleryPageInfo> reply;
  final requests = <(String?, String?)>[];

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) {
    requests.add((prevGid, nextGid));
    return reply;
  }
}
