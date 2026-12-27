import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/search_tag.dart';
import 'package:jhentai/src/pages/download_search/download_search_logic.dart';
import 'package:jhentai/src/pages/download_search/download_search_page.dart';
import 'package:jhentai/src/pages/download_search/download_search_state.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/date_util.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/tag_library.dart';

const _tags = 'bad,artist:sky:blue,group:map,,artist:sky:blue,artist:missing,';
const _artist = TagData(namespace: 'artist', key: 'sky:blue', translatedNamespace: '作者', tagName: '蓝天');
const _group = TagData(namespace: 'group', key: 'sky:blue', translatedNamespace: '社团', tagName: '晴空');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TagQueries reads;
  late DownloadSearchLogic logic;
  late _GalleryQueue galleries;
  late _ArchiveQueue archives;

  setUp(() async {
    reads = useTestTagLibrary();
    await appDb.batch((batch) => batch.insertAll(appDb.tag, const [_artist, _group, TagData(namespace: 'group', key: 'map', tagName: '地图')]));
    final previousGalleries = galleryDownloadService;
    final previousArchives = archiveDownloadService;
    galleries = _GalleryQueue();
    archives = _ArchiveQueue();
    galleryDownloadService = galleries;
    archiveDownloadService = archives;
    addTearDown(() {
      galleryDownloadService = previousGalleries;
      archiveDownloadService = previousArchives;
    });

    // Gallery order comes from the service. Archive order comes from its list.
    galleries.galleryDownloadInfos[2] = _gallery(2, 'PaperX1', tags: 'group:sky:blue', uploader: '');
    galleries.galleryDownloadInfos[1] = _gallery(1, 'Paper.1', tags: _tags, uploader: 'River');
    archives.archives = [_archive(4, 'PaperX1', tags: 'group:sky:blue'), _archive(3, 'Paper.1', tags: _tags, uploader: 'River')];
    archives.archiveDownloadInfos = {4: _archiveTask(), 3: _archiveTask()};
    logic = DownloadSearchLogic();
    addTearDown(logic.onDelete);
    await logic.onInit();
  });

  void expectRows(List<int> galleryIds, List<int> archiveIds) {
    expect(logic.state.galleries.map((row) => row.gid), galleryIds);
    expect(logic.state.archives.map((row) => row.gid), archiveIds);
  }

  test('both queues use literal, case-sensitive text or a single regex on fields and complete tags', () async {
    await logic.search('Paper.1');
    expectRows([1], [3]);
    expect(reads.arguments, [
      ['artist', 'sky:blue', 'missing'],
      ['group', 'map', 'sky:blue'],
    ]);
    final tags = logic.state.galleries.single.tags;
    expect(tags.map((tag) => tag.key), ['sky:blue', 'map', 'sky:blue', 'missing']);
    expect(tags.first, _artist);
    expect(tags.last.tagName, isNull);
    expect(logic.state.archives.single.tags, tags);
    await logic.search('river');
    expectRows([], []);
    await logic.search('River');
    expectRows([1], [3]);
    await logic.search('晴空');
    expectRows([2], [4]);
    await logic.search('地图');
    expectRows([], []); // A translated name without a translated namespace is not a search field.
    logic.state.searchType = DownloadSearchConfigTypeEnum.regex;
    await logic.search(r'^Paper.1$');
    expectRows([1, 2], [4, 3]);
    await logic.search(r'^$');
    expectRows([], []);
    for (final query in [r'^artist:sky:blue$', r'^作者:蓝天$', r'^River$', r'^artist:missing$']) {
      await logic.search(query);
      expectRows([1], [3]);
    }
  });

  test('shared fields keep their positions across different rows and follow edits in both queues', () async {
    galleries.galleryDownloadInfos[1]!.tags = 'bad,artist:missing, group : sky:blue ,artist:missing';
    archives.applyRefreshedTags(1, 'artist:sky:blue,artist:missing,:invalid', '2026-01-01');
    await logic.search('artist:missing');
    expectRows([1], [3]);
    final tags = logic.state.galleries.single.tags;
    final missing = tags.first;
    expect(tags, [const TagData(namespace: 'artist', key: 'missing'), _group, missing]);
    expect(tags.last, same(missing));
    expect(logic.state.archives.single.tags, [_artist, missing]);
    expect(logic.state.archives.single.tags.last, same(missing));

    await logic.search('晴空');
    expectRows([1, 2], [4]);
    galleries.galleryDownloadInfos[1]!.tags = 'artist:sky:blue';
    archives.applyRefreshedTags(1, 'group:sky:blue,artist:missing', '2026-01-02');
    await logic.search('晴空');
    expectRows([2], [4, 3]);
    logic.state.searchType = DownloadSearchConfigTypeEnum.regex;
    await logic.search(r'^作者:蓝天$');
    expectRows([1], []);
    logic.handleTapClearButton();
    await logic.search(r'^artist:missing$');
    expectRows([], [3]);
    expect(logic.state.archives.single.tags.last, isNot(same(missing)));
  });

  test('gallery and archive with the same gid retain separate tag matches and live tasks', () async {
    archives.archives = [_archive(1, 'Paper.1', tags: 'group:sky:blue')];
    archives.archiveDownloadInfos = {1: _archiveTask()};
    await logic.search('Paper.1');
    expectRows([1], [1]);
    expect(logic.state.galleries.single.download, same(galleries.galleryDownloadInfos[1]));
    expect(logic.state.archives.single.task, same(archives.archiveDownloadInfos[1]));
    expect(logic.state.galleries.single.tags.first, _artist);
    expect(logic.state.archives.single.tags.single, _group);
    await logic.search('作者:蓝天');
    expectRows([1], []);
    await logic.search('社团:晴空');
    expectRows([2], [1]);
    preferenceSetting.enableTagZHTranslation.value = false;
    await logic.search('社团:晴空');
    expectRows([], []);
    await logic.search('group:sky:blue');
    expectRows([2], [1]);
    expect(logic.state.archives.single.tags.single.tagName, isNull);
  });

  test('literal fragments match complete normalized fields including colons inside a key', () async {
    preferenceSetting.enableTagZHTranslation.value = false;
    const raw = ' ab : x :z::y ,broken, 字 : 词:名 ,:missing';
    const fields = ['ab:x :z::y', '字:词:名'];
    for (final task in galleries.galleryDownloadInfos.values) {
      task.tags = raw;
    }
    archives.archives = [for (final archive in archives.archives) archive.copyWith(tags: raw)];
    final queries = {
      'b : x',
      'ab:x:z',
      'broken',
      'y,字',
      ':Z',
      for (final field in fields)
        for (var start = 0; start < field.length; start++)
          for (var end = start + 1; end <= field.length; end++) field.substring(start, end),
    };
    for (final query in queries) {
      await logic.search(query);
      final hit = query.trim().isNotEmpty && fields.any((field) => field.contains(query));
      expectRows(hit ? [1, 2] : [], hit ? [4, 3] : []);
    }
    expect(reads.arguments, isEmpty);
  });

  test('edits observe inserted, updated and deleted translations even without a version change', () async {
    tagTranslationService.timeStamp.value = 'same';
    await logic.search('晴空');
    expectRows([2], [4]);
    const added = TagData(namespace: 'artist', key: 'missing', translatedNamespace: '作者', tagName: '晴空图', intro: 'fixture', links: 'reference');
    await appDb.into(appDb.tag).insert(added);
    await appDb.customStatement("UPDATE tag SET tagName = '星辰' WHERE namespace = 'group' AND _key = 'sky:blue'");
    await logic.search('晴空图');
    expectRows([1], [3]);
    expect(logic.state.galleries.single.tags.last, added);
    expect(logic.state.archives.single.tags.last, added);
    await logic.search('晴空');
    expectRows([1], [3]);
    await appDb.customStatement("DELETE FROM tag WHERE namespace = 'artist' AND _key = 'missing'");
    await logic.search('晴空');
    expectRows([], []);
    await logic.search('星辰');
    expectRows([2], [4]);
    await logic.search('artist:missing');
    expectRows([1], [3]);
    expect(logic.state.galleries.single.tags.last.tagName, isNull);
    expect(tagTranslationService.timeStamp.value, 'same');
  });

  test('a warm search cannot reuse translated hits after a failed read or a service replacement', () async {
    await logic.search('作者:蓝天');
    expectRows([1], [3]);
    reads.onTagRead = () async => throw StateError('synthetic read failure');
    await logic.search('作者:蓝天');
    expect(logic.loadingState, LoadingState.error);
    expectRows([], []);
    reads.onTagRead = () async {
      tagTranslationService = TagTranslationService()..loadingState.value = LoadingState.success;
    };
    await logic.search('作者:蓝天');
    expect(logic.loadingState, LoadingState.idle);
    expectRows([], []);
    reads.onTagRead = null;
    await logic.search('作者:蓝天');
    expectRows([1], [3]);
  });

  test('translation off uses cached raw tags, then observes edits and a newly enabled library', () async {
    preferenceSetting.enableTagZHTranslation.value = false;
    await logic.search('artist:sky:blue');
    expectRows([1], [3]);
    final tag = logic.state.galleries.single.tags.first;
    expect(tag.tagName, isNull);
    await logic.search('Paper.1');
    expect(logic.state.galleries.single.tags.first, same(tag));
    galleries.galleryDownloadInfos[1]!.tags = 'group:sky:blue';
    await logic.search('artist:sky:blue');
    expectRows([], [3]);
    await logic.search('蓝天');
    expectRows([], []);
    expect(reads.arguments, isEmpty);
    preferenceSetting.enableTagZHTranslation.value = true;
    await logic.search('社团:晴空');
    expectRows([1, 2], [4]);
  });

  test('501 shared keys across both queues use two SQLite reads even with duplicates', () async {
    final raw = [for (var i = 0; i < 501; i++) 'artist:key-$i', 'artist:key-0'].join(',');
    for (final task in galleries.galleryDownloadInfos.values) {
      task.tags = raw;
    }
    archives.archives = [for (final archive in archives.archives) archive.copyWith(tags: raw)];
    await logic.search('artist:key-500');
    expectRows([1, 2], [4, 3]);
    expect(reads.arguments.map((args) => args.length - 1), [500, 1]);
    expect(logic.state.archives.last.tags, hasLength(502));
  });

  test('disabled translation scans once, respects tag boundaries and releases cached misses', () async {
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    preferenceSetting.enableTagZHTranslation.value = false;
    galleries.galleryDownloadInfos[1]!.tags = ' artist : sky:blue ,broken, group:map';
    await logic.search('artist:sky:blue');
    expect(galleries.scans, 1);
    expectRows([1], [3]);
    final tag = logic.state.galleries.single.tags.first;
    for (final value in ['broken', 'blue,group', 'artist:missing-key', 'none']) {
      await logic.search(value);
      expectRows([], []);
    }
    expect(galleries.scans, 5);
    await logic.search('artist:');
    expectRows([1], [3]);
    expect(logic.state.galleries.single.tags.first, isNot(same(tag)));
    await logic.search(':sky:');
    expectRows([1, 2], [4, 3]);
    logic.state.searchType = DownloadSearchConfigTypeEnum.regex;
    await logic.search(r'^artist:sky:blue$');
    expectRows([1], [3]);
    expect(translations.calls, 0);
    expect(reads.arguments, isEmpty);
  });

  test('invalid regex avoids SQL and a failed lookup can be cleared and retried', () async {
    logic.state.searchType = DownloadSearchConfigTypeEnum.regex;
    await logic.search('[');
    expect(logic.loadingState, LoadingState.success);
    expectRows([], []);
    expect(reads.arguments, isEmpty);
    reads.onTagRead = () async => throw StateError('synthetic failure');
    await logic.search('River');
    expect(logic.loadingState, LoadingState.error);
    logic.handleTapClearButton();
    expect(logic.loadingState, LoadingState.idle);
    reads.onTagRead = null;
    await logic.search('River');
    expect(logic.loadingState, LoadingState.success);
    expectRows([1], [3]);
  });

  test('invalid saved modes and configuration errors leave the initial search usable', () async {
    for (final mode in ['999', 'unreadable']) {
      localConfigService = _Config(mode);
      final search = DownloadSearchLogic();
      addTearDown(search.onDelete);
      final init = search.onInit();
      await search.search('Paper.1');
      await init;
      expect(search.state.searchType, DownloadSearchConfigTypeEnum.simple);
      expect(search.state.galleries.single.gid, 1);
    }
  });

  test('a late success or failure cannot replace a newer successful request', () async {
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    for (final fail in [false, true]) {
      final hold = translations.holdNext();
      final first = logic.search('Paper.1');
      await hold.started.future;
      await logic.search('PaperX1');
      expectRows([2], [4]);
      if (fail) {
        hold.reply.completeError(StateError('old request'));
      } else {
        hold.reply.complete();
      }
      await first;
      expect(logic.loadingState, LoadingState.success);
      expectRows([2], [4]);
    }
  });

  testWidgets('typing invalidates the old result before the debounce and clearing cancels scheduled and running searches', (tester) async {
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    final hold = translations.holdNext();
    final first = logic.search('Paper.1');
    await tester.pump();
    expect(hold.started.isCompleted, isTrue);
    logic.handleSearchFieldChanged('Paper');
    await tester.pump(const Duration(milliseconds: 100));
    logic.handleSearchFieldChanged('PaperX1');
    hold.reply.complete();
    await tester.pump(const Duration(milliseconds: 299));
    await first;
    expectRows([], []);
    expect(translations.calls, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expectRows([2], [4]);
    expect(translations.calls, 2);

    logic.handleSearchFieldChanged('Paper');
    logic.handleTapClearButton();
    await tester.pump(const Duration(milliseconds: 400));
    expectRows([], []);
    expect(translations.calls, 2);
    final running = translations.holdNext();
    final lateResult = logic.search('River');
    await tester.pump();
    logic.handleSearchFieldChanged('   ');
    running.reply.complete();
    await tester.pump();
    await lateResult;
    expectRows([], []);
    expect(logic.loadingState, LoadingState.idle);
  });

  testWidgets('mode changes rerun the current field and closing invalidates pending results', (tester) async {
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    localConfigService = _Config('1');
    final simple = translations.holdNext();
    final old = logic.search('PaperX1');
    await tester.pump();
    logic.textEditingController.text = r'^River$';
    await logic.toggleSearchType();
    await tester.pump(const Duration(milliseconds: 300));
    expect(logic.state.searchType, DownloadSearchConfigTypeEnum.regex);
    expectRows([1], [3]);
    simple.reply.complete();
    await tester.pump();
    await old;
    expectRows([1], [3]);

    final pending = translations.holdNext();
    final last = logic.search('PaperX1');
    await tester.pump();
    logic.onDelete();
    pending.reply.complete();
    await tester.pump();
    await last;
    expectRows([], []);
  });

  testWidgets('submitting cancels the timer, retry reruns the field and the clear button resets it', (tester) async {
    addTearDown(Get.reset);
    localConfigService = _Config('1');
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    final pending = translations.holdNext();
    await tester.pumpWidget(GetMaterialApp(home: DownloadSearchPage()));
    await tester.pump();
    final page = Get.find<DownloadSearchLogic>();
    await tester.enterText(find.byType(TextField), 'no match');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(pending.started.isCompleted, isTrue);
    pending.reply.completeError(StateError('synthetic error'));
    await tester.pump();
    await tester.pump();
    expect(page.loadingState, LoadingState.error);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump(const Duration(milliseconds: 400));
    expect(page.loadingState, LoadingState.success);
    expect(translations.calls, 2);
    await tester.tap(find.byIcon(Icons.cancel));
    await tester.pump();
    expect(page.textEditingController.text, isEmpty);
    expect(page.loadingState, LoadingState.idle);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a replaced database cannot publish results from the previous library', () async {
    final replacement = AppDb.forTesting(NativeDatabase.memory());
    addTearDown(replacement.close);
    reads.onTagRead = () async {
      appDb = replacement;
    };
    await logic.search('Paper');
    expect(reads.arguments, hasLength(1));
    expectRows([], []);
    expect(logic.loadingState, LoadingState.idle);
  });

  testWidgets('visible rows convert UTC only once and the closed page releases its controls and debounce', (tester) async {
    addTearDown(Get.reset);
    localConfigService = _Config('1');
    preferenceSetting.enableTagZHTranslation.value = false;
    const utc = '2026-01-01 22:30';
    galleries.galleryDownloadInfos[1] = _gallery(1, 'Timed gallery', tags: '', published: utc);
    galleries.galleryDownloadInfos[2] = _gallery(2, 'Timed legacy', tags: '');
    Get.put<GalleryDownloadService>(galleries, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    await tester.pumpWidget(GetMaterialApp(home: Builder(builder: (_) => DownloadSearchPage())));
    await tester.pump();
    final page = Get.find<DownloadSearchLogic>();
    for (final showUtc in [false, true]) {
      preferenceSetting.showUtcTime.value = showUtc;
      await page.search('Timed');
      await tester.pump();
      expect(find.text(showUtc ? utc : DateUtil.transformUtc2LocalTimeString(utc)), findsOneWidget);
      expect(find.text('legacy timestamp'), findsOneWidget);
    }
    page.handleSearchFieldChanged('pending');
    await tester.pumpWidget(const SizedBox.shrink());
    await Get.delete<DownloadSearchLogic>(force: true);
    await tester.pump(const Duration(milliseconds: 350));
    expect(page.isClosed, isTrue);
    expect(page.state.galleries, isEmpty);
    for (final control in [page.textEditingController, page.searchFocusNode, page.scrollController]) {
      expect(() => control.addListener(() {}), throwsFlutterError);
    }
    expect(tester.takeException(), isNull);
  });

  test('clearing during the first SQLite batch also cancels the remaining namespaces', () async {
    reads.onTagRead = () async {
      logic.handleTapClearButton();
    };
    await logic.search('Paper');
    expect(reads.arguments, hasLength(1));
    expectRows([], []);
    expect(logic.loadingState, LoadingState.idle);
  });

  test('a deleted or replaced task cannot reappear after translation finishes', () async {
    reads.onTagRead = () async {
      galleries.galleryDownloadInfos.remove(1);
      archives.archives[1] = _archive(3, 'Replacement', tags: 'group:sky:blue');
      archives.archiveDownloadInfos[3] = _archiveTask();
    };
    await logic.search('Paper.1');
    expectRows([], []);
    await logic.search('Replacement');
    expectRows([], [3]);
    expect(logic.state.archives.single.download, same(archives.archives[1]));
    expect(logic.state.archives.single.task, same(archives.archiveDownloadInfos[3]));
  });

  testWidgets('new tag keys arriving during translation get their own lookup before publication', (tester) async {
    final translations = _ControlledTranslations();
    tagTranslationService = translations;
    final pending = translations.holdNext();
    final first = logic.search('other:fresh');
    await tester.pump();
    galleries.galleryDownloadInfos[1]!.tags = 'other:fresh';
    pending.reply.complete();
    await tester.pump();
    await first;
    expectRows([], []);
    await tester.pump(const Duration(milliseconds: 300));
    expect(translations.calls, 2);
    expectRows([1], []);
  });

  testWidgets('confirmations for a previous task never delete the replacement with the same gid', (tester) async {
    addTearDown(Get.reset);
    preferenceSetting.confirmDestructiveActions.value = true;
    tagTranslationService = _ControlledTranslations();
    await logic.search('Paper.1');
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: SizedBox())));
    final context = tester.element(find.byType(Scaffold));
    final first = logic.handleRemoveGallery(logic.state.galleries.single, context);
    await tester.pumpAndSettle();
    galleries.galleryDownloadInfos[1] = _gallery(1, 'Replacement', tags: _tags);
    Navigator.of(tester.element(find.byType(AlertDialog))).pop(true);
    await tester.pumpAndSettle();
    await first;

    final second = logic.handleRemoveArchive(logic.state.archives.single);
    await tester.pumpAndSettle();
    archives.archiveDownloadInfos[3] = _archiveTask();
    Navigator.of(tester.element(find.byType(AlertDialog))).pop(true);
    await tester.pumpAndSettle();
    await second;
    expect(galleries.removed, isEmpty);
    expect(archives.removed, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('visible archive actions follow tag refreshes of the same task only', (tester) async {
    localConfigService = _Config('1');
    tagTranslationService = _ControlledTranslations();
    preferenceSetting.confirmDestructiveActions.value = false;
    await logic.search('Paper.1');
    final result = logic.state.archives.single;
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    final source = ModalRoute.of(tester.element(find.byType(Scaffold)));
    archives.applyRefreshedTags(1, 'artist:first', '2026-01-01');
    await logic.handleRemoveArchive(result);
    expect(archives.removed, [3]);
    expect(archives.target, same(archives.archives[1]));
    archives.onOpen = logic.handleTapClearButton;
    final opening = logic.goToArchiveReadPage(result, source);
    archives.applyRefreshedTags(1, 'artist:latest', '2026-01-02');
    await opening;
    expect(archives.opened, [3]);
    await logic.handleRemoveArchive(result);
    expect(archives.removed, [3]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a replacement during progress lookup never opens the replacement archive', (tester) async {
    final config = _Config('1');
    localConfigService = config;
    tagTranslationService = _ControlledTranslations();
    await logic.search('Paper.1');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    final source = ModalRoute.of(tester.element(find.byType(Scaffold)));
    final opening = logic.goToArchiveReadPage(logic.state.archives.single, source);
    expect(config.reads, [ConfigEnum.readIndexRecord]);
    archives.archives[1] = archives.archives[1].copyWith();
    await opening;
    expect(archives.opened, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Config extends LocalConfigService {
  _Config(this.mode);

  final String mode;
  final reads = <ConfigEnum>[];

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async {
    reads.add(configKey);
    if (mode == 'unreadable') {
      throw StateError(mode);
    }
    return mode;
  }

  @override
  Future<int> write({required ConfigEnum configKey, String subConfigKey = '', required String value}) async => 1;
}

class _ControlledTranslations extends TagTranslationService {
  _ControlledTranslations() {
    loadingState.value = LoadingState.success;
  }

  int calls = 0;
  ({Completer<void> started, Completer<void> reply})? _next;

  ({Completer<void> started, Completer<void> reply}) holdNext() => _next = (started: Completer<void>(), reply: Completer<void>());

  @override
  Future<Map<SearchTagIdentity, TagData>> findTagTranslations(Iterable<SearchTagIdentity> identities, {bool Function()? isCurrent}) async {
    calls++;
    final pending = _next;
    _next = null;
    if (pending != null) {
      pending.started.complete();
      await pending.reply.future;
    }
    return {};
  }
}

class _GalleryQueue extends GalleryDownloadService {
  final removed = <int>[];
  int scans = 0;

  @override
  List<GalleryDownloadInfo> get galleries {
    scans++;
    return super.galleries;
  }

  @override
  Future<void> deleteGallery(GalleryDownloadInfo gallery, {bool deleteImages = true}) async {
    removed.add(gallery.gid);
  }
}

class _ArchiveQueue extends ArchiveDownloadService {
  final removed = <int>[];
  final opened = <int>[];
  ArchiveDownloadedData? target;
  void Function()? onOpen;

  @override
  Future<List<GalleryImage>> getUnpackedImages(int gid, {bool computeHash = false}) async {
    opened.add(gid);
    onOpen?.call();
    return [];
  }

  @override
  Future<void> Function() prepareArchiveDeletion(int gid, {ArchiveDownloadedData? displayed}) => () async {
        target = displayed;
        removed.add(gid);
      };
}

GalleryDownloadInfo _gallery(int gid, String title, {required String tags, String? uploader, String published = 'legacy timestamp'}) => GalleryDownloadInfo(
      gid: gid,
      token: '1234567890',
      title: title,
      uploader: uploader,
      category: 'Non-H',
      pageCount: 1,
      galleryUrl: 'https://e-hentai.org/g/$gid/1234567890/',
      thumbnailsCountPerPage: 20,
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: 1, totalCount: 1, downloadStatus: DownloadStatus.downloaded),
      imageHrefs: [null],
      priority: 1,
      sortOrder: gid,
      group: 'fixture',
      downloadOriginalImage: false,
      tags: tags,
      tagRefreshTime: null,
      publishTime: published,
      insertTime: '2026-01-01 00:00:00',
      onSpeedUpdate: () {},
    );

ArchiveDownloadedData _archive(int gid, String title, {required String tags, String? uploader}) => ArchiveDownloadedData(
      gid: gid,
      token: '1234567890',
      title: title,
      uploader: uploader,
      category: 'Non-H',
      pageCount: 1,
      galleryUrl: 'https://e-hentai.org/g/$gid/1234567890/',
      coverUrl: '',
      archivePageUrl: '',
      archiveStatusCode: ArchiveStatus.completed.code,
      isOriginal: true,
      parseSource: 0,
      size: 1,
      sortOrder: gid,
      groupName: 'fixture',
      tags: tags,
      publishTime: 'legacy timestamp',
      insertTime: '2026-01-01 00:00:00',
    );

ArchiveDownloadInfo _archiveTask() => ArchiveDownloadInfo(
      size: 1,
      parseSource: 0,
      archiveStatus: ArchiveStatus.completed,
      cancelToken: CancelToken(),
      speedComputer: SpeedComputer(),
      sortOrder: 0,
      group: 'fixture',
    );
