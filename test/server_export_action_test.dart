import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/server_export_action.dart';

void main() {
  testWidgets('tap copies while long press only saves JSON', (tester) async {
    var copies = 0, saves = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
      height: 80,
      child: Row(children: [
        ServerExportAction(onCopy: () => copies++, onSave: () => saves++)
      ]),
    ))));
    await tester.tap(find.text('导出'));
    expect(copies, 1);
    expect(saves, 0);
    await tester.longPress(find.text('导出'));
    expect(copies, 1);
    expect(saves, 1);
  });
}
