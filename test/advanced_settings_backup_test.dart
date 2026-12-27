import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/pages/setting/advanced/config_backup_file.dart';
import 'package:jhentai/src/pages/setting/advanced/setting_advanced_page.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import 'fixtures/pump_io.dart';

void main() {
  late Directory root;
  late File target;
  late _Picker picker;
  final previous = jsonEncode([_config('["preserve"]')]);
  final incoming = jsonEncode([_config('["new","書架"]')]);
  const name = 'backup.json';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jhentai-backup-picker-');
    addTearDown(() => root.delete(recursive: true));
    final source = await File('${root.path}/source.json').writeAsString(previous, flush: true);
    target = await source.copy('${root.path}/$name');
    expect(await target.readAsString(), previous);
    picker = _Picker();
  });

  test('cancellation retains the old backup and a mobile picker alone receives the final bytes', () async {
    for (final mobile in [true, false]) {
      expect(await saveConfigBackup(picker, name, incoming, mobile: mobile), isFalse);
      expect(picker.savedBytes, mobile ? utf8.encode(incoming) : isNull);
      expect(await target.readAsString(), previous);
    }
    picker.destination = target.path;
    expect(await saveConfigBackup(picker, name, incoming, mobile: true), isTrue);
    expect(picker.savedBytes, utf8.encode(incoming));
    expect(await target.readAsString(), previous);
    expect(await saveConfigBackup(picker, name, incoming, mobile: false), isTrue);
    expect(picker.savedBytes, isNull);
    expect(await target.readAsBytes(), utf8.encode(incoming));
    expect(root.listSync(), hasLength(2));
  });

  for (final failure in _Fault.values) {
    test('desktop backup preserves the previous file on ${failure.name} and retries cleanly', () async {
      picker.destination = target.path;
      final outside = Zone.current;
      late File staged;
      await expectLater(
        IOOverrides.runZoned(
          () => saveConfigBackup(picker, name, incoming, mobile: false),
          createFile: (path) {
            staged = outside.run(() => File(path));
            expect(staged.parent.path, root.path);
            expect(path, isNot(target.path));
            return _StagedFile(staged, failure);
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await target.readAsBytes(), utf8.encode(previous));
      if (failure == _Fault.nameCollision) {
        expect(await staged.readAsString(), 'another writer');
      } else {
        expect(await staged.exists(), isFalse);
      }
      expect(await saveConfigBackup(picker, name, incoming, mobile: false), isTrue);
      expect(await target.readAsString(), incoming);
    });
  }

  test('a selected link is never replaced and its target remains untouched', () async {
    final link = await Link('${root.path}/alias.json').create(target.path);
    picker.destination = link.path;
    await expectLater(saveConfigBackup(picker, name, incoming, mobile: false), throwsA(isA<FileSystemException>()));
    expect(await link.target(), target.path);
    expect(await target.readAsString(), previous);
    expect(root.listSync(), hasLength(3));
  }, skip: Platform.isWindows);

  testWidgets('settings recover from cancelled pickers, read, collection and encoding failures and report partial imports', (tester) async {
    final (oldLog, paths, service, worker) = (log, pathService, cloudConfigService, isolateService);
    final config = _Config();
    final isolate = _Encoder();
    log = _TestLog();
    pathService = PathService()..tempDir = root;
    cloudConfigService = config;
    isolateService = isolate;
    FilePicker.platform = picker;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 1280);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
      log = oldLog;
      pathService = paths;
      cloudConfigService = service;
      isolateService = worker;
      Get.reset();
    });
    await tester.pumpWidget(GetMaterialApp(locale: const Locale('en', 'US'), translations: LocaleText(), home: const SettingAdvancedPage()));
    initToast(tester.element(find.byType(Scaffold)));
    Finder row(String key) => find.widgetWithText(ListTile, key.tr);
    LoadingState status(String key) =>
        tester.widget<LoadingStateIndicator>(find.descendant(of: row(key), matching: find.byType(LoadingStateIndicator))).loadingState;
    await pumpUntil(tester, () => status('clearImagesCache') == LoadingState.success);

    Future<void> checkIdle([String? message]) async {
      await pumpUntil(tester, () => status('importData') == LoadingState.idle && status('exportData') == LoadingState.idle);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('success'.tr), message == 'success'.tr ? findsOneWidget : findsNothing);
      if (message != null) {
        expect(find.text(message), findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    }

    Future<void> export({bool cancel = false}) async {
      await tester.tap(row('exportData'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(status('exportData'), LoadingState.loading);
      await tester.tap(find.widgetWithText(TextButton, (cancel ? 'cancel' : 'OK').tr));
    }

    picker.pending = Completer<FilePickerResult?>();
    await tester.tap(row('importData'));
    await tester.pump();
    expect(status('importData'), LoadingState.loading);
    expect(tester.widget<ListTile>(row('exportData')).onTap, isNull);
    picker.pending!.complete(null);
    picker.pending = null;
    await checkIdle();
    picker.selection = PlatformFile(name: 'missing.json', path: '${root.path}/missing.json', size: 0);
    await tester.tap(row('importData'));
    await checkIdle('${'importData'.tr} · ${'failed'.tr}');
    expect(config.reads, isEmpty);
    picker.selection = PlatformFile(name: name, size: 1, bytes: utf8.encode(previous));
    config.failure = PartialConfigImport([CloudConfigTypeEnum.quickSearch], CloudConfigTypeEnum.history, StateError('fixture'));
    await tester.tap(row('importData'));
    await checkIdle('${'failed'.tr} · ${'galleryHistory'.tr}\n${'success'.tr} · ${'quickSearch'.tr}');
    config.failure = null;
    await tester.tap(row('importData'));
    await checkIdle('success'.tr);
    expect(config.reads, [previous, previous]);

    await export(cancel: true);
    await checkIdle();
    await export();
    await checkIdle('noData'.tr);
    config.unavailable = true;
    await export();
    await checkIdle('${'exportData'.tr} · ${'failed'.tr}');
    config.unavailable = false;
    config.value = '[null]';
    await export();
    await checkIdle('${'searchHistory'.tr} · ${'invalid'.tr}');
    config.value = '["new","書架"]';
    isolate.fail = true;
    await export();
    await checkIdle('${'exportData'.tr} · ${'failed'.tr}');
    expect(picker.saves, 0);
    isolate.fail = false;
    await export();
    await checkIdle();
    expect(picker.saves, 1);
    expect(target.readAsStringSync(), previous);
    picker.destination = target.path;
    await export();
    await checkIdle('success'.tr);
    expect(target.readAsStringSync(), incoming);
  });
}

enum _Fault { nameCollision, diskFull, corruptWrite, renameFailure }

class _StagedFile implements File {
  final File file;
  final _Fault fault;
  _StagedFile(this.file, this.fault);

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    expect(exclusive, isTrue);
    if (fault == _Fault.nameCollision) {
      await file.writeAsString('another writer');
    }
    return file.create(exclusive: exclusive);
  }

  @override
  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    expect(flush, isTrue);
    if (fault == _Fault.diskFull) {
      await file.writeAsBytes(bytes.take(3).toList());
      throw const FileSystemException('No space left', '', OSError('Disk full', 28));
    }
    return file.writeAsBytes(fault == _Fault.corruptWrite ? [0, ...bytes.skip(1)] : bytes, flush: flush);
  }

  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();

  @override
  Future<File> rename(String newPath) async {
    if (fault == _Fault.renameFailure) {
      throw const FileSystemException('Cannot rename');
    }
    return file.rename(newPath);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => file.delete();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CloudConfig _config(String data) => CloudConfig(
      id: -1,
      shareCode: 'local',
      identificationCode: 'local',
      type: CloudConfigTypeEnum.searchHistory,
      version: '1.0.0',
      config: data,
      ctime: DateTime.utc(2024),
    );

class _Config extends CloudConfigService {
  bool unavailable = false;
  String? value;
  Object? failure;
  final reads = <String>[];

  @override
  Future<CloudConfig?> getLocalConfig(CloudConfigTypeEnum type) async {
    if (unavailable) {
      throw StateError('Cannot read local data');
    }
    return type == CloudConfigTypeEnum.searchHistory && value != null ? _config(value!) : null;
  }

  @override
  Future<void> importFile(String contents) async {
    reads.add(contents);
    if (failure case final error?) {
      throw error;
    }
  }
}

class _Encoder extends IsolateService {
  bool fail = false;

  @override
  Future<String> jsonEncodeAsync(Object object) async {
    if (fail) {
      throw StateError('Cannot serialize');
    }
    return jsonEncode(object);
  }
}

class _TestLog extends LogService {
  @override
  Future<String> getSize() async => '0B';
  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}

class _Picker extends FilePicker {
  PlatformFile? selection;
  String? destination;
  Uint8List? savedBytes;
  int saves = 0;
  Completer<FilePickerResult?>? pending;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    saves++;
    savedBytes = bytes;
    return destination;
  }

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    if (pending case final result?) {
      return result.future;
    }
    return selection == null ? null : FilePickerResult([selection!]);
  }
}
