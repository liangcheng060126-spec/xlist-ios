import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:xlist/components/favorite_shortcut.dart';
import 'package:xlist/components/grid_density_menu.dart';
import 'package:xlist/components/local_files_shortcut.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/grid_density.dart';
import 'package:xlist/storages/preferences_storage.dart';

ObjectGridComponent grid({bool leading = false}) => ObjectGridComponent(
    path: '/',
    tag: '',
    source: 'homepage',
    userInfo: UserModel(),
    objects: List.generate(
        6,
        (i) => ObjectModel.fromJson({
              'name': '文件夹$i-长名称测试',
              'type': 1,
              'is_dir': true,
              'size': 0,
              'modified': '2026-11-04T00:00:00Z',
            })),
    isShowPreview: false,
    leading: leading ? const FavoriteShortcut() : null,
    shortcuts: leading ? const [LocalFilesShortcut()] : const [],
    folderOrderScope: 'test',
    onFolderMove: (_, __) {});

void main() {
  setUp(() {
    Get.testMode = true;
    Get.put(PreferencesStorage());
  });
  tearDown(Get.reset);
  test(
      'grid density persists across settings instances and clamps invalid values',
      () async {
    var saved = 3;
    GridDensity settings() => GridDensity(
        read: () => saved,
        write: (value) async {
          saved = value;
        });
    await settings().setColumns(6);
    expect(settings().columns.value, 6);
    await settings().setColumns(99);
    expect(settings().columns.value, 6);
    await settings().setColumns(1);
    expect(settings().columns.value, 2);
  });

  testWidgets('slider changes the live grid without dismissing its menu',
      (tester) async {
    Get.testMode = true;
    var saved = 3;
    final density = Get.put(GridDensity(
        read: () => saved,
        write: (value) async {
          saved = value;
        }));
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (context, child) => GetMaterialApp(
                home: Scaffold(
              appBar: AppBar(actions: [
                PullDownButton(
                  itemBuilder: (_) => [
                    PullDownMenuItem(title: '网格', onTap: () {}),
                    const GridDensityMenu()
                  ],
                  buttonBuilder: (context, show) =>
                      TextButton(onPressed: show, child: const Text('菜单')),
                )
              ]),
              body: CustomScrollView(slivers: [grid(leading: true)]),
            ))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('菜单'));
    await tester.pumpAndSettle();
    expect(find.text('每行 3 个'), findsOneWidget);
    final slider = find.byType(Slider);
    final bounds = tester.getRect(slider);
    await tester.dragFrom(
        Offset(bounds.left + bounds.width * 0.25, bounds.center.dy),
        Offset(bounds.width * 0.7, 0));
    await tester.pumpAndSettle();
    expect(density.columns.value, 6);
    expect(saved, 6);
    expect(find.text('每行 6 个'), findsOneWidget);
    final delegate = tester
        .widget<SliverGrid>(find.byType(SliverGrid))
        .gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 6);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    Get.reset();
  });

  testWidgets(
      'slider accepts off-thumb track taps and drags above or below the line',
      (tester) async {
    var saved = 2;
    final density = Get.put(GridDensity(
        read: () => saved,
        write: (value) async {
          saved = value;
        }));
    await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
            body: Center(
      child: SizedBox(width: 280, child: const GridDensityMenu()),
    ))));
    await tester.pumpAndSettle();
    final bounds = tester.getRect(find.byType(Slider));
    expect(bounds.height, greaterThanOrEqualTo(44));
    final left = bounds.left + 22, right = bounds.right - 22;
    await tester
        .tapAt(Offset(left + (right - left) * 0.75, bounds.center.dy + 16));
    await tester.pumpAndSettle();
    expect(density.columns.value, 5);
    expect(saved, 5);
    final gesture = await tester
        .startGesture(Offset((left + right) / 2, bounds.center.dy - 16));
    await gesture.moveTo(Offset(left, bounds.center.dy - 16));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(density.columns.value, 2);
    expect(saved, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dense and spacious grids fit narrow screens and large text',
      (tester) async {
    Get.testMode = true;
    final density = Get.put(GridDensity(read: () => 3, write: (_) async {}));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final width in [320.0, 768.0]) {
      for (final count in [2, 6]) {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        await density.setColumns(count);
        await tester.pumpWidget(ScreenUtilInit(
            designSize: const Size(1080, 1920),
            builder: (context, child) => GetMaterialApp(
                  builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(textScaler: const TextScaler.linear(2)),
                      child: child!),
                  home: Scaffold(
                      body: CustomScrollView(slivers: [grid(leading: true)])),
                )));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull,
            reason: 'width=$width, columns=$count');
        final delegate = tester
            .widget<SliverGrid>(find.byType(SliverGrid))
            .gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, count);
      }
    }
    await tester.pumpWidget(const SizedBox());
    Get.reset();
  });
}
