import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_logic.dart';
import 'package:jhentai/src/pages/download/list/gallery/gallery_list_download_page.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/gallery_repair_dialog.dart';

void main() {
  late _RepairService service;
  late GalleryDownloadInfo book;

  setUp(() {
    final previousService = galleryDownloadService;
    final previousConfig = localConfigService;
    final previousLayout = styleSetting.actualLayout;
    service = _RepairService();
    book = _book();
    service.allGroups.add('Shelf');
    service.galleryDownloadInfos[book.gid] = book;
    galleryDownloadService = Get.put<GalleryDownloadService>(service, permanent: true);
    Get.put<SuperResolutionService>(superResolutionService, permanent: true);
    localConfigService = _Config();
    styleSetting.actualLayout = LayoutMode.desktop;
    addTearDown(() {
      Get.reset();
      galleryDownloadService = previousService;
      localConfigService = previousConfig;
      styleSetting.actualLayout = previousLayout;
    });
  });

  Future<void> open(WidgetTester tester, {bool grid = false, bool keyboard = false, Locale locale = const Locale('en', 'US')}) async {
    late WidgetBuilder body;
    if (grid) {
      final page = GalleryGridDownloadPage();
      page.logic.enterGroup('Shelf');
      body = page.buildBody;
    } else {
      body = GalleryListDownloadPage().buildBody;
    }
    await tester.pumpWidget(GetMaterialApp(
      locale: locale,
      supportedLocales: [locale],
      translations: LocaleText(),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: Builder(builder: body)),
    ));
    await _frames(tester);
    final more = find.byTooltip('galleryItemActions'.trParams({'title': book.title}));
    expect(more, findsOneWidget);
    if (keyboard) {
      final icon = find.descendant(of: more, matching: find.byIcon(Icons.more_horiz));
      await _tabTo(tester, icon);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    } else {
      final mouse = await tester.startGesture(tester.getCenter(more), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await mouse.up();
    }
    await _frames(tester);
    final menuItem = find.text('galleryRepairMenu'.tr);
    if (keyboard) {
      await _tabTo(tester, menuItem);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    } else {
      await tester.tap(menuItem);
    }
    await _frames(tester);
    expect(service.checks, hasLength(1));
    expect(find.text('galleryRepairChecking'.tr), findsOneWidget);
  }

  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  testWidgets('only a live, completed macOS task offers the page check', (tester) async {
    final logic = GalleryGridDownloadPageLogic();
    expect(logic.canCheckPageFiles(book), defaultTargetPlatform == TargetPlatform.macOS);
    book.downloadProgress.downloadStatus = DownloadStatus.paused;
    expect(logic.canCheckPageFiles(book), isFalse);
    book.downloadProgress.downloadStatus = DownloadStatus.downloaded;
    service.galleryDownloadInfos[book.gid] = _book();
    expect(logic.canCheckPageFiles(book), isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.linux}));

  for (final grid in [false, true]) {
    testWidgets('${grid ? 'grid keyboard menu' : 'list context menu'} checks a single gallery and Escape cancels without downloads', (tester) async {
      await open(tester, grid: grid, keyboard: grid);
      service.checks.single.complete(_Check(issues: [_Issue(1), _Issue(37, empty: true)]));
      await _frames(tester);
      expect(find.text('Page 1 · Missing file'), findsOneWidget);
      expect(find.text('Page 37 · Empty file'), findsOneWidget);
      expect(find.text('Missing files (1) · Empty files (1)'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(service.submitted, isEmpty);
      expect(tester.takeException(), isNull);
    }, variant: mac);
  }

  testWidgets('a disconnected directory can be checked again, and a healthy result has no download button', (tester) async {
    await open(tester);
    service.checks.single.complete(_Check(status: GalleryRepairCheckStatus.directoryUnavailable));
    await _frames(tester);
    expect(find.text('galleryRepairDirectoryUnavailable'.tr), findsOneWidget);
    final retry = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'galleryRepairRetry'.tr)).onPressed!;
    retry();
    retry();
    expect(service.checks, hasLength(2));
    service.checks.last.complete(_Check());
    await _frames(tester);
    expect(find.text('galleryRepairHealthy'.trParams({'count': '2000'})), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(service.submitted, isEmpty);
  }, variant: mac);

  testWidgets('only the confirmed snapshot reaches the service and the disk result distinguishes failed and newly missing pages', (tester) async {
    await open(tester);
    final snapshot = _Check(issues: [_Issue(2), _Issue(9, empty: true)]);
    service.checks.single.complete(snapshot);
    await _frames(tester);
    final confirm = tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    confirm();
    confirm();
    expect(service.submitted, [same(snapshot)]);
    await _frames(tester);
    expect(find.text('stop'.tr), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(service.token!.isCancelled, isTrue);
    expect(find.text('galleryRepairStopping'.tr), findsOneWidget);
    service.result.complete(_Result(
      GalleryRepairResultStatus.cancelled,
      restoredPageNumbers: [2],
      failedPageNumbers: [9],
      verification: _Check(issues: [_Issue(9, empty: true), _Issue(11)]),
    ));
    await _frames(tester);
    expect(find.text('galleryRepairStopped'.tr), findsOneWidget);
    expect(find.text('Page 9 · Empty file · Unrepaired'), findsOneWidget);
    expect(find.text('Page 11 · Missing file · Found on recheck'), findsOneWidget);
    expect(find.text('galleryRepairVerified'.trParams({'restored': '1', 'present': '0', 'failed': '1'})), findsOneWidget);
    await tester.tap(find.text('galleryRepairRetry'.tr));
    await _frames(tester);
    service.checks.last.complete(_Check(issues: [_Issue(11)]));
    await _frames(tester);
    expect(find.text('galleryRepairConfirm'.trParams({'count': '1'})), findsOneWidget);
    expect(service.submitted, hasLength(1));
  }, variant: mac);

  testWidgets('an unverified attempt shows no successful or failed page counts', (tester) async {
    await open(tester);
    service.checks.single.complete(_Check(issues: [_Issue(3)]));
    await _frames(tester);
    await tester.tap(find.byType(FilledButton));
    await _frames(tester);
    service.result.complete(_Result(GalleryRepairResultStatus.ioError, verification: _Check(status: GalleryRepairCheckStatus.ioError)));
    await _frames(tester);
    expect(find.text('galleryRepairIoError'.tr), findsOneWidget);
    expect(find.text('galleryRepairUnverified'.tr), findsOneWidget);
    expect(find.textContaining('Verified on disk.'), findsNothing);
    expect(find.textContaining('Page 3'), findsNothing);
    expect(find.text('galleryRepairRetry'.tr), findsOneWidget);
  }, variant: mac);

  testWidgets('processed pages wait for final disk verification before showing success', (tester) async {
    await open(tester);
    service.checks.single.complete(_Check(issues: [_Issue(3)]));
    await _frames(tester);
    await tester.tap(find.byType(FilledButton));
    service.progress!(_Progress(1, 1));
    await _frames(tester);
    expect(find.text('galleryRepairVerifying'.tr), findsOneWidget);
    expect(find.textContaining('Verified on disk.'), findsNothing);
    service.result.complete(_Result(GalleryRepairResultStatus.completed, alreadyPresentPageNumbers: [3], verification: _Check()));
    await _frames(tester);
    expect(find.text('galleryRepairHealthy'.trParams({'count': '2000'})), findsOneWidget);
    expect(find.text('galleryRepairVerified'.trParams({'restored': '0', 'present': '1', 'failed': '0'})), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  }, variant: mac);

  testWidgets('changing groups drops a pending check, even when the original group is reopened', (tester) async {
    await open(tester, grid: true);
    final logic = GalleryGridDownloadPage().logic;
    logic.backGroup();
    logic.enterGroup('Shelf');
    service.checks.single.complete(_Check(issues: [_Issue(6)]));
    await _frames(tester);
    expect(find.text('galleryRepairTaskChanged'.tr), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(service.submitted, isEmpty);
  }, variant: mac);

  testWidgets('a save error still displays the files that could be verified on disk', (tester) async {
    await open(tester);
    service.checks.single.complete(_Check(issues: [_Issue(3)]));
    await _frames(tester);
    await tester.tap(find.byType(FilledButton));
    await _frames(tester);
    service.result.complete(_Result(GalleryRepairResultStatus.ioError, failedPageNumbers: [3], verification: _Check(issues: [_Issue(3)])));
    await _frames(tester);
    expect(find.text('galleryRepairSaveError'.tr), findsOneWidget);
    expect(find.text('Page 3 · Missing file · Unrepaired'), findsOneWidget);
    expect(find.text('galleryRepairUnverified'.tr), findsNothing);
  }, variant: mac);

  testWidgets('a second dialog is suppressed and opening a different route discards the pending check', (tester) async {
    await open(tester);
    final source = tester.element(find.byTooltip('galleryItemActions'.trParams({'title': book.title})));
    await showGalleryRepairDialog(source, service: service, gallery: book, isInScope: () => true, listenToScope: (_) => () {});
    expect(service.checks, hasLength(1));
    final navigator = Navigator.of(source, rootNavigator: true);
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Reader'))));
    await _frames(tester);
    service.checks.single.complete(_Check(issues: [_Issue(3)]));
    await _frames(tester);
    expect(find.text('Reader'), findsOneWidget);
    navigator.pop();
    await _frames(tester);
    expect(find.text('galleryRepairTaskChanged'.tr), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(service.submitted, isEmpty);
  }, variant: mac);

  testWidgets('replacing the original task invalidates even a captured confirmation callback', (tester) async {
    await open(tester);
    service.checks.single.complete(_Check(issues: [_Issue(4)]));
    await _frames(tester);
    final confirm = tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    service.galleryDownloadInfos[book.gid] = _book();
    confirm();
    await tester.pump();
    expect(find.text('galleryRepairTaskChanged'.tr), findsOneWidget);
    expect(service.submitted, isEmpty);
  }, variant: mac);

  testWidgets('leaving a checking dialog cannot reopen it or update a later route', (tester) async {
    await open(tester);
    await tester.tap(find.text('cancel'.tr));
    await _frames(tester);
    service.checks.single.complete(_Check(issues: [_Issue(5)]));
    await _frames(tester);
    expect(find.byType(Dialog), findsNothing);
    expect(service.submitted, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: mac);

  testWidgets('a long issue list is built lazily in a narrow window and can be scrolled from the keyboard', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 440);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, locale: const Locale('ru', 'RU'));
    service.checks.single.complete(_Check(issues: List.generate(2000, (i) => _Issue(i + 1))));
    await _frames(tester);
    final pageOne = find.text('galleryRepairMissingPage'.trParams({'page': '1'}));
    final lastPage = find.text('galleryRepairMissingPage'.trParams({'page': '2000'}));
    expect(pageOne, findsOneWidget);
    expect(lastPage, findsNothing);
    final viewport = tester.widget<Scrollable>(find.descendant(of: find.byType(Dialog), matching: find.byType(Scrollable)).first);
    final position = viewport.controller!.position;
    expect(position.pixels, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _frames(tester);
    expect(position.pixels, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await _frames(tester);
    expect(lastPage, findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: mac);
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

Future<void> _tabTo(WidgetTester tester, Finder target) async {
  final focus = Focus.of(tester.element(target));
  for (int i = 0; i < 20 && !focus.hasPrimaryFocus; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(focus.hasPrimaryFocus, isTrue);
}

GalleryDownloadInfo _book() => GalleryDownloadInfo(
      gid: 7,
      token: 'synthetic',
      galleryUrl: 'https://example.invalid/g/7/synthetic',
      title: 'Synthetic book',
      category: 'Manga',
      pageCount: 2000,
      thumbnailsCountPerPage: 40,
      tasks: [],
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(curCount: 2000, totalCount: 2000, downloadStatus: DownloadStatus.downloaded),
      imageHrefs: [],
      priority: 4,
      sortOrder: 0,
      group: 'Shelf',
      downloadOriginalImage: false,
      tags: '',
      tagRefreshTime: null,
      publishTime: '2026-01-01 00:00',
      insertTime: '2026-01-01 00:00',
      onSpeedUpdate: () {},
    );

class _Config extends LocalConfigService {
  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) async => configKey == ConfigEnum.displayGalleryGroups ? '["Shelf"]' : null;
}

class _RepairService extends GalleryDownloadService {
  final checks = <Completer<GalleryRepairCheck>>[];
  final submitted = <GalleryRepairCheck>[];
  late final result = Completer<GalleryRepairResult>();
  CancelToken? token;
  void Function(GalleryRepairProgress)? progress;

  @override
  Future<GalleryRepairCheck> checkGalleryRepair(GalleryDownloadInfo gallery) {
    final check = Completer<GalleryRepairCheck>();
    checks.add(check);
    return check.future;
  }

  @override
  Future<GalleryRepairResult> repairGalleryPages(GalleryRepairCheck check, {CancelToken? cancelToken, void Function(GalleryRepairProgress)? onProgress}) {
    submitted.add(check);
    token = cancelToken;
    progress = onProgress;
    return result.future;
  }
}

class _Issue extends Fake implements GalleryRepairIssue {
  _Issue(this.pageNumber, {bool empty = false}) : kind = empty ? GalleryRepairIssueKind.empty : GalleryRepairIssueKind.missing;

  @override
  final int pageNumber;
  @override
  final GalleryRepairIssueKind kind;
}

class _Check extends Fake implements GalleryRepairCheck {
  _Check({this.status = GalleryRepairCheckStatus.checked, this.issues = const []});

  @override
  final int pageCount = 2000;
  @override
  final GalleryRepairCheckStatus status;
  @override
  final List<GalleryRepairIssue> issues;
}

class _Result extends Fake implements GalleryRepairResult {
  _Result(this.status, {this.restoredPageNumbers = const [], this.alreadyPresentPageNumbers = const [], this.failedPageNumbers = const [], this.verification});

  @override
  final GalleryRepairResultStatus status;
  @override
  final List<int> restoredPageNumbers;
  @override
  final List<int> alreadyPresentPageNumbers;
  @override
  final List<int> failedPageNumbers;
  @override
  final GalleryRepairCheck? verification;
}

class _Progress extends Fake implements GalleryRepairProgress {
  _Progress(this.processedPages, this.totalPages);

  @override
  final int processedPages;
  @override
  final int totalPages;
}
