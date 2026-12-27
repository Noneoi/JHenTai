import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/pages/history/history_page_logic.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';
import 'fixtures/tag_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _History store;
  late _Page logic;
  setUp(() {
    useTestTagLibrary();
    final previous = historyService;
    store = _History();
    historyService = store;
    logic = _Page();
    addTearDown(() {
      historyService = previous;
      logic.onDelete();
    });
  });

  for (final gid in [1, 50, 100]) {
    test('deleting row $gid from the first 100 keeps row 101 reachable exactly once', () async {
      await _seed(101);
      await logic.loadMore();
      final rows = logic.state.galleries;
      final key = logic.state.galleryCollectionKey;
      expect(logic.ids, _ids(100));
      await logic.delete(gid);
      expect(store.requests, [0]);
      expect(logic.ids, _ids(100, except: {gid}));
      await logic.loadMore();
      expect(logic.ids, _ids(101, except: {gid}));
      expect(logic.state.galleries, same(rows));
      expect(logic.state.galleryCollectionKey, same(key));
      expect(logic.state.loadingState, LoadingState.noMore);
      expect(logic.state.nextPageIndexToLoad, isNull);
      await logic.loadMore();
      expect(store.requests, [0, 0]);
    });
  }

  test('a prepend and failed refresh retain the pending overlap from consecutive deletions', () async {
    await _seed(301);
    logic.state.pageCount = 4;
    await logic.jumpPageByIndex(1);
    await logic.delete(132);
    await logic.delete(198);
    await logic.loadBefore();
    expect(logic.ids, _ids(200, except: {132, 198}));
    store.failRead = true;
    await logic.handleRefresh();
    expect(logic.state.refreshState, LoadingState.error);
    expect(logic.ids, _ids(200, except: {132, 198}));
    store.failRead = false;
    await logic.loadMore();
    await logic.loadMore();
    expect(logic.ids, _ids(301, except: {132, 198}));
    expect(store.requests, [1, 0, 0, 1, 2]);
    expect(logic.state.loadingState, LoadingState.noMore);
  });

  test('more than one page of removals rewinds by the necessary number of pages only', () async {
    await _seed(301);
    await logic.loadMore();
    await logic.loadMore();
    for (var gid = 1; gid <= 101; gid++) {
      await logic.delete(gid);
    }
    expect(store.requests, [0, 1]);
    await logic.loadMore();
    await logic.loadMore();
    expect(logic.ids, _ids(301).skip(101));
    expect(store.requests, [0, 1, 0, 1]);
  });

  test('a successful refresh resets the adjustment and a failed deletion leaves the range retryable', () async {
    await _seed(201);
    await logic.loadMore();
    store.failDelete = true;
    await logic.delete(3);
    expect(logic.ids, _ids(100));
    store.failDelete = false;
    await logic.delete(3);
    await logic.handleRefresh();
    await logic.loadMore();
    expect(logic.ids, _ids(201, except: {3}));
    expect(store.requests, [0, 0, 1]);
  });

  test('a damaged first page and a filtered second page advance to readable history with a single count', () async {
    await _seed(201);
    store.damagedPages.add(0);
    logic.blockedPageStart = 101;
    await logic.loadMore();
    expect(logic.ids, [101, 201]);
    expect(logic.state.galleries.first.blockedByLocalRules, isTrue);
    expect(logic.state.galleries.last.blockedByLocalRules, isFalse);
    expect(logic.state.loadingState, LoadingState.noMore);
    expect(store.requests, [0, 1, 2]);
    expect(store.counts, 1);
  });

  test('a fully damaged history stops after a single forward pass and permits an explicit retry', () async {
    await _seed(201);
    store.damagedPages.addAll([0, 1, 2]);
    await logic.loadMore();
    expect(store.requests, [0, 1, 2]);
    expect(logic.state.loadingState, LoadingState.noData);
    expect(logic.state.nextPageIndexToLoad, 0);
    store.damagedPages.clear();
    await logic.loadMore();
    expect(logic.ids, _ids(100));
    expect(store.requests, [0, 1, 2, 0]);
  });

  test('a completely empty previous page advances backwards without disturbing the end of the range', () async {
    await _seed(201);
    logic.state.pageCount = 3;
    store.damagedPages.add(1);
    await logic.jumpPageByIndex(2);
    await logic.loadBefore();
    expect(logic.ids, [..._ids(100), 201]);
    expect(logic.state.prevPageIndexToLoad, isNull);
    expect(logic.state.nextPageIndexToLoad, isNull);
    expect(logic.state.loadingState, LoadingState.noMore);
    expect(store.requests, [2, 1, 0]);
    expect(store.counts, 2);
  });

  test('a jump into a damaged tail can still display the nearest earlier page', () async {
    await _seed(201);
    logic.state.pageCount = 3;
    store.damagedPages.add(2);
    await logic.jumpPageByIndex(2);
    expect(logic.ids, _ids(200).skip(100));
    expect(logic.state.prevPageIndexToLoad, 0);
    expect(logic.state.nextPageIndexToLoad, isNull);
    expect(store.requests, [2, 1]);
    expect(store.counts, 1);
  });

  test('a last visible deletion can fill from another page without a last card to trigger loading', () async {
    await _seed(101);
    logic.state.pageCount = 2;
    await logic.jumpPageByIndex(1);
    await logic.delete(101);
    expect(logic.ids, _ids(100));
    expect(logic.state.loadingState, LoadingState.noMore);
    expect(store.requests, [1, 0]);
  });
}

Iterable<int> _ids(int count, {Set<int> except = const {}}) => Iterable.generate(count, (i) => i + 1).where((gid) => !except.contains(gid));

Future<void> _seed(int count) => appDb.batch((batch) {
      final newest = DateTime.utc(2026, 1, 2);
      batch.insertAll(appDb.galleryHistoryV2, [
        for (final gid in _ids(count))
          GalleryHistoryV2Data(
            gid: gid,
            jsonBody: jsonEncode(gallery2GalleryHistoryModel(selectionGallery(gid))),
            lastReadTime: newest.subtract(Duration(seconds: gid)).toIso8601String(),
          ),
      ]);
    });

class _History extends HistoryService {
  final requests = <int>[];
  final damagedPages = <int>{};
  int counts = 0;
  bool failRead = false;
  bool failDelete = false;

  @override
  Future<int> getPageCount() {
    counts++;
    return super.getPageCount();
  }

  @override
  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    requests.add(pageIndex);
    if (failRead) {
      throw StateError('synthetic read failure');
    }
    final rows = await super.getByPageIndex(pageIndex);
    // Model a page whose raw rows could not be decoded.
    return damagedPages.contains(pageIndex) ? [] : rows;
  }

  @override
  Future<bool> delete(int gid) {
    if (failDelete) {
      throw StateError('synthetic delete failure');
    }
    return super.delete(gid);
  }
}

class _Page extends HistoryPageLogic {
  int? blockedPageStart;
  Iterable<int> get ids => state.galleries.map((row) => row.gid);

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async {
    if (galleries.isNotEmpty && galleries.first.gid == blockedPageStart) {
      return [galleries.first..blockedByLocalRules = true];
    }
    return super.postHandleNewGalleries(galleries, cleanDuplicate: cleanDuplicate);
  }
}
