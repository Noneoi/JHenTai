import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/setting/advanced/setting_advanced_page.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart' show LoadingState, LoadingStateIndicator;

import 'fixtures/pump_io.dart';

void main() {
  testWidgets('a log size error offers a retry on the log row and leaves the image cache alone', (tester) async {
    final temp = Directory.systemTemp.createTempSync('settings-log-');
    final previousLog = log;
    final previousPaths = pathService;
    final retryLog = _RetryLog();
    log = retryLog;
    pathService = PathService()..tempDir = temp;
    addTearDown(() {
      log = previousLog;
      pathService = previousPaths;
      temp.deleteSync(recursive: true);
      Get.reset();
    });

    await tester.pumpWidget(const GetMaterialApp(home: SettingAdvancedPage()));

    Finder row(String key) => find.widgetWithText(ListTile, key.tr);
    LoadingState status(String key) {
      final indicator = find.descendant(of: row(key), matching: find.byType(LoadingStateIndicator));
      return tester.widget<LoadingStateIndicator>(indicator).loadingState;
    }

    await pumpUntil(tester, () => status('clearImagesCache') == LoadingState.success);
    expect(status('clearLogs'), LoadingState.loading);
    retryLog.firstRead.completeError(const FileSystemException('Unavailable'));
    await tester.pump();
    await tester.pump();
    expect(status('clearLogs'), LoadingState.error);
    expect(status('clearImagesCache'), LoadingState.success);

    await tester.tap(find.descendant(of: row('clearLogs'), matching: find.byIcon(Icons.refresh)));
    await tester.pumpAndSettle();
    expect(find.text('7B'), findsOneWidget);
    expect(status('clearLogs'), LoadingState.success);
  });
}

class _RetryLog extends LogService {
  final firstRead = Completer<String>();

  @override
  Future<String> getSize() => firstRead.isCompleted ? Future.value('7B') : firstRead.future;

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {}
}
