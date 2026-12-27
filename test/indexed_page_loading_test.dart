import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/pages/history/history_page_logic.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/gallery_selection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _History store;
  late _HistoryPage logic;
  late _Log messages;
  setUp(() {
    final previousHistory = historyService;
    final previousLog = log;
    store = _History();
    historyService = store;
    messages = _Log();
    log = messages;
    logic = _HistoryPage();
    addTearDown(() {
      logic.onDelete();
      historyService = previousHistory;
      log = previousLog;
    });
  });

  test('a refresh supersedes a pending next page, even after post-processing has started', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    logic.state
      ..galleries = [selectionGallery(1)]
      ..nextPageIndexToLoad = 1;
    logic.process = (rows) async {
      started.complete();
      await release.future;
    };
    final older = logic.loadMore();
    await started.future;
    logic.process = null;
    store.read = (_) => [8];
    store.pageCount = 1;
    await logic.handleRefresh();
    final key = logic.state.galleryCollectionKey;
    release.complete();
    await older;
    expect(store.requests, [1, 0]);
    expect(logic.cleanDuplicates, [true, false]);
    expect(logic.changes, 1);
    expect(logic.state.galleryCollectionKey, same(key));
    expect(logic.gids, [8]);
    expect(logic.state.pageCount, 1);
    expect(logic.state.nextPageIndexToLoad, isNull);
    expect(logic.state.loadingState, LoadingState.noMore);
  });

  test('jump replaces a refresh and ignores its late error without blocking the next request', () async {
    logic.state.pageCount = 3;
    final stale = Completer<List<int>>();
    store.read = (_) => stale.future;
    final refreshing = logic.handleRefresh();
    await store.firstRead.future;
    await logic.loadMore();
    store.read = (index) => [10 + index];
    await logic.jumpPageByIndex(1);
    stale.completeError(StateError('superseded'));
    await refreshing;
    expect(logic.state.refreshState, LoadingState.idle);
    expect(logic.state.loadingState, LoadingState.idle);
    expect(logic.state.prevPageIndexToLoad, 0);
    expect(logic.state.nextPageIndexToLoad, 2);
    await logic.loadMore();
    expect(logic.gids, [11, 12]);
    expect(store.requests, [0, 1, 2]);
    expect(messages.errors, isEmpty);
  });

  test('first, later and jump failures keep the requested index for retry', () async {
    final state = logic.state;
    for (final index in [0, 1, 2]) {
      store.read = (_) => throw StateError('unavailable');
      await (index == 2 ? logic.jumpPageByIndex(9) : logic.loadMore());
      expect(state.loadingState, LoadingState.error);
      expect(state.nextPageIndexToLoad, index);
      store.read = (page) => [page + 10];
      await logic.loadMore();
    }
    expect(store.requests, [0, 0, 1, 1, 2, 2]);
    expect(messages.errors, ['getGalleriesFailed'.tr, 'getGalleriesFailed'.tr, 'refreshGalleryFailed'.tr]);
    expect(logic.gids, [12]);
    expect(state.loadingState, LoadingState.noMore);
    expect(state.prevPageIndexToLoad, 1);
    expect(state.nextPageIndexToLoad, isNull);
  });

  test('failed refresh and previous pages preserve the range and a successful prepend preserves the footer', () async {
    final state = logic.state..pageCount = 3;
    await logic.jumpPageByIndex(2);
    final row = state.galleries.single;
    final key = state.galleryCollectionKey;
    logic.process = (_) async => throw StateError('post-processing failed');
    await logic.handleRefresh();
    expect(state.refreshState, LoadingState.error);
    await logic.loadBefore();
    expect(state.galleries.single, same(row));
    expect(state.galleryCollectionKey, same(key));
    expect(state.prevPageIndexToLoad, 1);
    expect(state.loadingState, LoadingState.noMore);
    expect(messages.errors, ['refreshGalleryFailed'.tr, 'getGalleriesFailed'.tr]);
    logic.process = null;
    await logic.handlePullDown();
    expect(logic.gids, [11, 12]);
    expect(state.prevPageIndexToLoad, 0);
    expect(state.nextPageIndexToLoad, isNull);
    expect(state.loadingState, LoadingState.noMore);
  });

  test('a deleted row cannot return from an old refresh, but a new read can show it again', () async {
    final stale = Completer<List<int>>();
    store.read = (_) => stale.future;
    logic.state.galleries = [selectionGallery(1), selectionGallery(2)];
    final refresh = logic.handleRefresh();
    await store.firstRead.future;
    await logic.delete(1);
    stale.complete([1, 2]);
    await refresh;
    expect(store.deleted, [1]);
    expect(logic.gids, [2]);
    expect(logic.state.refreshState, LoadingState.idle);
    expect(logic.cleanDuplicates, isEmpty);
    expect(logic.changes, 0);

    store.read = (_) => [1, 3];
    await logic.handleRefresh();
    expect(logic.gids, [1, 3]);
  });

  test('deletion during a count cancels the row query and the last deletion leaves a reloadable empty page', () async {
    final count = Completer<int>();
    store.count = count.future;
    logic.state.galleries = [selectionGallery(1)];
    final pending = logic.loadMore();
    await logic.delete(1);
    count.complete(1);
    await pending;
    expect(store.requests, isEmpty);
    expect(logic.gids, isEmpty);
    expect(logic.state.loadingState, LoadingState.noData);
    expect(logic.state.nextPageIndexToLoad, 0);
    expect(messages.errors, isEmpty);
    store.count = null;
    await logic.loadMore();
    expect(logic.gids, [10]);
  });

  testWidgets('confirming delete all supersedes an outstanding first page', (tester) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    final stale = Completer<List<int>>();
    store.read = (_) => stale.future;
    final pending = logic.loadMore();
    await tester.pump();
    expect(store.requests, [0]);
    final deleting = logic.handleTapDeleteButton();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'OK'.tr));
    await tester.pumpAndSettle();
    await deleting;
    stale.complete([1, 2]);
    await pending;
    expect(store.deleteAllCalls, 1);
    expect(store.requests, [0, 0]);
    expect(logic.gids, isEmpty);
    expect(logic.state.pageCount, 0);
    expect(logic.state.loadingState, LoadingState.noData);
    expect(logic.state.nextPageIndexToLoad, 0);
  });

  test('a refresh supersedes a pending read beyond an empty page', () async {
    final started = Completer<void>();
    final stale = Completer<List<int>>();
    store.read = (index) {
      if (index == 0) {
        return [];
      }
      started.complete();
      return stale.future;
    };
    final pending = logic.loadMore();
    await started.future;
    store.read = (_) => [21];
    await logic.handleRefresh();
    stale.complete([12]);
    await pending;
    expect(store.requests, [0, 1, 0]);
    expect(logic.gids, [21]);
    expect(logic.changes, 1);
    expect(logic.cleanDuplicates, [true, false]);
    expect(messages.errors, isEmpty);
  });

  testWidgets('a failed delete all keeps the visible history and does not start a refresh', (tester) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    store.rejectDeleteAll = true;
    await logic.loadMore();
    final deleting = logic.handleTapDeleteButton();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'OK'.tr));
    await tester.pumpAndSettle();
    await deleting;
    expect(store.deleteAllCalls, 1);
    expect(store.requests, [0]);
    expect(logic.gids, [10]);
    expect(messages.errors, ['delete'.tr]);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  test('closing during processing suppresses late failure, state changes and notifications', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    logic.process = (_) {
      started.complete();
      return release.future;
    };
    final pending = logic.loadMore();
    await started.future;
    logic.onDelete();
    release.completeError(StateError('closed'));
    await pending;
    expect(logic.state.loadingState, LoadingState.loading);
    expect(logic.changes, 0);
    expect(messages.errors, isEmpty);
  });
}

class _History extends HistoryService {
  final requests = <int>[];
  final deleted = <int>[];
  final firstRead = Completer<void>();
  int deleteAllCalls = 0;
  bool rejectDeleteAll = false;
  int pageCount = 3;
  Future<int>? count;
  FutureOr<List<int>> Function(int) read = (index) => [10 + index];

  @override
  Future<int> getPageCount() => count ?? Future.value(pageCount);

  @override
  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    requests.add(pageIndex);
    if (!firstRead.isCompleted) {
      firstRead.complete();
    }
    final ids = await read(pageIndex);
    return [for (final gid in ids) gallery2GalleryHistoryModel(selectionGallery(gid))];
  }

  @override
  Future<bool> delete(int gid) async {
    deleted.add(gid);
    return true;
  }

  @override
  Future<bool> deleteAll() async {
    deleteAllCalls++;
    if (rejectDeleteAll) {
      return false;
    }
    pageCount = 0;
    read = (_) => [];
    return true;
  }
}

class _HistoryPage extends HistoryPageLogic {
  final cleanDuplicates = <bool>[];
  int changes = 0;
  Future<void> Function(List<Gallery>)? process;
  Iterable<int> get gids => state.galleries.map((row) => row.gid);

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async {
    cleanDuplicates.add(cleanDuplicate);
    await process?.call(galleries);
    return galleries;
  }

  @override
  void onIndexedResultsChanged() => changes++;
}

class _Log extends LogService {
  final errors = <Object>[];

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) => errors.add(msg);

  @override
  void info(Object msg, [bool withStack = false]) {}
}
