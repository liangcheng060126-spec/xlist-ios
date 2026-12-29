import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/pages/homepage/playlist_page.dart';

void main() {
  testWidgets('PlaylistPage navigation bar adapts to dark and light mode',
      (tester) async {
    Get.testMode = true;
    addTearDown(Get.reset);
    for (final brightness in [Brightness.dark, Brightness.light]) {
      final theme = brightness == Brightness.dark
          ? ThemeData.dark()
          : ThemeData.light();
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(brightness),
          theme: theme,
          home: const PlaylistPage(),
        ),
      );
      await tester.pump();
      final bar = tester
          .widget<CupertinoNavigationBar>(find.byType(CupertinoNavigationBar));
      expect(bar.brightness, brightness);
      expect(
        bar.backgroundColor,
        brightness == Brightness.dark
            ? const Color.fromARGB(255, 18, 18, 18)
            : const Color.fromARGB(255, 242, 242, 247),
      );
      final title = tester.widget<Text>(find.text('播放列表'));
      expect(title.style?.color, theme.colorScheme.onSurface);
    }
  });
}
