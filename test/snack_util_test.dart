import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/utils/snack_util.dart';

void main() {
  testWidgets('background feedback can arrive before the first window or after it closes', (tester) async {
    expect(Get.context, isNull);
    snack('Before', 'unavailable');
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: Text('Ready'))));
    var called = 0;
    snack('Download', 'Try again', onPressed: () => called++);
    await tester.pumpAndSettle();
    expect(find.text('Before'), findsNothing);
    expect(find.text('Download'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(called, 1);
    expect(find.text('Try again'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    snack('After', 'closed');
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
