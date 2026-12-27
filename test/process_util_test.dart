import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/process_util.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ViewerLog messages;

  setUp(() {
    final previous = log;
    messages = _ViewerLog();
    log = messages;
    addTearDown(() => log = previous);
  });

  test('a rejected viewer launch is reported once without logging the command or gallery', () async {
    const failure = ProcessException('/private/viewer', ['/private/book'], 'Unavailable', 2);
    await runThirdPartyViewer(() async => throw failure);
    expect(messages.errors, hasLength(1));
    expect(messages.errors.single, contains('ProcessException'));
    expect(messages.errors.single, isNot(contains('/private')));
  });

  test('a synchronous launch failure has no result to inspect', () async {
    await runThirdPartyViewer(() => throw ArgumentError('bad path'));
    expect(messages.errors, hasLength(1));
  });

  test('viewer stderr and silent failed exits are each reported once, success is quiet', () async {
    await runThirdPartyViewer(() async => ProcessResult(1, 0, '', ''));
    expect(messages.errors, isEmpty);
    await runThirdPartyViewer(() async => ProcessResult(2, 0, '', '/private/book'));
    expect(messages.errors, hasLength(1));
    expect(messages.errors.single, isNot(contains('/private')));
    await runThirdPartyViewer(() async => ProcessResult(3, 5, '', ''));
    expect(messages.errors, hasLength(2));
    expect(messages.errors.last, contains('5'));
  });
}

class _ViewerLog extends LogService {
  final errors = <String>[];

  @override
  void error(Object msg, [Object? error, StackTrace? stackTrace]) {
    errors.add('$msg $error');
  }
}
