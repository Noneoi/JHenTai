import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, TransactionExecutor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/archive_dao.dart';
import 'package:jhentai/src/database/dao/archive_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/pages/download/grid/archive/archive_grid_download_page.dart';
import 'package:jhentai/src/pages/download/grid/mixin/grid_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/list/archive/archive_list_download_page.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/widget/eh_archive_cover.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';
import 'package:path/path.dart' as path;

import 'fixtures/pump_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late ArchiveDownloadService service;
  late Directory root;
  late bool closeStarted;
  late _Writes writes;
  late List<List<String>> notifications;
  const groups = ['Z', 'Empty', 'default', 'A'];
  final rows = [_book(1, 'Z', 2), _book(2, 'Z', 0), _book(3, 'A', 0), _book(4, 'default', 0), _book(5, 'Z', 1), _book(6, 'Z', 3), _book(7, 'Z', 4)];

  Future<void> start() async {
    service = archiveDownloadService = ArchiveDownloadService();
    await service.doInitBean();
    notifications = [];
    service.addListenerId(service.galleryCountChangedId, () => notifications.add(service.allGroups.toList()));
    writes.reset();
  }

  setUp(() async {
    final previousDb = appDb;
    final previousService = archiveDownloadService;
    final previousDownloads = downloadSetting;
    final previousPath = pathService;
    final previousConfig = localConfigService;
    final previousLog = log;
    final previousSettings = advancedSetting;
    root = await Directory.systemTemp.createTemp('jhentai-archive-groups-');
    pathService = PathService()
      ..appDocDir = root
      ..appSupportDir = root
      ..tempDir = root;
    downloadSetting = DownloadSetting()..downloadPath = root.path.obs;
    advancedSetting = AdvancedSetting()..inNoImageMode.value = true;
    log = _SilentLog();
    writes = _Writes();
    appDb = AppDb.forTesting(NativeDatabase.memory().interceptWith(writes));
    closeStarted = false;
    localConfigService = LocalConfigService(appDb);
    addTearDown(() async {
      await Get.delete<ArchiveDownloadService>(force: true);
      Get.reset();
      if (!closeStarted) {
        await appDb.close();
      }
      appDb = previousDb;
      archiveDownloadService = previousService;
      downloadSetting = previousDownloads;
      pathService = previousPath;
      localConfigService = previousConfig;
      log = previousLog;
      advancedSetting = previousSettings;
      await root.delete(recursive: true);
    });
    await appDb.batch((batch) {
      batch.insertAll(appDb.archiveGroup, [for (final (i, name) in groups.indexed) ArchiveGroupData(groupName: name, sortOrder: i)]);
      batch.insertAll(appDb.archiveDownloaded, rows);
    });
    await start();
  });

  File metadata(int gid) => File(path.join(service.computeArchiveUnpackingPath(rows[gid - 1]), ArchiveDownloadService.metadataFileName));

  File snapshot(ArchiveDownloadedData row) => File(path.join(service.computeArchiveUnpackingPath(row), ArchiveDownloadService.metadataFileName));

  void prepareBooks(Iterable<ArchiveDownloadedData> books) {
    for (final row in books) {
      snapshot(row)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(row.toJson()));
    }
  }

  Iterable<File> stagedFiles() => root.listSync(recursive: true, followLinks: false).whereType<File>().where((file) => file.path.endsWith('.part'));

  Future<void> expectUnchanged() async {
    expect(service.allGroups, groups);
    expect((await ArchiveGroupDao.selectArchiveGroups()).map((group) => group.groupName), groups);
    expect(await ArchiveDao.selectArchives(), unorderedEquals(rows));
    for (final row in rows) {
      final info = service.archiveDownloadInfos[row.gid]!;
      expect((info.group, info.sortOrder), (row.groupName, row.sortOrder));
    }
    expect(notifications, isEmpty);
    expect(root.listSync(), isEmpty);
  }

  test('interleaved rows keep queue order and each snapshot uses only current, visible tasks', () {
    service.archives = [...rows, _book(8, 'A', 0)];
    service.archiveDownloadInfos[1]!.group = 'A';
    service.archiveDownloadInfos[5]!.group = 'no longer visible';
    final before = service.groupArchives();
    service.archiveDownloadInfos[2]!.group = 'Empty';
    expect(before.keys, groups);
    expect(before['Z']!.map((row) => row.gid), [2, 6, 7]);
    expect(before['A']!.map((row) => row.gid), [1, 3]);
    expect(before['default']!.single.gid, 4);
    expect(before['Empty'], isEmpty);
    expect(service.groupArchives()['Empty']!.single.gid, 2);
  });

  test('same and missing names are inert, and only empty groups can be removed', () async {
    expect(await service.renameGroup('Z', 'Z'), isTrue);
    expect(await service.renameGroup('missing', 'Z'), isFalse);
    expect(await service.renameGroup('missing', 'New'), isFalse);
    expect(await service.deleteGroup('missing'), isFalse);
    expect(await service.deleteGroup('Z'), isFalse);
    await expectUnchanged();
    expect(writes.committed, isEmpty);
    expect(await service.deleteGroup('Empty'), isTrue);
    expect(service.allGroups, ['Z', 'default', 'A']);
    expect((await ArchiveGroupDao.selectArchiveGroups()).map((g) => g.groupName), service.allGroups);
    expect(notifications, [service.allGroups]);
  });

  test('rename keeps its position, merge keeps the destination and updates only membership', () async {
    await appDb.customStatement("UPDATE archive_downloaded_v2 SET size=808, tags='new', archive_status_index=20, sort_order=8 WHERE gid=1");
    final before = (await ArchiveDao.selectArchivesByGid([1]))[1]!;
    final task = service.archiveDownloadInfos[1]!;
    writes.beforeCommit = () {
      expect(task.group, 'Z');
      expect(service.allGroups, groups);
      expect(notifications, isEmpty);
      expect(metadata(1).existsSync(), isFalse);
    };
    expect(await service.renameGroup('Z', 'New'), isTrue);
    writes.expectAtomicMove();
    expect(service.allGroups, ['New', 'Empty', 'default', 'A']);
    expect(service.archiveDownloadInfos[1], same(task));
    expect(task.group, 'New');
    expect((await ArchiveDao.selectArchivesByGid([1]))[1], before.copyWith(groupName: 'New'));
    expect(jsonDecode(metadata(1).readAsStringSync())['groupName'], 'New');
    writes.reset();
    expect(await service.renameGroup('New', 'A'), isTrue);
    writes.expectAtomicMove();
    expect(service.allGroups, ['Empty', 'default', 'A']);
    expect((await ArchiveGroupDao.selectArchiveGroups()).map((g) => g.groupName), service.allGroups);
    expect((await ArchiveDao.selectArchivesByGid([1]))[1], before.copyWith(groupName: 'A'));
    expect(task.group, 'A');
    expect(service.archives.last.gid, 4);
    expect(notifications, [['New', 'Empty', 'default', 'A'], ['Empty', 'default', 'A']]);
  });

  for (final (label, statement, effect, edit) in [
    ('skipped member', 'UPDATE OF group_name ON archive_downloaded_v2 WHEN OLD.gid=5', 'IGNORE', () => service.renameGroup('Z', 'New')),
    ('skipped rename', 'UPDATE OF groupName ON archive_group', 'IGNORE', () => service.renameGroup('Z', 'New')),
    ('rejected merge', 'DELETE ON archive_group', "ABORT, 'blocked'", () => service.renameGroup('Z', 'A')),
    ('skipped delete', 'DELETE ON archive_group', 'IGNORE', () => service.deleteGroup('Empty')),
    ('missing destination', 'INSERT ON archive_group', 'IGNORE', () => service.updateArchiveGroup(2, 'New')),
    ('failed multi-select', 'UPDATE OF group_name ON archive_downloaded_v2 WHEN OLD.gid=5', "ABORT, 'blocked'", () => service.updateArchiveGroups([2, 5], 'A')),
    ('skipped group order', "UPDATE OF sortOrder ON archive_group WHEN OLD.groupName='Empty'", 'IGNORE', () => service.updateGroupOrder(0, 3)),
    (
      'skipped book order',
      'UPDATE OF sort_order ON archive_downloaded_v2 WHEN OLD.gid=2',
      'IGNORE',
      () => service.updateArchiveOrder(service.groupArchives()['Z']!, 0, 3),
    ),
  ]) {
    test('$label rolls back the transaction without publishing or touching metadata', () async {
      await appDb.customStatement('CREATE TRIGGER reject BEFORE $statement BEGIN SELECT RAISE($effect); END');
      expect(await edit(), isFalse);
      await expectUnchanged();
      await appDb.customStatement('DROP TRIGGER reject');
      expect(await edit(), isTrue);
      expect(notifications, hasLength(1));
    });
  }

  test('one unavailable metadata folder does not discard a committed move or block the next file', () async {
    final blocked = File(metadata(1).parent.path)..writeAsStringSync('keep');
    expect(await service.updateArchiveGroups([1, 2], 'A'), isTrue);
    expect(blocked.readAsStringSync(), 'keep');
    expect(jsonDecode(metadata(2).readAsStringSync())['groupName'], 'A');
    expect(service.archiveDownloadInfos[1]!.group, 'A');
    expect((await ArchiveDao.selectArchivesByGid([1]))[1]!.groupName, 'A');
    expect(notifications, hasLength(1));
  });

  test('completed books stage before taking a bounded number of writer locks and publish after the UI', () async {
    await Get.delete<ArchiveDownloadService>(force: true);
    final extra = [for (var gid = 10; gid < 29; gid++) _book(gid, 'Z', gid)];
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, extra));
    await start();
    final books = service.groupArchives()['Z']!;
    expect(books, hasLength(24));
    prepareBooks(books);
    final stored = books.first.copyWith(
      downloadPageUrl: const Value('https://example.invalid/session'),
      downloadUrl: const Value('https://example.invalid/temporary.zip'),
    );
    await appDb.into(appDb.archiveDownloaded).insertOnConflictUpdate(stored);
    writes.reset();
    final pending = <int>[];
    final visible = <List<String>>[];
    final stagedGroups = <String>[];
    writes.onLock = () {
      final staged = stagedFiles().toList();
      pending.add(staged.length);
      visible.add(notifications.single);
      for (final file in staged) {
        stagedGroups.add(jsonDecode(file.readAsStringSync())['groupName'] as String);
      }
    };
    expect(await service.renameGroup('Z', 'New'), isTrue);
    writes.expectAtomicMove();
    expect(pending, [8, 8, 8]);
    expect(stagedGroups, List.filled(24, 'New'));
    expect(visible, [service.allGroups, service.allGroups, service.allGroups]);
    expect(writes.committed, hasLength(4));
    // Check the old group is empty and read back the edit, then one read per batch.
    expect(writes.archiveReads, 5);
    expect(writes.rootReads, 3);
    expect((await ArchiveDao.selectArchivesByGid([stored.gid]))[stored.gid], stored.copyWith(groupName: 'New'));
    for (final row in books) {
      expect(jsonDecode(snapshot(row).readAsStringSync()), row.copyWith(groupName: 'New').toJson());
    }
    expect(stagedFiles(), isEmpty);
  }, skip: !Platform.isMacOS);

  test('a peer tag refresh, move or replacement between group commit and publication cannot be overwritten', () async {
    prepareBooks(rows);
    final database = File(path.join(root.path, 'peer.sqlite'));
    await appDb.customStatement('VACUUM INTO ?', [database.path]);
    await appDb.close();
    appDb = AppDb.forTesting(NativeDatabase(database).interceptWith(writes));
    localConfigService = LocalConfigService(appDb);
    final peer = AppDb.forTesting(NativeDatabase(database));
    addTearDown(peer.close);
    await peer.customSelect('SELECT 1').get();
    final committed = Completer<void>();
    final release = Completer<void>();
    writes.afterEditCommit = () {
      committed.complete();
      return release.future;
    };
    final move = service.renameGroup('Z', 'New');
    await committed.future;
    try {
      await peer.customStatement("UPDATE archive_downloaded_v2 SET tags='artist:new', tag_refresh_time='later' WHERE gid=1");
      service.applyRefreshedTags(service.archives.indexWhere((a) => a.gid == 1), 'artist:new', 'later');
      await peer.customStatement("UPDATE archive_downloaded_v2 SET group_name='A' WHERE gid=2");
      await peer.customStatement("UPDATE archive_downloaded_v2 SET token='replacement' WHERE gid=5");
    } finally {
      release.complete();
    }
    expect(await move, isTrue);
    final stored = await ArchiveDao.selectArchivesByGid([1, 2, 5, 6, 7]);
    for (final gid in [1, 2, 6, 7]) {
      expect(jsonDecode(metadata(gid).readAsStringSync()), stored[gid]!.toJson());
    }
    expect(stored[1]!.tags, 'artist:new');
    expect(stored[2]!.groupName, 'A');
    expect(stored[5]!.token, 'replacement');
    expect(jsonDecode(metadata(5).readAsStringSync()), rows[4].toJson());
    expect(stagedFiles(), isEmpty);
  });

  test('a replaced directory, metadata file and linked snapshot stay untouched while siblings publish', () async {
    prepareBooks(rows);
    final moved = path.join(root.path, 'moved');
    final linked = metadata(5).renameSync(path.join(root.path, 'linked'));
    Link(metadata(5).path).createSync(linked.path);
    writes.onLock = () {
      writes.onLock = null;
      metadata(1).parent.renameSync(moved);
      metadata(1)
        ..createSync(recursive: true)
        ..writeAsStringSync('foreign folder');
      File('${metadata(2).path}.new')
        ..writeAsStringSync('new snapshot')
        ..renameSync(metadata(2).path);
      service.archiveDownloadInfos[6] = service.archiveDownloadInfos[7]!;
    };
    expect(await service.renameGroup('Z', 'New'), isTrue);
    expect(metadata(1).readAsStringSync(), 'foreign folder');
    expect(jsonDecode(File(path.join(moved, 'ametadata')).readAsStringSync()), rows.first.toJson());
    expect(metadata(2).readAsStringSync(), 'new snapshot');
    expect(Link(metadata(5).path).existsSync(), isTrue);
    expect(jsonDecode(linked.readAsStringSync()), rows[4].toJson());
    expect(jsonDecode(metadata(6).readAsStringSync()), rows[5].toJson());
    expect(jsonDecode(metadata(7).readAsStringSync())['groupName'], 'New');
    expect(stagedFiles(), isEmpty);
  }, skip: !Platform.isMacOS);

  test('a different download root while the metadata writer waits leaves both roots intact', () async {
    prepareBooks(rows);
    final other = root.createTempSync('other-');
    final foreign = File(path.join(other.path, path.basename(metadata(1).parent.path), 'ametadata'))
      ..createSync(recursive: true)
      ..writeAsStringSync('foreign');
    writes.onLock = () => downloadSetting.downloadPath.value = other.path;
    expect(await service.renameGroup('Z', 'New'), isTrue);
    expect(downloadSetting.downloadPath.value, other.path);
    expect(foreign.readAsStringSync(), 'foreign');
    downloadSetting.downloadPath.value = root.path;
    for (final row in rows) {
      expect(jsonDecode(snapshot(row).readAsStringSync()), row.toJson());
    }
    expect(stagedFiles(), isEmpty);
    expect(service.groupArchives()['New'], hasLength(5));
  }, skip: !Platform.isMacOS);

  test('a stale status write cannot revert a group or drag order committed by another writer', () async {
    service.archiveDownloadInfos[1]!.archiveStatus = ArchiveStatus.paused;
    await appDb.customStatement("UPDATE archive_downloaded_v2 SET group_name='A', sort_order=24 WHERE gid=1");
    await service.changeParseSource(1, ArchiveParseSource.bot);
    final row = (await ArchiveDao.selectArchivesByGid([1]))[1]!;
    expect((row.groupName, row.sortOrder), ('A', 24));
  });

  test('missing, replaced or untracked tasks cannot be moved or orphaned', () async {
    await appDb.customStatement("UPDATE archive_downloaded_v2 SET token='replacement' WHERE gid=2");
    expect(await service.updateArchiveGroups([1, 2], 'New'), isFalse);
    expect(await service.updateArchiveGroups([1, 999], 'New'), isFalse);
    await appDb.into(appDb.archiveDownloaded).insert(_book(8, 'Empty', 0));
    expect(await service.deleteGroup('Empty'), isFalse);
    expect(await service.renameGroup('Empty', 'A'), isFalse);
    expect((await ArchiveDao.selectArchivesByGid([1, 2, 8])).values.map((row) => row.groupName), unorderedEquals(['Z', 'Z', 'Empty']));
    expect(service.allGroups, groups);
    expect(notifications, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  test('a silent skip in the last of three batches rolls back the first thousand moves', () async {
    await Get.delete<ArchiveDownloadService>(force: true);
    final extra = [for (var i = 10; i <= 1010; i++) _book(i, 'Z', i)];
    await appDb.batch((batch) => batch.insertAll(appDb.archiveDownloaded, extra));
    await start();
    await appDb.customStatement('CREATE TRIGGER skip_last BEFORE UPDATE ON archive_downloaded_v2 WHEN OLD.gid=1010 BEGIN SELECT RAISE(IGNORE); END');
    expect(await service.updateArchiveGroups(extra.map((row) => row.gid), 'A'), isFalse);
    expect(writes.archiveUpdates, 3);
    final stored = await ArchiveDao.selectArchives();
    expect({for (final row in stored) row.gid: row}, {for (final row in [...rows, ...extra]) row.gid: row});
    expect(service.archiveDownloadInfos[10]!.group, 'Z');
    expect(notifications, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  void archiveWidgetTest(String description, WidgetTesterCallback body) {
    testWidgets(description, (tester) async {
      Get.put<SuperResolutionService>(superResolutionService, permanent: true);
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        // Drift chains close() onto the last query's zone. Drain that chain
        // before Flutter discards the widget test's simulated clock.
        closeStarted = true;
        await pumpOperation(tester, appDb.close());
      }
    });
  }

  archiveWidgetTest('grid uses live membership in queue order for covers, selection, moves and both drag orders', (tester) async {
    final page = ArchiveGridDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await tester.pumpAndSettle();

    List<GridGroup> folders() => tester.widgetList<GridGroup>(find.byType(GridGroup)).toList();
    List<int> covers() => tester.widgetList<EHArchiveCover>(find.byType(EHArchiveCover)).map((cover) => cover.gid).toList();
    expect(folders().map((folder) => folder.groupName), groups);
    expect(folders().map((folder) => folder.contentSize), [5, 0, 1, 1]);
    expect(covers(), [2, 5, 1, 6, 4, 3]);

    page.logic.toggleEditMode();
    await tester.pump();
    expect(page.getChildren(tester.element(find.byType(Scaffold))).every((item) => item.isDraggable), isTrue);
    await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('multiSelect'.tr));
    await tester.pumpAndSettle();
    expect(page.state.inMultiSelectMode, isFalse);
    await pumpOperation(tester, page.logic.saveGroupOrderAfterDrag(0, 3));
    page.logic.toggleEditMode();
    await tester.pumpAndSettle();
    expect(folders().map((folder) => folder.groupName), ['Empty', 'default', 'A', 'Z']);
    expect((await pumpOperation(tester, ArchiveGroupDao.selectArchiveGroups())).map((group) => group.groupName), service.allGroups);
    await tester.tap(find.text('Z(5)'));
    await tester.pumpAndSettle();
    page.logic.selectAllItem();
    expect(page.state.selectedGids.toList(), [2, 5, 1, 6, 7]);
    page.logic.toggleEditMode();
    await pumpOperation(tester, page.logic.saveGalleryOrderAfterDrag(0, 4));
    page.logic.toggleEditMode();
    await tester.pumpAndSettle();
    expect(covers(), [5, 1, 6, 7, 2]);
    final saved = await pumpOperation(tester, ArchiveDao.selectArchives());
    expect(saved.where((row) => row.groupName == 'Z').map((row) => row.gid), [5, 1, 6, 7, 2]);
    expect(await pumpOperation(tester, service.updateArchiveGroup(5, 'Empty')), isTrue);
    await tester.pumpAndSettle();
    expect(covers(), [1, 6, 7, 2]);
    await tester.tap(find.byIcon(Icons.keyboard_return));
    await tester.pumpAndSettle();
    expect(covers(), [5, 4, 3, 1, 6, 7, 2]);
    expect(folders().map((folder) => folder.contentSize), [1, 1, 1, 4]);
  });

  archiveWidgetTest('list keeps displayed groups and selection on failure, then moves the whole selection once', (tester) async {
    final page = ArchiveListDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await pumpOperation(tester, page.state.displayGroupsCompleter.future);
    await tester.pumpAndSettle();
    expect(find.text('Empty(0)'), findsOneWidget);
    expect(find.text('Z(5)'), findsOneWidget);
    expect(page.state.displayGroups, {'default'});
    await pumpOperation(tester, page.logic.toggleDisplayGroups('Z'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('multiSelect'.tr));
    await tester.pumpAndSettle();
    await page.logic.selectAllItem();
    expect(page.state.selectedGids.toList(), [4, 2, 5, 1, 6, 7]);
    const skip = 'CREATE TRIGGER skip BEFORE UPDATE ON archive_downloaded_v2 WHEN OLD.gid=5 BEGIN SELECT RAISE(IGNORE); END';
    await pumpOperation(tester, appDb.customStatement(skip));
    expect(await pumpOperation(tester, page.logic.doRenameGroup('Z', 'B')), isFalse);
    expect(page.state.displayGroups, {'default', 'Z'});

    Future<void> moveSelection() async {
      final move = page.logic.handleMultiChangeGroup();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'New');
      await tester.tap(find.text('OK'.tr));
      await pumpOperation(tester, move);
      await tester.pumpAndSettle();
    }

    await moveSelection();
    expect(page.state.inMultiSelectMode, isTrue);
    expect(page.state.selectedGids, {4, 2, 5, 1, 6, 7});
    expect(service.allGroups, groups);
    expect(notifications, isEmpty);
    await pumpOperation(tester, appDb.customStatement('DROP TRIGGER skip'));
    writes.reset();
    await moveSelection();
    writes.expectAtomicMove();
    expect(page.state.inMultiSelectMode, isFalse);
    expect(page.state.selectedGids, isEmpty);
    expect(find.text('New(6)'), findsOneWidget);
    expect(find.text('Z(0)'), findsOneWidget);
    expect(find.text('default(0)'), findsOneWidget);
    expect(notifications, [[...groups, 'New']]);
    expect(service.archiveDownloadInfos[3]!.group, 'A');
  });

  archiveWidgetTest('a group dialog stays bound to its task when a tag refresh replaces the displayed row', (tester) async {
    final page = ArchiveListDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await pumpOperation(tester, page.state.displayGroupsCompleter.future);
    await tester.pumpAndSettle();

    final index = service.archives.indexWhere((row) => row.gid == 4);
    final task = service.archiveDownloadInfos[4]!;
    final displayed = service.archives[index];
    final menuAction = page.logic.bindArchiveAction(displayed);
    service.applyRefreshedTags(index, 'artist:first', '2026-01-01');
    expect(menuAction(), same(service.archives[index]));
    final move = page.logic.handleChangeArchiveGroup(displayed);
    await tester.pumpAndSettle();
    await pumpOperation(tester, ArchiveDao.updateArchiveTags(4, 'artist:fresh'));
    final fresh = (await pumpOperation(tester, ArchiveDao.selectArchivesByGid([4])))[4]!;
    service.applyRefreshedTags(index, fresh.tags, fresh.tagRefreshTime!);
    final current = service.archives[index];
    expect(menuAction(), same(current));

    await tester.enterText(find.byType(TextField), 'Empty');
    await tester.tap(find.text('OK'.tr));
    await pumpOperation(tester, move);
    await tester.pumpAndSettle();
    expect(service.archiveDownloadInfos[4], same(task));
    expect(task.group, 'Empty');
    expect(service.archives.singleWhere((row) => row.gid == 4), same(current));
    expect((await pumpOperation(tester, ArchiveDao.selectArchivesByGid([4])))[4], fresh.copyWith(groupName: 'Empty'));
    expect(jsonDecode(metadata(4).readAsStringSync())['tags'], 'artist:fresh');
    expect(find.text('Empty(1)'), findsOneWidget);
  });

  archiveWidgetTest('a list row remains in its original snapshot until its exit animation finishes', (tester) async {
    final page = ArchiveListDownloadPage();
    await tester.pumpWidget(GetMaterialApp(home: page));
    await pumpOperation(tester, page.state.displayGroupsCompleter.future);
    await tester.pumpAndSettle();
    final row = service.archives.singleWhere((row) => row.gid == 4);
    final card = find.byWidgetPredicate((widget) => widget is FadeSlideWidget && widget.key == const ValueKey('4'));
    expect(tester.widget<FadeSlideWidget>(card).show, isTrue);
    var finished = false;
    final removal = page.state.groupedListController.removeElement(row).then((_) => finished = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(finished, isFalse);
    expect(tester.widget<FadeSlideWidget>(card).show, isFalse);
    expect(find.text('default(1)'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    expect(finished, isTrue);
    await removal;
  });
}

ArchiveDownloadedData _book(int gid, String group, int order) => ArchiveDownloadedData(
      gid: gid,
      token: 'token-$gid',
      title: 'Book $gid',
      category: 'Manga',
      pageCount: 1,
      galleryUrl: 'https://example.invalid/gallery/$gid',
      coverUrl: 'https://example.invalid/cover/$gid',
      size: 100,
      publishTime: '2026-01-01 00:00:00',
      archiveStatusCode: ArchiveStatus.completed.code,
      archivePageUrl: 'https://example.invalid/archive/$gid',
      isOriginal: false,
      insertTime: '2026-01-02 00:00:00',
      sortOrder: order,
      groupName: group,
      tags: '',
      parseSource: 0,
      sanitizedTitle: 'book-$gid',
    );

class _Writes extends QueryInterceptor {
  final committed = Set<QueryExecutor>.identity();
  final _edits = Set<QueryExecutor>.identity();
  int archiveUpdates = 0;
  int _groupWrites = 0;
  int archiveReads = 0;
  int rootReads = 0;
  void Function()? beforeCommit;
  Future<void> Function()? afterEditCommit;
  void Function()? onLock;

  void reset() {
    committed.clear();
    _edits.clear();
    archiveUpdates = 0;
    _groupWrites = 0;
    archiveReads = 0;
    rootReads = 0;
    onLock = null;
    afterEditCommit = null;
  }

  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.startsWith('UPDATE gallery_queue_identity')) {
      onLock?.call();
    }
    return executor.runCustom(statement, args);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('archive_downloaded_v2')) {
      archiveReads++;
    }
    if (statement.contains('local_config')) {
      rootReads++;
    }
    return executor.runSelect(statement, args);
  }

  void expectAtomicMove() {
    // File publication may independently lock and recheck each saved row.
    // Both group and membership writes must share one committed transaction.
    expect(archiveUpdates, 1);
    expect(_groupWrites, 1);
    expect(_edits, hasLength(1));
    expect(committed.contains(_edits.single), isTrue);
  }

  void _record(QueryExecutor executor, String statement) {
    if (statement.contains('archive_group')) {
      _edits.add(executor);
      _groupWrites++;
    } else if (statement.contains('archive_downloaded_v2') && statement.contains('group_name')) {
      _edits.add(executor);
      archiveUpdates++;
    }
  }

  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) {
    _record(executor, statement);
    return executor.runUpdate(statement, args);
  }

  @override
  Future<int> runInsert(QueryExecutor executor, String statement, List<Object?> args) {
    _record(executor, statement);
    return executor.runInsert(statement, args);
  }

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) {
    _record(executor, statement);
    return executor.runDelete(statement, args);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    if (_edits.contains(inner)) {
      beforeCommit?.call();
      beforeCommit = null;
    }
    await inner.send();
    committed.add(inner);
    if (_edits.contains(inner)) {
      await afterEditCommit?.call();
    }
  }
}

class _SilentLog extends LogService {
  @override
  void debug(Object msg, [bool withStack = false]) {}

  @override
  void info(Object msg, [bool withStack = false]) {}

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
