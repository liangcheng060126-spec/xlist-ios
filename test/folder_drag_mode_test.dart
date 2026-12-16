import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/folder_drag_mode_surface.dart';
import 'package:xlist/components/folder_drag_tile.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:xlist/components/bottom_sheet/more_bottom_sheet.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/components/object_list/object_list_component.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:xlist/helper/button_helper.dart';
import 'package:xlist/constants/index.dart';

void main() {
  testWidgets(
      'menu activation waits for dismissal and accepts the first held drag',
      (tester) async {
    Get.testMode = true;
    Get.put(DeviceInfoService());
    final controller = _MenuController();
    var moves = 0;
    addTearDown(Get.reset);
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (_, __) => GetMaterialApp(
            home: Obx(() => Scaffold(
                appBar: AppBar(actions: [
                  ButtonHelper.createPullDownButton(
                      controller: controller,
                      path: '/',
                      source: PageSource.HOMEPAGE,
                      pageTag: '')
                ]),
                body: FolderDragModeSurface(
                    active: controller.isFolderDragMode.value,
                    onActivate: controller.startFolderDragMode,
                    onDone: controller.stopFolderDragMode,
                    child: Row(children: [
                      for (final name in ['A', 'B'])
                        SizedBox(
                            width: 150,
                            height: 140,
                            child: controller.isFolderDragMode.value
                                ? FolderDragTile(
                                    scope: 'root',
                                    name: name,
                                    onMove: (_, __) => moves++,
                                    child: Center(child: Text(name)))
                                : Center(child: Text(name)))
                    ])))))));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PullDownButton));
    await tester.pumpAndSettle();
    final activate = find.text('进入拖动模式');
    await tester.ensureVisible(activate);
    await tester.pumpAndSettle();
    expect(activate.hitTestable(), findsOneWidget);
    await tester.tap(activate);
    await tester.pump();
    expect(controller.isFolderDragMode.value, isFalse);
    // pumpAndSettle only follows scheduled frames, not the delayed menu action.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(controller.isFolderDragMode.value, isTrue);
    final from = tester.getCenter(find.text('A'));
    final to = tester.getCenter(find.text('B'));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 650));
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(moves, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  for (final grid in [true, false]) {
    testWidgets(
        '${grid ? 'grid' : 'list'} long press opens menu until empty space unlocks dragging',
        (tester) async {
      Get.testMode = true;
      Get.put(PreferencesStorage());
      Get.put(DeviceInfoService());
      var active = false, moves = 0;
      final objects = ['folder-A', 'folder-B']
          .map((name) => ObjectModel.fromJson({
                'name': name,
                'type': 1,
                'is_dir': true,
                'size': 0,
              }))
          .toList();
      final user = UserModel.fromJson({'role': 2, 'permission': 0});
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        Get.reset();
      });
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (context, child) => GetMaterialApp(home:
                  Scaffold(body: StatefulBuilder(builder: (context, update) {
                return FolderDragModeSurface(
                    active: active,
                    onActivate: () => update(() => active = true),
                    onDone: () => update(() => active = false),
                    child: CustomScrollView(slivers: [
                      if (grid)
                        ObjectGridComponent(
                            path: '/',
                            tag: '',
                            source: 'homepage',
                            userInfo: user,
                            objects: objects,
                            isShowPreview: false,
                            dragMode: active,
                            folderOrderScope: 'root',
                            onFolderMove: (_, __) => moves++)
                      else
                        ObjectListComponent(
                            path: '/',
                            tag: '',
                            source: 'homepage',
                            userInfo: user,
                            objects: objects,
                            isShowPreview: false,
                            dragMode: active,
                            folderOrderScope: 'root',
                            onFolderMove: (_, __) => moves++),
                    ]));
              })))));
      await tester.pumpAndSettle();
      expect(find.byType(FolderDragTile), findsNothing);
      await tester.longPress(find.text('folder-A'));
      await tester.pumpAndSettle();
      expect(find.byType(MoreBottomSheet), findsOneWidget);
      expect(active, isFalse);
      Get.back();
      await tester.pumpAndSettle();
      expect(find.byType(MoreBottomSheet), findsNothing);
      await tester.longPressAt(const Offset(700, 500));
      await tester.pumpAndSettle();
      expect(active, isTrue);
      expect(find.byType(FolderDragTile), findsNWidgets(2));
      final from = tester.getCenter(find.text('folder-A'));
      final to = tester.getCenter(find.text('folder-B'));
      final gesture = await tester.startGesture(from);
      // The first held gesture after activation must remain available to the
      // draggable, even after the long-press deadline has elapsed.
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(moves, 1);
      expect(find.byType(MoreBottomSheet), findsNothing);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.byType(FolderDragTile), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'activating drag mode retains the content state and scroll position',
      (tester) async {
    var active = false, mounts = 0;
    ScrollController? scroll;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(
                builder: (context, update) => FolderDragModeSurface(
                    active: active,
                    onActivate: () => update(() => active = true),
                    onDone: () => update(() => active = false),
                    child: _ContentProbe(onMount: (controller) {
                      mounts++;
                      scroll = controller;
                    }))))));
    scroll!.jumpTo(300);
    await tester.pump();
    await tester.longPressAt(const Offset(400, 450));
    await tester.pumpAndSettle();
    expect(active, isTrue);
    expect(mounts, 1);
    expect(scroll!.offset, 300);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(mounts, 1);
    expect(scroll!.offset, 300);
  });

  for (final backButton in [false, true]) {
    testWidgets(
        'blank long press enables dragging; ${backButton ? 'back' : 'done'} restores browsing',
        (tester) async {
      var active = false, menus = 0, taps = 0;
      final items = ['a', 'b'];
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: StatefulBuilder(builder: (context, update) {
        return FolderDragModeSurface(
          active: active,
          onActivate: () => update(() => active = true),
          onDone: () => update(() => active = false),
          child: CustomScrollView(slivers: [
            const SliverToBoxAdapter(
                child: DragInteractionBlocker(
                    child: SizedBox(height: 60, child: Text('search')))),
            SliverToBoxAdapter(
                child: Row(
                    children: items.map((name) {
              Widget child = GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: active ? null : () => taps++,
                  onLongPress: active ? null : () => menus++,
                  child: SizedBox(
                      width: 150,
                      height: 120,
                      child: Center(child: Text(name))));
              if (active)
                child = FolderDragTile(
                    scope: 'root',
                    name: name,
                    onMove: (from, to) => update(() {
                          items.insert(items.indexOf(to),
                              items.removeAt(items.indexOf(from)));
                        }),
                    child: child);
              return DragInteractionBlocker(child: child);
            }).toList())),
          ]),
        );
      }))));
      expect(find.byType(FolderDragTile), findsNothing);
      await tester.longPress(find.text('a'));
      expect(menus, 1);
      expect(active, isFalse);
      await tester.longPress(find.text('search'));
      expect(active, isFalse);
      await tester.tap(find.text('a'));
      expect(taps, 1);
      await tester.longPressAt(const Offset(400, 450));
      await tester.pumpAndSettle();
      expect(active, isTrue);
      expect(find.text('完成'), findsOneWidget);
      expect(find.byType(FolderDragTile), findsNWidgets(2));
      await tester.tap(find.text('a'));
      expect(taps, 1);
      final from = tester.getCenter(find.text('a'));
      final to = tester.getCenter(find.text('b'));
      final gesture = await tester.startGesture(from);
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(items, ['b', 'a']);
      expect(menus, 1);
      if (backButton) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.text('完成'));
      }
      await tester.pumpAndSettle();
      expect(active, isFalse);
      expect(find.byType(FolderDragTile), findsNothing);
      await tester.tap(find.text('a'));
      expect(taps, 2);
      expect(tester.takeException(), isNull);
    });
  }
}

class _MenuController {
  final userInfo = UserModel.fromJson({'role': 2, 'permission': 0}).obs;
  final layoutType = LayoutType.GRID.obs;
  final sortType = SortType.NAME_ASC.obs;
  final isFolderDragMode = false.obs;
  void startFolderDragMode() => isFolderDragMode.value = true;
  void stopFolderDragMode() => isFolderDragMode.value = false;
}

class _ContentProbe extends StatefulWidget {
  const _ContentProbe({required this.onMount});
  final void Function(ScrollController) onMount;
  @override
  State<_ContentProbe> createState() => _ContentProbeState();
}

class _ContentProbeState extends State<_ContentProbe> {
  final controller = ScrollController();
  @override
  void initState() {
    super.initState();
    widget.onMount(controller);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView(
      controller: controller, children: const [SizedBox(height: 3000)]);
}
