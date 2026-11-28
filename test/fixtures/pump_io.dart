import 'package:flutter_test/flutter_test.dart';

/// Let local file I/O complete and advance Flutter's clock for database and widget callbacks.
Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (int frame = 0; frame < 240; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) {
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Timed out waiting for the operation to finish');
}

Future<T> pumpOperation<T>(WidgetTester tester, Future<T> operation) async {
  bool finished = false;
  operation.then<void>((_) {
    finished = true;
  }, onError: (Object error, StackTrace stack) {
    finished = true;
  });
  await pumpUntil(tester, () => finished);
  return operation;
}
