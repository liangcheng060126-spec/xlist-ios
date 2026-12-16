import 'dart:io';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:xlist/components/fijkplayer/default_panel.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/button_helper.dart';
import 'package:xlist/helper/click_frequency.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/storages/preferences_storage.dart';

class _Notifications extends PlayerNotificationService {
  final handler = PlayerNotificationHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

class _FolderController extends GetxController with FolderOrdering {
  final userInfo = UserModel().obs;
  final layoutType = LayoutType.GRID.obs;
  @override
  final sortType = SortType.NAME_ASC.obs;
  @override
  final objects = <ObjectModel>[
    ObjectModel.fromJson({'name': 'a', 'is_dir': true, 'type': 1}),
    ObjectModel.fromJson({'name': 'b', 'is_dir': true, 'type': 1}),
  ].obs;
  @override
  String get folderOrderScope => 'test-frequency';
  @override
  ClickFrequencyStore get clickFrequencyStore => ClickFrequencyStore(
      read: (_) => {'[true,"b"]': 5}, write: (_, __) async {});
  @override
  Future<void> clearFolderOrder() async {}
  @override
  Future<void> getObjectList(
      {bool refresh = false, bool retryAuth = true}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-playback-crash-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  setUp(() {
    Get.testMode = true;
    Get.put(PreferencesStorage());
    Get.put(DeviceInfoService());
    Get.put<PlayerNotificationService>(_Notifications());
    messenger.setMockMethodCallHandler(const MethodChannel('befovy.com/fijk'),
        (call) async => call.method == 'createPlayer' ? 703 : null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('befovy.com/fijkplayer/703'), (_) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('befovy.com/fijkplayer/event/703'),
        (_) async => null);
  });
  tearDown(Get.reset);

  testWidgets(
      'actual frequency menu callback sorts RxList without dynamic extension dispatch',
      (tester) async {
    final controller = _FolderController();
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (_, __) => GetMaterialApp(
            home: Scaffold(
                body: ButtonHelper.createPullDownButton(
                    controller: controller,
                    path: '/',
                    source: PageSource.DETAIL,
                    pageTag: 'test')))));
    final button = tester.widget<PullDownButton>(find.byType(PullDownButton));
    final items =
        button.itemBuilder(tester.element(find.byType(PullDownButton)));
    final entry = items
        .whereType<PullDownMenuItem>()
        .singleWhere((item) => item.title == '点击频率（从高到低）');
    entry.onTap!();
    await tester.pump();
    expect(controller.objects.map((item) => item.name), ['b', 'a']);
    expect(controller.sortType.value, SortType.CLICK_DESC);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    Get.find<PreferencesStorage>().sortType.val = SortType.TIME_DESC;
  });

  for (final drawer in ['subtitle', 'audio', 'playlist']) {
    testWidgets('$drawer delayed open is cancelled when the panel unmounts',
        (tester) async {
      final player = FijkPlayer();
      await tester.runAsync(() async => await player.id);
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (_, __) => GetMaterialApp(
              home: Scaffold(
                  body: Builder(
                      builder: (context) => Stack(children: [
                            FijkDefaultPanel(
                                player: player,
                                buildContext: context,
                                viewSize: const Size(400, 300),
                                texturePos: const Rect.fromLTWH(0, 0, 400, 300),
                                playerTitle: 'test',
                                subtitles: [],
                                subtitleNameList: [],
                                audioTracks: [],
                                timedTextTracks: [])
                          ]))))));
      final dynamic state = tester.state(find.byType(FijkDefaultPanel));
      if (drawer == 'subtitle') state.changeSubtitleDrawerState(true);
      if (drawer == 'audio') state.changeAudioDrawerState(true);
      if (drawer == 'playlist') state.changePlaylistDrawerState(true);
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      await tester.runAsync(player.release);
    });
  }
}
