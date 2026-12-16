import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:xlist/helper/foreground_video_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('pause cancels a start waiting for foreground restoration', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const native = MethodChannel('befovy.com/fijkplayer/73');
    const events = MethodChannel('befovy.com/fijkplayer/event/73');
    const root = MethodChannel('befovy.com/fijk');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
        root, (call) async => call.method == 'createPlayer' ? 73 : null);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      return null;
    });
    var gate = Completer<bool>();
    var restores = 0;
    final player = ForegroundVideoPlayer(beforeStart: () {
      restores++;
      return gate.future;
    });
    var released = false;
    try {
      await player.id;
      final idleStart = player.start();
      await player.pause();
      gate.complete(true);
      await idleStart;
      expect(calls, isNot(contains('pause')));
      expect(calls, isNot(contains('start')));
      gate = Completer<bool>();
      await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'event': 'state_change',
            'old': FijkState.idle.index,
            'new': FijkState.prepared.index,
          }),
          (_) {});
      await Future<void>.delayed(Duration.zero);
      final starting = player.start();
      expect(player.start(), same(starting));
      await player.pause();
      gate.complete(true);
      await starting;
      expect(calls.where((method) => method == 'start'), isEmpty);
      gate = Completer<bool>();
      final replay = player.start();
      await player.pause();
      expect(player.start(), same(replay));
      gate.complete(true);
      await replay;
      expect(restores, 3);
      expect(calls.where((method) => method == 'start'), hasLength(1),
          reason: 'a later explicit play still works');

      gate = Completer<bool>();
      final leaving = player.start();
      await player.release();
      released = true;
      gate.complete(true);
      await leaving;
      expect(calls.where((method) => method == 'start'), hasLength(1));
    } finally {
      if (!released) await player.release();
      messenger.setMockMethodCallHandler(root, null);
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(events, null);
    }
  });
}
