import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/picture_in_picture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var available = true, accepted = true, plays = 0, pauses = 0;
  PictureInPictureSession session() => PictureInPictureSession(play: () async {
        plays++;
      }, pause: () async {
        pauses++;
      });
  setUp(() {
    calls.clear();
    available = true;
    accepted = true;
    plays = 0;
    pauses = 0;
    messenger.setMockMethodCallHandler(PictureInPictureSession.channel,
        (call) async {
      calls.add(call);
      if (call.method == 'supported') return available;
      if (call.method == 'enter') return accepted;
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(
      PictureInPictureSession.channel, null));
  Future<void> event(
      WidgetTester tester, PictureInPictureSession current, String name,
      [Map<String, dynamic> data = const {}]) async {
    messenger.handlePlatformMessage(
        PictureInPictureSession.channel.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall(name, {'id': current.id, ...data})),
        null);
    await tester.pump();
  }

  testWidgets(
      'enters after a frame, uses video ratio and keeps playback through PiP',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final pip = session();
    await pip.attach();
    await pip.update(ready: true, playing: true, size: const Size(1920, 1080));
    await pip.update(ready: true, playing: true, size: const Size(1920, 1080));
    expect(calls.where((c) => c.method == 'update').length, 1);
    final enter =
        pip.enter(source: const Rect.fromLTWH(10, 20, 300, 180), pixelRatio: 3);
    expect(pip.presenting.value, true);
    await tester.pump();
    await enter;
    expect((calls.last.arguments as Map)['rect'], [30, 60, 930, 600]);
    expect(pip.keepPlaying, true);
    await event(tester, pip, 'state', {'active': true});
    await event(tester, pip, 'control', {'command': 'pause'});
    expect(pauses, 1);
    await event(tester, pip, 'control', {'command': 'play'});
    expect(plays, 1);
    await event(tester, pip, 'state', {'active': false});
    expect(pip.presenting.value, false);
    expect(pip.consumeReturn(), true);
    expect(pip.consumeReturn(), false);
    await pip.dispose();
    expect(calls.last.method, 'detach');
  });

  testWidgets(
      'closing the window pauses even when background playback is enabled',
      (tester) async {
    final pip = session();
    await pip.attach();
    await event(tester, pip, 'state', {'active': true});
    await event(tester, pip, 'closed');
    expect(pauses, 1);
    expect(pip.keepPlaying, false);
    expect(pip.consumeReturn(), true,
        reason: 'closing must not trigger normal auto-resume');
    await pip.dispose();
  });

  testWidgets('unsupported or unprepared players cannot enter', (tester) async {
    available = false;
    var pip = session();
    await pip.attach();
    expect(pip.supported.value, false);
    await expectLater(pip.enter(), throwsStateError);
    await pip.dispose();
    available = true;
    pip = session();
    await pip.attach();
    await expectLater(pip.enter(), throwsStateError);
    expect(calls.where((c) => c.method == 'enter'), isEmpty);
    await pip.dispose();
  });

  testWidgets('denied entry restores the page and does not alter playback',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    accepted = false;
    final pip = session();
    await pip.attach();
    await pip.update(ready: true, playing: true);
    final enter = expectLater(pip.enter(), throwsStateError);
    await tester.pump();
    await enter;
    expect(pip.presenting.value, false);
    expect(pip.keepPlaying, false);
    expect(plays + pauses, 0);
    await pip.dispose();
  });

  testWidgets(
      'old callbacks and old route disposal cannot control a new session',
      (tester) async {
    final old = session();
    await old.attach();
    final next = session();
    await next.attach();
    await old.dispose();
    expect(calls.where((c) => c.method == 'detach'), isEmpty);
    await event(tester, old, 'control', {'command': 'play'});
    expect(plays, 0);
    await event(tester, next, 'control', {'command': 'play'});
    expect(plays, 1);
    await next.dispose();
  });
}
