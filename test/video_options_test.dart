import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:xlist/helper/fijk_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'decoder settings finish before preparation and software mode resets video options',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const root = MethodChannel('befovy.com/fijk');
    const native = MethodChannel('befovy.com/fijkplayer/44');
    const events = MethodChannel('befovy.com/fijkplayer/event/44');
    final started = Completer<void>();
    final gate = Completer<void>();
    final values = <String, dynamic>{};
    var finished = false;
    messenger.setMockMethodCallHandler(
        root, (call) async => call.method == 'createPlayer' ? 44 : null);
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'setOption') {
        final args = Map<String, dynamic>.from(call.arguments);
        values[args['key']] = args['long'] ?? args['str'];
        if (!started.isCompleted) {
          started.complete();
          await gate.future;
        }
      }
      return null;
    });
    final player = FijkPlayer();
    try {
      final options = FijkHelper.setFijkOption(player,
              hardwareDecode: false,
              headers: {'User-Agent': 'test-agent', 'Authorization': 'token'})
          .then((_) => finished = true);
      await started.future.timeout(const Duration(seconds: 5));
      expect(finished, isFalse);
      expect(values.length, 1);
      gate.complete();
      await options;
      expect(values['mediacodec'], 0);
      expect(values['mediacodec-hevc'], 0);
      expect(values['vn'], 0);
      expect(values['user_agent'], 'test-agent');
      expect(values['headers'], contains('Authorization: token\r\n'));
    } finally {
      await player.release();
      messenger.setMockMethodCallHandler(root, null);
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(events, null);
    }
  });
}
