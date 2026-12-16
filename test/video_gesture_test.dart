import 'dart:async';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/components/fijkplayer/default_panel.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/player_notification_service.dart';

class _Notifications extends PlayerNotificationService {
  final handler = _CountingHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

class _CountingHandler extends PlayerNotificationHandler {
  int updates = 0;
  @override
  void updatePlaybackState(FijkPlayer player) => updates++;
}

void main() {
  testWidgets('double tapping inline video enters fullscreen without pausing',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const root = MethodChannel('befovy.com/fijk');
    const native = MethodChannel('befovy.com/fijkplayer/83');
    const events = MethodChannel('befovy.com/fijkplayer/event/83');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
        root, (call) async => call.method == 'createPlayer' ? 83 : null);
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      return null;
    });
    Get.testMode = true;
    Get.put<DeviceInfoService>(DeviceInfoService());
    final notifications = _Notifications();
    Get.put<PlayerNotificationService>(notifications);
    final player = FijkPlayer();
    await tester.runAsync(() => player.id);
    Future<void> event(Map<String, dynamic> data) async {
      final done = Completer<void>();
      messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope(data),
          (_) => done.complete());
      await done.future;
    }

    await event({'event': 'prepared', 'duration': 26000});
    await event({
      'event': 'state_change',
      'old': FijkState.idle.index,
      'new': FijkState.started.index
    });
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (context, child) => GetMaterialApp(
                home: Scaffold(
                    body: Stack(children: [
              FijkDefaultPanel(
                  player: player,
                  buildContext: context,
                  viewSize: const Size(640, 360),
                  texturePos: const Rect.fromLTWH(0, 0, 640, 360),
                  playerTitle: 'test',
                  subtitles: const [],
                  subtitleNameList: const [],
                  audioTracks: const [],
                  timedTextTracks: const [])
            ])))));
    await tester.pump();
    await tester.tapAt(const Offset(80, 120));
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tapAt(const Offset(80, 120));
    await tester.pump();
    expect(player.value.fullScreen, isTrue);
    expect(player.state, FijkState.started);
    expect(calls, isNot(contains('pause')));
    expect(calls, isNot(contains('start')));
    // Buffer updates used to leave an uncancellable one-second callback that
    // wrote to the closed notification stream after leaving the player.
    // Event channels have no response payload; advance the fake clock instead
    // of awaiting a platform response inside the widget test's FakeAsync zone.
    messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec()
            .encodeSuccessEnvelope({'event': 'freeze', 'value': true}),
        null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(notifications.handler.updates, 1);
    messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec()
            .encodeSuccessEnvelope({'event': 'freeze', 'value': false}),
        null);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1100));
    expect(tester.takeException(), isNull);
    expect(notifications.handler.updates, 1);
    await tester.runAsync(() => player.release());
    Get.reset();
    messenger.setMockMethodCallHandler(root, null);
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMethodCallHandler(native, null);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
