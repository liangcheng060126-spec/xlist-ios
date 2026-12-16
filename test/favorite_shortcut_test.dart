import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/components/favorite_shortcut.dart';
import 'package:xlist/routes/app_pages.dart';

void main() {
  for (final list in [false, true]) {
    testWidgets(
        'home favorite ${list ? 'list' : 'folder'} opens existing favorite route',
        (tester) async {
      Get.testMode = true;
      await tester.pumpWidget(GetMaterialApp(initialRoute: '/test', getPages: [
        GetPage(
            name: '/test',
            page: () => Scaffold(
                body: SizedBox(
                    width: 300,
                    height: 160,
                    child: FavoriteShortcut(list: list)))),
        GetPage(
            name: Routes.SETTING_FAVORITE,
            page: () => const Scaffold(body: Text('saved files'))),
      ]));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏夹'));
      await tester.pumpAndSettle();
      expect(find.text('saved files'), findsOneWidget);
      expect(Get.currentRoute, Routes.SETTING_FAVORITE);
      await tester.pumpWidget(const SizedBox());
      Get.reset();
    });
  }
}
