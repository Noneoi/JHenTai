import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';
import 'package:jhentai/src/widget/grouped_list.dart';

void main() {
  testWidgets('grouped slivers classify once and retain their rows until removal finishes', (tester) async {
    final controller = GroupedListController<String, String>();
    final groups = {'a': true, 'empty': true, 'b': false};
    final items = ['b1', 'a2', 'missing', 'a1'];
    final classified = <String>[];

    Widget buildList(int limit) => MaterialApp(
          home: GroupedList<String, String>(
            controller: controller,
            groups: groups,
            elements: items,
            maxGalleryNum4Animation: limit,
            elementGroup: (item) {
              classified.add(item);
              return item[0];
            },
            groupUniqueKey: (group) => group,
            elementUniqueKey: (item) => item,
            groupBuilder: (_, group, open) => Text('$group $open'),
            elementBuilder: (_, group, item, open) => Text(item),
          ),
        );

    FadeSlideWidget row(String item) => tester.widget<FadeSlideWidget>(find.byKey(ValueKey(item), skipOffstage: false));

    await tester.pumpWidget(buildList(2));
    expect(classified, items);
    expect(find.text('missing'), findsNothing);
    expect(find.text('empty true'), findsOneWidget);
    expect(tester.getTopLeft(find.text('a2')).dy, lessThan(tester.getTopLeft(find.text('a1')).dy));
    expect(row('a2').enableSlideTransition, isTrue);
    expect(row('b1').show, isFalse);

    controller.toggleGroup('b');
    await tester.pumpAndSettle();
    expect(find.text('b true'), findsOneWidget);
    expect(row('b1').show, isTrue);
    expect(groups['b'], isFalse);
    expect(classified, items);

    var finished = false;
    controller.removeElement('a2').then((_) => finished = true);
    await tester.pump();
    expect(finished, isFalse);
    expect(row('a2').show, isFalse);
    expect(row('a1').show, isTrue);
    expect(items, ['b1', 'a2', 'missing', 'a1']);
    await tester.pumpAndSettle();
    expect(finished, isTrue);

    items.remove('a2');
    classified.clear();
    await tester.pumpWidget(buildList(0));
    expect(classified, items);
    expect(find.text('a2'), findsNothing);
    expect(row('a1').enableSlideTransition, isFalse);
    expect(row('b1').show, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(controller.isAttached, isFalse);
  });
}
