import 'dart:async';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/components/fijkplayer/default_panel.dart';
import 'package:xlist/helper/playback_gestures.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/player_notification_service.dart';

class Notifications extends PlayerNotificationService {
  final handler = PlayerNotificationHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

void main() {
  test('settings round trip, corrupt values, region boundaries and levels', () {
    final config = const PlaybackGestures().copyWith(
        left: PlaybackGestureAction.volume,
        right: PlaybackGestureAction.none,
        reverse: true,
        sensitivity: 1.5);
    final saved = PlaybackGestures.decode(config.encode());
    expect(saved.left, PlaybackGestureAction.volume);
    expect(saved.reverse, true);
    expect(saved.sensitivity, 1.5);
    expect(saved.actionAt(150, 900), PlaybackGestureAction.volume);
    expect(saved.actionAt(450, 900), PlaybackGestureAction.playlist);
    expect(saved.actionAt(800, 900), PlaybackGestureAction.none);
    expect(saved.copyWith(enabled: false).actionAt(50, 900),
        PlaybackGestureAction.none);
    expect(PlaybackGestures.decode('broken').center,
        PlaybackGestureAction.playlist);
    final invalid = PlaybackGestures.decode(
        '{"left":"bad","sensitivity":99,"enabled":"true"}');
    expect(invalid.left, PlaybackGestureAction.brightness);
    expect(invalid.sensitivity, 2);
    expect(invalid.enabled, true);
    expect(saved.level(.5, -10000, 360), 1);
    expect(saved.level(.5, 10000, 360), 0);
  });

  test('short swipes do not switch; direction and sensitivity are configurable',
      () {
    const config = PlaybackGestures();
    expect(config.switchDirection(-20, 360), 0);
    expect(config.switchDirection(-100, 360), 1);
    expect(config.switchDirection(100, 360), -1);
    expect(config.copyWith(reverse: true).switchDirection(-100, 360), -1);
    expect(config.copyWith(sensitivity: .5).switchDirection(-70, 360), 0);
    expect(config.copyWith(sensitivity: 2).switchDirection(-70, 360), 1);
  });

  testWidgets(
      'center release switches once; cancel and delayed level reads are safe',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const root = MethodChannel('befovy.com/fijk');
    const native = MethodChannel('befovy.com/fijkplayer/84');
    const events = MethodChannel('befovy.com/fijkplayer/event/84');
    final levels = <MethodCall>[];
    final delayed = Completer<double>();
    final directions = <int>[];
    messenger.setMockMethodCallHandler(root, (call) async {
      if (call.method == 'createPlayer') return 84;
      if (call.method == 'brightness') return delayed.future;
      if (call.method == 'systemVolume') return .5;
      if (call.method == 'setBrightness' || call.method == 'volumeSet')
        levels.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(native, (_) async => null);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    Get.testMode = true;
    Get.put(DeviceInfoService());
    Get.put<PlayerNotificationService>(Notifications());
    final player = FijkPlayer();
    await tester.runAsync(() => player.id);
    for (final event in [
      {'event': 'prepared', 'duration': 26000},
      {
        'event': 'state_change',
        'old': FijkState.idle.index,
        'new': FijkState.started.index
      }
    ]) {
      messenger.handlePlatformMessage(events.name,
          const StandardMethodCodec().encodeSuccessEnvelope(event), null);
    }
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (context, __) => GetMaterialApp(
                home: Scaffold(
                    body: Stack(children: [
              FijkDefaultPanel(
                  player: player,
                  buildContext: context,
                  viewSize: const Size(800, 600),
                  texturePos: const Rect.fromLTWH(0, 0, 800, 600),
                  playerTitle: 'test',
                  subtitles: const [],
                  subtitleNameList: const [],
                  audioTracks: const [],
                  timedTextTracks: const [],
                  onSwitchVideo: (direction) async {
                    directions.add(direction);
                    return true;
                  })
            ])))));
    await tester.pump();
    var finger = await tester.startGesture(const Offset(400, 300));
    await finger.moveBy(const Offset(0, -130));
    await tester.pump();
    expect(directions, isEmpty, reason: 'switch only on release');
    await finger.up();
    await tester.pump();
    expect(directions, [1]);
    finger = await tester.startGesture(const Offset(400, 300));
    await finger.moveBy(const Offset(0, 140));
    await finger.cancel();
    await tester.pump();
    expect(directions, [1]);
    finger = await tester.startGesture(const Offset(400, 180));
    await finger.moveBy(const Offset(0, 150));
    await finger.up();
    await tester.pump();
    expect(directions, [1, -1]);
    finger = await tester.startGesture(const Offset(700, 280));
    await finger.moveBy(const Offset(0, -140));
    await tester.pump();
    await finger.up();
    await tester.pump();
    expect(levels.any((c) => c.method == 'volumeSet'), true);
    finger = await tester.startGesture(const Offset(120, 280));
    await finger.moveBy(const Offset(0, -140));
    await tester.pump();
    await finger.up();
    await tester.pump();
    delayed.complete(.5);
    await tester.pump();
    expect(levels.any((c) => c.method == 'setBrightness'), false,
        reason: 'late platform response must not apply an ended drag');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => player.release());
    Get.reset();
    messenger.setMockMethodCallHandler(root, null);
    messenger.setMockMethodCallHandler(native, null);
    messenger.setMockMethodCallHandler(events, null);
  });
}
