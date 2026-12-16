import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/components/file_browser_scroll_physics.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/components/object_list/object_list_component.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/services/device_info_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Initialise the real box outside the widget test's fake timer zone.
    final directory =
        await Directory.systemTemp.createTemp('xlist-scroll-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  for (final grid in [true, false]) {
    testWidgets(
        '${grid ? 'grid' : 'list'} shows names on the first frame after a large scroll',
        (tester) async {
      Get.testMode = true;
      Get.put(PreferencesStorage());
      Get.put(DeviceInfoService());
      final controller = ScrollController();
      final objects = List.generate(
          200,
          (i) => ObjectModel.fromJson({
                'name': 'folder-${i.toString().padLeft(3, '0')}',
                'type': 1,
                'is_dir': true,
                'size': 0,
                'modified': '2026-11-04T00:00:00Z',
              }));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        controller.dispose();
        Get.reset();
      });
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (_, __) => GetMaterialApp(
                  home: Scaffold(
                      body: CustomScrollView(
                          controller: controller,
                          physics: const FileBrowserScrollPhysics(),
                          cacheExtent: FileBrowserScrollPhysics.cacheExtent,
                          slivers: [
                    grid
                        ? ObjectGridComponent(
                            path: '/',
                            tag: '',
                            source: 'detail',
                            userInfo: UserModel.fromJson(
                                {'role': 2, 'permission': 0}),
                            objects: objects,
                            isShowPreview: false)
                        : ObjectListComponent(
                            path: '/',
                            tag: '',
                            source: 'detail',
                            userInfo: UserModel.fromJson(
                                {'role': 2, 'permission': 0}),
                            objects: objects,
                            isShowPreview: false)
                  ])))));

      int visibleNames() => find
              .byWidgetPredicate((widget) =>
                  widget is Text &&
                  (widget.data?.startsWith('folder-') ?? false))
              .evaluate()
              .where((element) {
            final box = element.findRenderObject() as RenderBox;
            return box.hasSize &&
                (box.localToGlobal(Offset.zero) & box.size)
                    .overlaps(const Rect.fromLTWH(0, 0, 800, 600));
          }).length;
      expect(visibleNames(), greaterThanOrEqualTo(grid ? 6 : 4));
      controller.jumpTo(4200);
      await tester.pump();
      expect(visibleNames(), greaterThanOrEqualTo(grid ? 6 : 4));
      expect(tester.takeException(), isNull);
    });
  }

  test('fast flings stay bounded and repeated swipes do not build momentum',
      () {
    for (final parent in [
      const BouncingScrollPhysics(),
      const ClampingScrollPhysics()
    ]) {
      final physics = const FileBrowserScrollPhysics().applyTo(parent);
      final position = FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 30000,
          pixels: 10000,
          viewportDimension: 600,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1);
      for (final velocity in [-20000.0, 20000.0]) {
        final simulation =
            physics.createBallisticSimulation(position, velocity)!;
        expect((simulation.x(0.5) - position.pixels).abs(), lessThan(1200));
        expect(physics.carriedMomentum(velocity), 0);
      }
      expect(physics.shouldAcceptUserOffset(position), isTrue);
      expect(physics.applyPhysicsToUserOffset(position, 30), 30);
    }
  });
}
