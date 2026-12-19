import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/default_focus.dart';

void main() {
  testWidgets('a screen with nothing focused gives its first item focus', (tester) async {
    final first = FocusNode(debugLabel: 'first');
    final second = FocusNode(debugLabel: 'second');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultFocus(
          child: Column(
            children: [
              Focus(focusNode: first, child: const Text('First')),
              Focus(focusNode: second, child: const Text('Second')),
            ],
          ),
        ),
      ),
    );
    await tester.pump(DefaultFocus.firstCheck);
    await tester.pump();
    expect(first.hasFocus, isTrue);

    // The focused item goes away: the first one left takes focus again.
    second.requestFocus();
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultFocus(
          child: Column(children: [Focus(focusNode: first, child: const Text('First'))]),
        ),
      ),
    );
    await tester.pump(DefaultFocus.checkEvery);
    await tester.pump();
    expect(first.hasFocus, isTrue);
  });

  testWidgets("a screen's own choice of focus is kept", (tester) async {
    final second = FocusNode(debugLabel: 'second');
    addTearDown(second.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultFocus(
          child: Column(
            children: [
              const Focus(child: Text('First')),
              Focus(focusNode: second, autofocus: true, child: const Text('Second')),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(DefaultFocus.checkEvery);
    await tester.pump();
    expect(second.hasFocus, isTrue);
  });
}
