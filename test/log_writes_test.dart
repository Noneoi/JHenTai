import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:logger/logger.dart';

class _Quiet extends LogPrinter {
  @override
  List<String> log(LogEvent event) => [];
}

class _Work {
  final started = List.generate(3, (_) => Completer<void>());
  final release = List.generate(3, (_) => Completer<void>());
  int calls = 0;
  int opens = 0;
}

class _DelayFile extends Fake implements File {
  _DelayFile(this.source, this.work);
  final File source;
  final _Work work;
  @override
  String get path => source.path;
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    work.opens++;
    return _DelayHandle(source.openSync(mode: mode), work);
  }
}

class _DelayHandle extends Fake implements RandomAccessFile {
  _DelayHandle(this.source, this.work);
  final RandomAccessFile source;
  final _Work work;
  @override
  Future<RandomAccessFile> writeString(String s, {Encoding encoding = utf8}) async {
    final index = work.calls++;
    work.started[index].complete();
    await work.release[index].future;
    await source.writeString(s, encoding: encoding);
    return this;
  }

  @override
  Future<void> close() => source.close();
}

void main() {
  for (final failure in [false, true]) {
    test(failure ? 'actual write failure releases the broken handle and retries next time' : 'size snapshot finishes with later writes still pending',
        () async {
      final root = await Directory.systemTemp.createTemp('jhentai-log-write-');
      final previous = pathService, previousConfig = advancedSetting;
      pathService = PathService()
        ..appDocDir = root
        ..tempDir = root;
      advancedSetting = AdvancedSetting()
        ..enableLogging.value = true
        ..enableVerboseLogging.value = false;
      final service = LogService()..devPrinter = _Quiet();
      final work = _Work();
      final parent = Zone.current;
      addTearDown(() async {
        for (final gate in work.release) {
          if (!gate.isCompleted) {
            gate.complete();
          }
        }
        try {
          await service.clear();
        } finally {
          pathService = previous;
          advancedSetting = previousConfig;
          await root.delete(recursive: true);
        }
      });
      await IOOverrides.runZoned(() async {
        service.info('first');
        await work.started[0].future.timeout(const Duration(seconds: 2));
        if (failure) {
          work.release[0].completeError(const FileSystemException('synthetic disk failure'));
          await pumpEventQueue(times: 2);
          service.info('retry');
          await work.started[1].future.timeout(const Duration(seconds: 2));
          work.release[1].complete();
          final files = await service.listLogs();
          expect(files.single.readAsStringSync(), contains('retry'));
          expect(work.opens, 2);
          return;
        }
        service.info('second');
        final size = service.getSize();
        await pumpEventQueue(times: 2);
        work.release[0].complete();
        await work.started[1].future.timeout(const Duration(seconds: 2));
        service.info('third');
        work.release[1].complete();
        await work.started[2].future.timeout(const Duration(seconds: 2));
        try {
          expect(await size.timeout(const Duration(seconds: 1)), isNot('0.0B'));
        } finally {
          work.release[2].complete();
        }
        expect((await service.listLogs()).single.readAsStringSync(), contains('third'));
        expect(work.opens, 1);
      }, createFile: (name) {
        final source = parent.run(() => File(name));
        return name.startsWith('/dev/fd/') ? _DelayFile(source, work) : source;
      });
    }, skip: !Platform.isMacOS);
  }
}
