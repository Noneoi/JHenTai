import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/pages/setting/advanced/loglist/log_list_page.dart';
import 'package:jhentai/src/pages/setting/advanced/setting_advanced_page.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/utils/byte_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingState, LoadingStateIndicator;
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'fixtures/pump_io.dart';

class _Quiet extends LogPrinter {
  int starts = 0;
  @override
  Future<void> init() async {
    starts++;
  }

  @override
  List<String> log(LogEvent event) => [];
}

class _FailOnce extends _Quiet {
  @override
  Future<void> init() async {
    await super.init();
    if (starts == 1) {
      throw StateError('synthetic printer init');
    }
  }
}

class _FailClear extends LogService {
  final first = Completer<void>();
  int requests = 0;
  @override
  Future<void> clear() => ++requests == 1 ? first.future : Future<void>.value();
  @override
  Future<String> getSize() async => requests == 0 ? '11B' : '0B';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, dir;
  late LogService service;
  late _Quiet console;
  File inDir(String name) => File(p.join(dir.path, name));
  const logFile = '2026-12-23_04-05-06.log';
  const logError = '2026-12-23_04-05-05_error.log';
  const logDownload = '2026-12-23_04-05-04_download.log';
  String read(List<File> files, String suffix) => files.singleWhere((f) => f.path.endsWith(suffix)).readAsStringSync();
  String mainLog(List<File> files) => files.singleWhere((f) => !f.path.endsWith('_error.log') && !f.path.endsWith('_download.log')).readAsStringSync();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('jhentai-logs-');
    dir = Directory(p.join(root.path, 'logs'));
    final prior = pathService;
    final old = advancedSetting;
    final oldLog = log;
    pathService = PathService()
      ..appDocDir = root
      ..tempDir = root;
    advancedSetting = AdvancedSetting()
      ..enableLogging.value = true
      ..enableVerboseLogging.value = true;
    console = _Quiet();
    log = service = LogService()..devPrinter = console;
    addTearDown(() async {
      try {
        await service.clear();
      } finally {
        log = oldLog;
        advancedSetting = old;
        pathService = prior;
        await root.delete(recursive: true);
      }
    });
  });

  test('missing directory and missing path never create files for size, listing or clear; next write recovers', () async {
    expect(await service.getSize(), byte2String(0));
    expect(await service.listLogs(), isEmpty);
    await service.clear();
    expect(dir.existsSync(), false);
    pathService.appDocDir = null;
    service.error('missing storage');
    expect(await service.getSize(), byte2String(0));
    expect(service.logDirPath, isNull);
    pathService.appDocDir = root;
    service.info('recovered storage');
    expect(mainLog(await service.listLogs()), contains('recovered storage'));
  });

  test('one cold burst of 600 ordered records, first write waits for printer, all three files, no duplicates', () async {
    for (int i = 0; i < 600; i++) {
      service.info('fixture-[$i]');
      if (i % 50 == 0) {
        service.download('transfer-[$i]');
      }
      if (i % 100 == 0) {
        service.warning('warn-[$i]');
      }
    }
    final logs = await service.listLogs();
    expect(console.starts, 1);
    expect(logs, hasLength(3));
    expect(logs.every(service.isLogFile), true);
    final expected = List.generate(600, (i) => '$i');
    expect(RegExp(r'fixture-\[(\d+)\]').allMatches(mainLog(logs)).map((m) => m[1]).toList(), expected);
    expect(RegExp(r'transfer-').allMatches(read(logs, '_download.log')), hasLength(12));
    expect(RegExp(r'warn-').allMatches(read(logs, '_error.log')), hasLength(6));
    expect(mainLog(logs), isNot(contains('transfer-')));
    final count = logs.fold(0, (int sum, f) => sum + f.lengthSync());
    expect(await service.getSize(), byte2String(count.toDouble()));
  });

  test('live flags never send disabled records to already open writers; re-enable works', () async {
    service.trace('on-trace');
    service.download('on-download');
    service.error('on-error');
    final logs = await service.listLogs();
    final download = read(logs, '_download.log');
    final warning = read(logs, '_error.log');
    expect(download, contains('on-download'));
    expect(warning, contains('on-error'));
    advancedSetting.enableVerboseLogging.value = false;
    service.trace('blocked-trace');
    service.download('blocked-download');
    service.warning('regular-warning');
    service.error('regular-error');
    service.info('regular-info');
    await service.getSize();
    expect(read(logs, '_download.log'), download);
    expect(read(logs, '_error.log'), warning);
    final text = mainLog(logs);
    for (final s in ['on-trace', 'regular-warning', 'regular-error', 'regular-info']) {
      expect(text, contains(s));
    }
    expect(text, isNot(contains('blocked-')));
    advancedSetting.enableLogging.value = false;
    advancedSetting.enableVerboseLogging.value = true;
    service.info('disabled-info');
    service.error('disabled-error');
    service.download('disabled-download');
    await service.getSize();
    expect(read(logs, '_download.log'), download);
    expect(read(logs, '_error.log'), warning);
    expect(mainLog(logs), text);
    advancedSetting.enableLogging.value = true;
    service.download('resumed');
    service.warning('resumed');
    await service.getSize();
    for (final file in logs) {
      expect(file.readAsStringSync(), contains('resumed'));
    }
    expect(console.starts, 1);
  });

  test('re-enabling detailed logs does not copy a warning accepted while disabled during clear', () async {
    advancedSetting.enableVerboseLogging.value = false;
    final clearing = service.clear();
    service.warning('ordinary-only');
    service.download('not-allowed');
    advancedSetting.enableVerboseLogging.value = true;
    await clearing;
    final logs = await service.listLogs();
    expect(logs, hasLength(1));
    expect(mainLog(logs), contains('ordinary-only'));
    expect(mainLog(logs), isNot(contains('not-allowed')));
  });

  test('clear ordered against in-flight initialization, concurrent clears and subsequent writes; external removal after clear', () async {
    service.info('before');
    final clearing = service.clear();
    final second = service.clear();
    expect(identical(clearing, second), true);
    service.info('after');
    await clearing;
    final text = mainLog(await service.listLogs());
    expect(text, isNot(contains('before')));
    expect(text, contains('after'));
    for (var i = 0; i < 10; i++) {
      service.error('pre-$i');
      service.download('pre-$i');
      final pending = service.clear();
      service.info('post-$i');
      await pending;
      final logs = await service.listLogs();
      expect(logs, hasLength(1));
      expect(mainLog(logs), contains('post-$i'));
      expect(mainLog(logs), isNot(contains('pre-')));
    }
    await service.clear();
    expect(dir.existsSync(), true);
    expect(dir.listSync(), isEmpty);
    dir.deleteSync();
    service.info('recreated');
    expect(mainLog(await service.listLogs()), contains('recreated'));
  });

  test('uninitialized service lists and clears only the three generated patterns, preserving siblings, links and nested entries', () async {
    dir.createSync();
    for (final name in [logFile, logError, logDownload]) {
      inDir(name).writeAsStringSync('log');
    }
    final nested = Directory(p.join(dir.path, 'nested'))..createSync();
    final target = File(p.join(root.path, 'outside'))..writeAsStringSync('target');
    final link = Link(p.join(dir.path, '2026-12-23_04-05-03.log'))..createSync(target.path);
    final badLink = Link(p.join(dir.path, '2026-12-23_04-05-02.log'))..createSync(p.join(root.path, 'missing'));
    final directoryLink = Link(p.join(dir.path, 'data'))..createSync(nested.path);
    final keep = [
      File(p.join(nested.path, logFile)),
      inDir('plain.log'),
      inDir('2026-02-30_01-02-03.log'),
      inDir('2026-12-23_04-05-01_info.log'),
      inDir('2026-12-23_04-05-06.log.bak'),
      inDir('private.txt')
    ];
    for (final file in keep) {
      file.writeAsStringSync('keep');
    }
    final hard = inDir('2026-12-23_04-05-00.log');
    if (Platform.isMacOS) {
      expect((await Process.run('/bin/ln', [target.path, hard.path])).exitCode, 0);
    }
    expect((await service.listLogs()).map((f) => p.basename(f.path)), unorderedEquals([logFile, logError, logDownload]));
    expect(await service.getSize(), byte2String(9));
    await service.clear();
    expect(await service.getSize(), byte2String(0));
    for (final file in keep) {
      expect(file.readAsStringSync(), 'keep');
    }
    for (final l in [link, badLink, directoryLink]) {
      expect(l.existsSync(), true);
    }
    if (Platform.isMacOS) {
      expect(hard.readAsStringSync(), 'target');
    }
    expect(target.readAsStringSync(), 'target');
    expect(nested.existsSync(), true);
  }, skip: Platform.isWindows);

  test('existing directory link, linked parent and ordinary file in place of directory fail closed, then retry', () async {
    final outside = Directory(p.join(root.path, 'outside'))..createSync();
    final other = File(p.join(outside.path, logFile))..writeAsStringSync('untouched');
    final link = Link(dir.path)..createSync(outside.path);
    service.error('do not follow');
    service.download('do not follow');
    expect(await service.listLogs(), isEmpty);
    await service.clear();
    expect(link.existsSync(), true);
    expect(other.readAsStringSync(), 'untouched');
    expect(outside.listSync(), hasLength(1));
    link.deleteSync();
    final parent = Link(p.join(root.path, 'parent'))..createSync(outside.path);
    pathService.appDocDir = Directory(parent.path);
    service.warning('do not follow');
    await service.clear();
    expect(outside.listSync(), hasLength(1));
    pathService.appDocDir = root;
    final blocker = File(dir.path)..writeAsStringSync('not a directory');
    service.info('blocked');
    expect(await service.listLogs(), isEmpty);
    expect(blocker.readAsStringSync(), 'not a directory');
    blocker.deleteSync();
    service.info('storage recovered');
    expect(mainLog(await service.listLogs()), contains('storage recovered'));
  }, skip: Platform.isWindows);

  test('timestamp symlinks never receive a write or get deleted, legitimate next attempt recovers', () async {
    dir.createSync();
    final target = File(p.join(root.path, 'target'))..writeAsStringSync('untouched');
    final stamp = DateFormat('yyyy-MM-dd_HH-mm-ss', 'en_US');
    final now = DateTime.now();
    final links = <Link>[];
    for (var seconds = -2; seconds <= 8; seconds++) {
      final prefix = stamp.format(now.add(Duration(seconds: seconds)));
      for (final suffix in ['', '_error', '_download']) {
        links.add(Link(p.join(dir.path, '$prefix$suffix.log'))..createSync(target.path));
      }
    }
    service.warning('warning');
    service.download('sample');
    await service.getSize();
    await service.clear();
    expect(target.readAsStringSync(), 'untouched');
    for (final link in links) {
      expect(link.existsSync(), true);
      link.deleteSync();
    }
    service.info('works again');
    expect(mainLog(await service.listLogs()), contains('works again'));
  }, skip: Platform.isWindows);

  test('a swapped log directory cannot redirect an active file or clear to a peer', () async {
    service.info('initial');
    final previous = (await service.listLogs()).single;
    final saved = dir.renameSync(p.join(root.path, 'old'));
    final outside = Directory(p.join(root.path, 'outside'))..createSync();
    final target = File(p.join(outside.path, p.basename(previous.path)))..writeAsStringSync('safe');
    Link(dir.path).createSync(outside.path);
    service.info('active after swap');
    service.error('new after swap');
    service.download('new after swap');
    await service.clear();
    expect(outside.listSync(), hasLength(1));
    expect(target.readAsStringSync(), 'safe');
    expect(saved.existsSync(), true);
    expect(await service.listLogs(), isEmpty);
  }, skip: Platform.isWindows);

  test('a one-shot printer initialization failure can recover without poisoning clear or the next log', () async {
    final printer = _FailOnce();
    service.devPrinter = printer;
    service.info('first');
    await pumpEventQueue(times: 2);
    service.info('second');
    expect(mainLog(await service.listLogs()), contains('second'));
    expect(printer.starts, 2);
  });

  testWidgets('log list shows newest valid files only, rechecks links inserted before a tap', (tester) async {
    dir.createSync();
    for (final name in [logFile, logDownload, 'keep.log']) {
      inDir(name).writeAsStringSync('fixture');
    }
    final link = Link(inDir(logError).path)..createSync(inDir('keep.log').path);
    await tester.pumpWidget(const GetMaterialApp(home: LogListPage()));
    await pumpUntil(tester, () => find.text(logFile).evaluate().isNotEmpty);
    expect(find.text('keep.log'), findsNothing);
    expect(find.text(logError), findsNothing);
    expect(tester.getTopLeft(find.text(logFile)).dy, lessThan(tester.getTopLeft(find.text(logDownload)).dy));
    inDir(logFile).deleteSync();
    Link(inDir(logFile).path).createSync(link.path);
    await tester.tap(find.text(logFile));
    await pumpUntil(tester, () => find.text(logFile).evaluate().isEmpty);
    expect(find.text(logDownload), findsOneWidget);
    expect(tester.takeException(), isNull);
    Get.reset();
  }, skip: Platform.isWindows);

  testWidgets('concurrent long-press clear is gated and failure can be retried', (tester) async {
    final failing = _FailClear();
    log = failing;
    await tester.pumpWidget(const GetMaterialApp(home: SettingAdvancedPage()));
    final row = find.widgetWithText(ListTile, 'clearLogs'.tr);
    final indicator = find.descendant(of: row, matching: find.byType(LoadingStateIndicator));
    LoadingState state() => tester.widget<LoadingStateIndicator>(indicator).loadingState;
    await pumpUntil(tester, () => state() == LoadingState.success);
    await tester.longPress(row);
    await tester.longPress(row);
    expect(failing.requests, 1);
    expect(state(), LoadingState.loading);
    failing.first.completeError(const FileSystemException('isolated'));
    await tester.pump();
    await tester.pump();
    expect(state(), LoadingState.error);
    await tester.longPress(row);
    await pumpUntil(tester, () => state() == LoadingState.success);
    expect(failing.requests, 2);
    expect(find.text('0B'), findsOneWidget);
    expect(tester.takeException(), isNull);
    Get.reset();
  });
}
