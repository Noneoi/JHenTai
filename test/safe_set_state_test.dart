import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/extension/widget_extension.dart';

void main() {
  testWidgets('safe state updates rebuild while mounted and skip callbacks after disposal', (tester) async {
    await tester.pumpWidget(const _Counter());
    final state = tester.state<_CounterState>(find.byType(_Counter));
    state.increment();
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.increment();
    expect(state.count, 1);
  });
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> with SafeSetStateMixin {
  int count = 0;

  void increment() => setStateSafely(() => count++);

  @override
  Widget build(BuildContext context) => Text('$count', textDirection: TextDirection.ltr);
}
