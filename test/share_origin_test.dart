import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/share_origin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sharing without context has a finite nonempty iPad anchor', () {
    final origin = sharePositionOrigin();
    expect(origin.isFinite, true);
    expect(origin.isEmpty, false);
    expect(origin.width, 1);
    expect(origin.height, 1);
  });

  testWidgets('sharing uses the laid-out widget bounds', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
        home: Center(
      child: SizedBox(key: key, width: 120, height: 80),
    )));
    expect(sharePositionOrigin(key.currentContext),
        tester.getRect(find.byKey(key)));
  });

  testWidgets('zero-sized and unmounted widgets use a safe fallback',
      (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
        MaterialApp(home: Center(child: SizedBox.shrink(key: key))));
    final context = key.currentContext!;
    expect(sharePositionOrigin(context).isEmpty, false);
    await tester.pumpWidget(const SizedBox());
    expect(sharePositionOrigin(context).isEmpty, false);
    expect(tester.takeException(), isNull);
  });
}
