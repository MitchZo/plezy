import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/editor_widgets.dart';

import '../test_helpers/theme.dart';

void main() {
  testWidgets('Back keeps checked ratings and removals in a short multiple-choice dialog', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [testMonoTokens]),
        home: const Scaffold(body: Text('Editor')),
      ),
    );
    final result = showChoiceDialog<String>(
      tester.element(find.text('Editor')),
      title: 'Ratings',
      options: [('TV-MA', 'TV-MA'), ('R', 'R'), for (var i = 0; i < 10; i++) ('$i', 'Option $i')],
      selected: {'R'},
      multiple: true,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('TV-MA'));
    await tester.tap(find.text('R'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Option 1'), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('Done').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, {'TV-MA'});
  });
}
