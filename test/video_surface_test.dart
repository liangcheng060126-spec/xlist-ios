import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fijkplayer/fijkplayer.dart';

void main() {
  testWidgets('the first video renders texture ID zero and keeps it on updates',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const root = MethodChannel('befovy.com/fijk');
    const playerChannel = MethodChannel('befovy.com/fijkplayer/7');
    const eventChannel = MethodChannel('befovy.com/fijkplayer/event/7');
    var setups = 0;
    messenger.setMockMethodCallHandler(
        root, (call) async => call.method == 'createPlayer' ? 7 : null);
    messenger.setMockMethodCallHandler(eventChannel, (call) async => null);
    messenger.setMockMethodCallHandler(playerChannel, (call) async {
      if (call.method == 'setupSurface') {
        setups++;
        return 0;
      }
      return null;
    });
    final player = FijkPlayer();
    await tester.runAsync(() => player.id);
    Future<void> event(Map<String, dynamic> value) async {
      final completer = Completer<void>();
      messenger.handlePlatformMessage(
          eventChannel.name,
          const StandardMethodCodec().encodeSuccessEnvelope(value),
          (_) => completer.complete());
      await completer.future;
    }

    await event({'event': 'size_changed', 'width': 640, 'height': 360});
    await event({'event': 'prepared', 'duration': 26000});
    await tester.pumpWidget(MaterialApp(
        home: SizedBox(
            width: 640,
            height: 360,
            child: FijkView(
                player: player,
                panelBuilder: (_, __, ___, ____, _____) => const SizedBox()))));
    await tester.pump();
    await tester.pump();
    expect(find.byType(Texture), findsOneWidget);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 0);
    await event({'event': 'rotate', 'degree': 90});
    await event({'event': 'rendering_start', 'type': 'video'});
    await tester.pump();
    expect(find.byType(Texture), findsOneWidget);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 0);
    expect(setups, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => player.release());
    messenger.setMockMethodCallHandler(root, null);
    messenger.setMockMethodCallHandler(playerChannel, null);
    messenger.setMockMethodCallHandler(eventChannel, null);
  });
}
