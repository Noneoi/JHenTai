import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/setting/preference/block_rule/blocking_rule_page_logic.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';

import 'fixtures/ranklist_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a detail rule and its removal reproject fetched rank pages without paging or preloading covers', () async {
    final root = await Directory.systemTemp.createTemp('ranklist-rules-');
    final oldDb = appDb;
    final oldPaths = pathService;
    final oldRules = localBlockRuleService;
    final oldLog = log;
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    appDb = AppDb();
    localBlockRuleService = LocalBlockRuleService();
    log = _QuietLog();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() async {
      await appDb.close();
      appDb = oldDb;
      pathService = oldPaths;
      localBlockRuleService = oldRules;
      log = oldLog;
      debugDefaultTargetPlatformOverride = oldPlatform;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = oldWarning;
      await root.delete(recursive: true);
    });
    await localBlockRuleService.doInitBean();

    final logic = _Ranking();
    addTearDown(logic.onClose);
    final owner = Object();
    final details = DetailsPageLogic.preview();
    await logic.onInit();
    logic.didChangeAppLifecycleState(AppLifecycleState.resumed);
    logic.setRanklistVisibility(owner, visible: true);
    await _waitFor(() => logic.state.scannedPageCount == 1);
    await logic.loadMore();
    await logic.loadMore(); // Verified empty page still contributes to coverage.
    logic.addFilter('Atlas');
    expect(logic.visibleRanks, [1, 2, 51]);
    expect(logic.requestedPages, [0, 1, 2]);
    final preparations = logic.coverPreparations;
    expect(logic.ruleSnapshots, 1);

    logic.setRanklistVisibility(owner, visible: false);
    await details.blockTitle('Atlas');
    await _waitFor(() => logic.state.visibleGalleries.isEmpty);
    logic.setRanklistVisibility(owner, visible: true);
    logic.clearFilters();
    expect(logic.visibleRanks, [1, 51]);
    expect(logic.state.galleries.every((gallery) => gallery.blockedByLocalRules), isTrue);
    await logic.handleAutomaticLoadMore(owner: owner, revision: logic.state.filterRevision);
    logic.addFilter('Atlas');
    expect(logic.visibleRanks, isEmpty);
    expect(logic.state.scannedPageCount, 3);
    expect(logic.requestedPages, [0, 1, 2]);

    await details.blockTitle('Atlas'); // A duplicate write leaves the projection untouched.
    logic.clearFilters();
    logic.addFilter('Atlas');
    expect(logic.ruleSnapshots, 2);
    final rule = (await localBlockRuleService.getBlockRules()).single;
    await BlockingRulePageLogic().removeLocalBlockRulesByGroupId(rule.groupId!);
    await _waitFor(() => logic.visibleRanks.length == 3);
    expect(logic.visibleRanks, [1, 2, 51]);
    expect(logic.state.galleries.any((gallery) => gallery.blockedByLocalRules), isFalse);
    expect(logic.state.scannedPageCount, 3);
    expect(logic.coverPreparations, preparations);
    expect(logic.requestedPages, [0, 1, 2]);
    expect(logic.ruleSnapshots, 3);

    logic.clearFilters();
    final revision = logic.state.filterRevision;
    await logic.resumeUnfilteredRanklist(owner, revision - 1);
    expect(logic.requestedPages, [0, 1, 2]);
    await logic.resumeUnfilteredRanklist(owner, revision);
    expect(logic.requestedPages, [0, 1, 2, 3]);
  });
}

class _Ranking extends FixtureRanklistLogic {
  _Ranking() : super(pageCount: 4, rowsOnPage: (_, page) => _rows[page]);

  static const _rows = [
    [(1, 'Atlas bridge', 'english'), (2, 'Atlas map', 'chinese')],
    [(51, 'Atlas notes', 'english')],
    <FixtureRankRow>[],
    [(151, 'Atlas last', 'english')],
  ];

  int ruleSnapshots = 0;
  int coverPreparations = 0;

  List<int?> get visibleRanks => state.visibleGalleries.map(state.rankOf).toList();
  List<int> get requestedPages => requests.map((request) => request.$2).toList();

  @override
  Stream<GalleryBlockFilter> watchGalleryBlockRules() => localBlockRuleService.watchGalleryRules().map((filter) {
        ruleSnapshots++;
        return filter;
      });

  @override
  void preloadGalleryCoversIfEnabled(List<Gallery> galleries) => coverPreparations++;
}

Future<void> _waitFor(bool Function() predicate) async {
  final stopwatch = Stopwatch()..start();
  while (!predicate()) {
    if (stopwatch.elapsed > const Duration(seconds: 3)) {
      fail('Ranklist controller did not reach the expected state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}

class _QuietLog extends LogService {
  @override
  void info(Object msg, [bool withStack = false]) {}
}
