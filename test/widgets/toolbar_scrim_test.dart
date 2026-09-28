import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/widgets/rasterized_gradient.dart';
import 'package:plezy/widgets/toolbar_scrim.dart';

void main() {
  testWidgets('the scrim paints a gradient by default and none when switched off', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ToolbarScrim(child: Text('clock'))));
    expect(find.byType(RasterizedGradient), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: ToolbarScrim(scrim: false, child: Text('clock'))));
    expect(find.byType(RasterizedGradient), findsNothing);
    expect(find.text('clock'), findsOneWidget);
  });
}
