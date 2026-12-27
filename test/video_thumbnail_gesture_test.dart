import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/components/object_list/object_list_component.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/storages/preferences_storage.dart';

void main() {
  for (final grid in [true, false]) {
    testWidgets(
        'single and double tap on video ${grid ? 'grid' : 'row'} each open fullscreen once',
        (tester) async {
      Get.testMode = true;
      Get.put<PreferencesStorage>(PreferencesStorage());
      Get.put<DeviceInfoService>(DeviceInfoService());
      final objects = [
        ObjectModel.fromJson(
            {'name': 'clip.mp4', 'type': 2, 'is_dir': false, 'size': 512})
      ];
      final user = UserModel.fromJson({'role': 2, 'permission': 0});
      var opened = 0;
      Map? arguments;
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (context, child) =>
              GetMaterialApp(initialRoute: '/test', getPages: [
                GetPage(
                    name: '/test',
                    page: () => Scaffold(
                            body: CustomScrollView(slivers: [
                          if (grid)
                            ObjectGridComponent(
                                path: '/',
                                tag: '',
                                source: 'homepage',
                                userInfo: user,
                                objects: objects,
                                isShowPreview: false)
                          else
                            ObjectListComponent(
                                path: '/',
                                tag: '',
                                source: 'homepage',
                                userInfo: user,
                                objects: objects,
                                isShowPreview: false),
                        ]))),
                GetPage(
                    name: Routes.VIDEO_PLAYER,
                    page: () {
                      opened++;
                      arguments = Get.arguments as Map;
                      return const Scaffold(body: Text('video opened'));
                    }),
              ])));
      await tester.pumpAndSettle();
      final position = tester.getCenter(find.text('clip.mp4'));
      await tester.tapAt(position);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(arguments?['fullScreen'], isTrue);
      Get.back();
      await tester.pumpAndSettle();
      opened = 0;
      await tester.tapAt(position);
      await tester.pump(const Duration(milliseconds: 70));
      await tester.tapAt(position);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(arguments?['fullScreen'], isTrue);
      expect(arguments?['path'], '/');
      expect(arguments?['name'], 'clip.mp4');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      Get.reset();
    });
  }
}
