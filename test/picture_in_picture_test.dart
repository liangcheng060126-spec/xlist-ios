import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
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
      'iOS handoff waits for didStart and uses logical rect plus source generation',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var generation = 7;
    final returned = <List<Object>>[];
    final pip = PictureInPictureSession(
        play: () async {
          plays++;
        },
        pause: () async {
          pauses++;
        },
        generation: () => generation,
        restore: (ms, playing, reason) async {
          returned.add([ms, playing, reason]);
        });
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      final entering = pip.enter(
          source: const Rect.fromLTWH(10, 20, 300, 180),
          pixelRatio: 3,
          url: 'https://media.example/signed?token=private',
          headers: {'Authorization': 'private'},
          positionMs: 1234,
          playing: true);
      expect(pip.keepPlaying, true);
      expect(pip.nativeOwnsPlayback, true);
      await tester.pump();
      await entering;
      expect(pauses, 1);
      expect(pip.presenting.value, false);
      final args =
          calls.singleWhere((call) => call.method == 'enter').arguments as Map;
      expect(args['rect'], [10.0, 20.0, 310.0, 200.0]);
      expect(args['sourceGeneration'], 7);
      expect(args['positionMs'], 1234);
      await event(
          tester, pip, 'state', {'sourceGeneration': 6, 'active': true});
      expect(pip.presenting.value, false);
      await event(
          tester, pip, 'state', {'sourceGeneration': 7, 'active': true});
      expect(pip.presenting.value, true);
      await event(tester, pip, 'restore',
          {'sourceGeneration': 7, 'positionMs': 9999, 'playing': true});
      expect(returned, [
        [9999, true, 'restore']
      ]);
      expect(pip.keepPlaying, false);
      generation = 8;
      await event(
          tester, pip, 'closed', {'sourceGeneration': 7, 'positionMs': 11111});
      expect(returned, hasLength(1));
    } finally {
      await pip.dispose();
      debugDefaultTargetPlatformOverride = null;
      await RuntimeDiagnostics.instance.clear();
    }
  });
  testWidgets('iOS closed waits for restoration callback and keeps Fijk paused',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final gate = Completer<void>();
    final returned = <List<Object>>[];
    final pip = PictureInPictureSession(
        play: () async {},
        pause: () async {},
        generation: () => 3,
        restore: (ms, playing, reason) async {
          returned.add([ms, playing, reason]);
          await gate.future;
        });
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      final entering =
          pip.enter(url: 'file:///sandbox/movie.mp4', playing: true);
      await tester.pump();
      await entering;
      await event(tester, pip, 'closed',
          {'sourceGeneration': 3, 'positionMs': 4321, 'playing': true});
      expect(returned, [
        [4321, false, 'closed']
      ]);
      expect(pip.keepPlaying, true);
      gate.complete();
      await tester.pump();
      expect(pip.keepPlaying, false);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await pip.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });
  testWidgets(
      'iOS native error recovers original playback once and ignores duplicate callbacks',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final returned = <List<Object>>[];
    final pip = PictureInPictureSession(
        play: () async {},
        pause: () async {},
        generation: () => 2,
        restore: (ms, playing, reason) async {
          returned.add([ms, playing, reason]);
        });
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      final entering = pip.enter(
          url: 'https://media.example/video', positionMs: 7654, playing: true);
      await tester.pump();
      await entering;
      await event(tester, pip, 'error', {
        'sourceGeneration': 2,
        'reason': 'AUTH_HLS_UNSUPPORTED',
        'positionMs': 0,
        'playing': false
      });
      await event(tester, pip, 'error',
          {'sourceGeneration': 2, 'reason': 'AUTH_HLS_UNSUPPORTED'});
      expect(returned, [
        [7654, true, 'AUTH_HLS_UNSUPPORTED']
      ]);
      expect(pip.keepPlaying, false);
    } finally {
      await pip.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });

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
  testWidgets('restore failure is caught, unlocks handoff and reports once',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final notices = <String>[];
    final pip = PictureInPictureSession(
        play: () async {},
        pause: () async {},
        generation: () => 4,
        restore: (_, __, ___) async {
          throw StateError('restore failed');
        },
        failureNotice: notices.add);
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      final entering = pip.enter(url: 'file:///sandbox/movie.mp4');
      await tester.pump();
      await entering;
      await event(
          tester, pip, 'error', {'sourceGeneration': 4, 'reason': 'TIMEOUT'});
      await event(
          tester, pip, 'error', {'sourceGeneration': 4, 'reason': 'TIMEOUT'});
      expect(pip.nativeOwnsPlayback, false);
      expect(notices, ['PIP_RESTORE_FAILED']);
      expect(pip.failureReported, true);
      expect(tester.takeException(), isNull);
    } finally {
      await pip.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
