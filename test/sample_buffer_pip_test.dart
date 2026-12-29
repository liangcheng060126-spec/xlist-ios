import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/picture_in_picture.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late PictureInPictureSession pip;
  final entries = <Map>[];
  final restores = <List<Object>>[];
  final sampleEnds = <List<Object>>[];
  final notices = <String>[];
  final controls = <String>[];
  late int generation;
  late bool sampleAvailable;
  late Future<Object> Function(Map) respond;

  setUp(() {
    generation = 7;
    sampleAvailable = true;
    entries.clear();
    restores.clear();
    sampleEnds.clear();
    notices.clear();
    controls.clear();
    respond = (args) async => args['engine'] as String;
    messenger.setMockMethodCallHandler(PictureInPictureSession.channel,
        (call) async {
      if (call.method == 'supported') {
        return {'supported': true, 'sampleBuffer': sampleAvailable};
      }
      if (call.method == 'enter') {
        final args = call.arguments as Map;
        entries.add(args);
        return respond(args);
      }
      return null;
    });
    pip = PictureInPictureSession(
      play: () async => controls.add('play'),
      pause: () async => controls.add('pause'),
      generation: () => generation,
      currentPositionMs: () => 7123,
      isPlaying: () => true,
      restore: (ms, playing, reason) async =>
          restores.add([ms, playing, reason]),
      sampleEnded: (ms, playing, reason) async {
        if (reason == 'completed') expectSync(pip.busy, false);
        sampleEnds.add([ms, playing, reason]);
      },
      failureNotice: notices.add,
    );
  });

  void testPip(String name, WidgetTesterCallback body) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await body(tester);
      } finally {
        await pip.dispose();
        await RuntimeDiagnostics.instance.clear();
        messenger.setMockMethodCallHandler(
            PictureInPictureSession.channel, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  Future<void> prepare(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await pip.attach();
    await pip.update(ready: true, playing: true);
  }

  Future<void> enter({bool playing = true, bool hasFirstFrame = true}) =>
      pip.enter(
          source: const Rect.fromLTWH(0, 0, 320, 180),
          playerId: 42,
          hasFirstFrame: hasFirstFrame,
          durationMs: 120000,
          positionMs: 5000,
          playing: playing,
          speed: 1.5,
          url: 'https://media.example/mount/movie.mp4',
          headers: const {'Authorization': 'test'});

  Future<void> event(WidgetTester tester, String name,
      {Map? request, Map<String, Object> overrides = const {}}) async {
    final args = request ?? entries.last;
    await messenger.handlePlatformMessage(
        PictureInPictureSession.channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(name, {
          for (final key in ['id', 'sourceGeneration', 'engine', 'attempt'])
            key: args[key],
          'active': true,
          'positionMs': 9400,
          'playing': true,
          ...overrides,
        })),
        null);
    await tester.pump();
  }

  List<Map> results(RuntimeEvent event) =>
      (RuntimeDiagnostics.instance.snapshot()['events'] as List)
          .where((row) => row['event'] == event.name)
          .map((row) => row['data'] as Map)
          .toList();

  testPip('valid bounds submit the snapshot request before a frame',
      (tester) async {
    await prepare(tester);
    final entering = enter(playing: false, hasFirstFrame: false);
    await tester.idle();
    expect(entries.single['remainingMs'], inInclusiveRange(1, 10000));
    expect(entries.single['rect'], [0.0, 0.0, 320.0, 180.0]);
    await entering;
    expect(controls, isEmpty);
  });

  testPip('missing bounds are measured again after a single frame',
      (tester) async {
    await prepare(tester);
    var measures = 0;
    final entering = pip.enter(
      resolveSource: () =>
          ++measures == 1 ? Rect.zero : const Rect.fromLTWH(3, 8, 40, 70),
      playerId: 42,
      url: 'file:///private/movie.mp4',
    );
    await tester.idle();
    expect(entries, isEmpty);
    await tester.pump();
    await entering;
    expect(measures, 2);
    expect(entries.single['rect'], [3.0, 8.0, 43.0, 78.0]);
  });

  testPip('layout timeout does not pause the AVPlayer handoff', (tester) async {
    sampleAvailable = false;
    await prepare(tester);
    final failure = expectLater(
        pip.enter(resolveSource: () => Rect.zero, playing: true),
        throwsA(isA<PlatformException>()));
    await tester.pump(const Duration(milliseconds: 81));
    await failure;
    expect(entries, isEmpty);
    expect(controls, isEmpty);
    expect(restores, isEmpty);
    expect(results(RuntimeEvent.pip_failed).single['phase'], 'layout');
    expect(pip.busy, isFalse);
  });

  testPip(
      'startup and AV fallback share a single deadline and discard late success',
      (tester) async {
    await prepare(tester);
    final sample = Completer<Object>();
    final av = Completer<Object>();
    respond =
        (args) => args['engine'] == 'sampleBuffer' ? sample.future : av.future;
    final failure = expectLater(enter(), throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(seconds: 6));
    sample.completeError(PlatformException(code: 'PIP_USE_AVPLAYER', details: {
      'reason': 'renderer_failed',
      'headers': {'Authorization': 'Bearer private'},
    }));
    await tester.pump();
    expect(entries, hasLength(2));
    expect(entries.last['remainingMs'] as int,
        lessThanOrEqualTo(entries.first['remainingMs'] as int));
    await tester.pump(const Duration(seconds: 4));
    await failure;
    av.complete('avPlayer');
    await tester.pump();
    expect(pip.busy, false);
    expect(notices, ['TIMEOUT']);
    expect(restores, [
      [7123, true, 'TIMEOUT']
    ]);
    expect(results(RuntimeEvent.pip_started), isEmpty);
    final details = results(RuntimeEvent.pip_failed).single;
    expect(details['fallbackReason'], 'renderer_failed');
    expect(details['reason'], 'timeout');
    expect(details['engine'], 'avPlayer');
    expect(details.containsKey('headers'), isFalse);
  });

  testPip('automatic didStart wins over the timeout and a late reply',
      (tester) async {
    await prepare(tester);
    final gate = Completer<Object>();
    respond = (_) => gate.future;
    final entering = enter();
    await tester.idle();
    await event(tester, 'state', overrides: {
      'diagnostics': {'appState': 'background', 'framePath': 'direct'},
    });
    await tester.pump(const Duration(seconds: 11));
    await entering;
    expect(pip.presenting.value, true);
    gate.complete('sampleBuffer');
    await tester.pump();
    expect(results(RuntimeEvent.pip_failed), isEmpty);
    expect(results(RuntimeEvent.pip_started).single['appState'], 'background');
    await event(tester, 'restore');
    expect(notices, isEmpty);
  });

  testPip('native result and didStart record one sanitized event',
      (tester) async {
    await prepare(tester);
    respond = (_) async => {
          'engine': 'sampleBuffer',
          'diagnostics': {
            'engine': 'avPlayer',
            'phase': 'active',
            'framePath': 'ciFallback',
            'appState': 'inactive',
            'elapsed': 'secret',
            'id': pip.id,
            'sourceGeneration': generation,
            'playerId': 42,
            'attempt': 1,
            'url': 'https://10.55.2.1/private.mp4',
            'headers': {'Authorization': 'secret'},
            'NSError': {'userInfo': 'private'},
          },
        };
    await enter();
    await event(tester, 'state');
    final started = results(RuntimeEvent.pip_started).single;
    expect(
        started.keys,
        unorderedEquals(
            ['engine', 'phase', 'reason', 'framePath', 'appState', 'elapsed']));
    expect(started['engine'], 'sampleBuffer');
    expect(started['framePath'], 'ciFallback');
    expect(started['appState'], 'inactive');
    expect(started['reason'], 'started');
    expect(started['elapsed'], isNot('secret'));
    await event(tester, 'error', overrides: {
      'reason': 'PIP_SOURCE_STALLED',
      'diagnostics': {
        'framePath': 'secret.mp4',
        'appState': 'background',
        'phase': 'active'
      },
    });
    final failed = results(RuntimeEvent.pip_failed).single;
    expect(failed['reason'], 'source_stalled');
    expect(failed['appState'], 'background');
    expect(failed.containsKey('framePath'), isFalse);
  });

  for (final scenario in [
    'compatible',
    'incompatible',
    'changed',
    'interrupted'
  ]) {
    testPip(
        'repeated sample renderer failures route the next click only for a compatible source: $scenario',
        (tester) async {
      await prepare(tester);
      for (var i = 0; i < 2; ++i) {
        await enter();
        expect(entries.last['engine'], 'sampleBuffer');
        await event(tester, 'error', overrides: {
          'reason': 'PIP_RENDER_FAILED',
          'canFallback': scenario != 'incompatible',
        });
        if (i == 0 && scenario == 'interrupted') {
          await enter();
          await event(tester, 'restore');
        }
      }
      if (scenario == 'changed') generation++;
      await enter();
      expect(entries.last['engine'],
          scenario == 'compatible' ? 'avPlayer' : 'sampleBuffer');
      expect(controls, scenario == 'compatible' ? ['pause'] : isEmpty);
      await event(tester, 'restore');
      await enter();
      expect(entries.last['engine'], 'sampleBuffer');
    });
  }

  testPip('audio activation failure is distinct and never retries AVPlayer',
      (tester) async {
    await prepare(tester);
    respond =
        (_) async => throw PlatformException(code: 'AUDIO_SESSION', details: {
              'phase': 'audio_session',
              'reason': 'secret',
              'appState': 'active',
            });
    await expectLater(enter(), throwsA(isA<PlatformException>()));
    expect(entries, hasLength(1));
    expect(controls, isEmpty);
    final failed = results(RuntimeEvent.pip_failed).single;
    expect(failed['reason'], 'audio_session');
    expect(failed['phase'], 'audio_session');
  });

  testPip('sample playback keeps Fijk live before and after didStart',
      (tester) async {
    await prepare(tester);
    final gate = Completer<Object>();
    respond = (_) => gate.future;
    final entering = enter();
    await enter();
    expect(pip.keepPlaying, true);
    expect(pip.busy, true);
    expect(pip.nativeOwnsPlayback, false);
    await tester.pump();
    final request = entries.single;
    expect(request['engine'], 'sampleBuffer');
    expect(request['speed'], 1.5);
    expect(request['headers'], {'Authorization': 'test'});
    await event(tester, 'state', overrides: {'id': 'stale'});
    await event(tester, 'state', overrides: {'sourceGeneration': 6});
    expect(pip.presenting.value, false);
    await event(tester, 'state');
    gate.complete('sampleBuffer');
    await entering;
    await enter();
    expect(entries, hasLength(1));
    expect(pip.presenting.value, true);
    expect(pip.nativeOwnsPlayback, false);
    await event(tester, 'restore');
    await event(tester, 'closed');
    await event(tester, 'state');
    expect(pip.busy, false);
    expect(pip.presenting.value, false);
    expect(controls, isEmpty);
    expect(restores, isEmpty);
    expect(sampleEnds, [
      [9400, true, 'restore']
    ]);
  });

  testPip('paused snapshot and late reply cannot resurrect a closed PiP',
      (tester) async {
    await prepare(tester);
    final gate = Completer<Object>();
    respond = (_) => gate.future;
    final entering = enter(playing: false, hasFirstFrame: false);
    await tester.pump();
    expect(entries.single['playing'], false);
    expect(entries.single['engine'], 'sampleBuffer');
    expect(entries.single['hasFirstFrame'], false);
    expect(controls, isEmpty);
    await event(tester, 'closed');
    gate.complete('sampleBuffer');
    await entering;
    expect(controls, ['pause']);
    expect(sampleEnds, [
      [9400, false, 'closed']
    ]);
    expect(pip.keepPlaying, false);
    expect(restores, isEmpty);
    expect(notices, isEmpty);
  });

  testPip('mounted formats share the existing player and preserve signed URLs',
      (tester) async {
    await prepare(tester);
    for (final suffix in ['mkv', 'avi', 'flv', 'webm', 'ts', 'm3u8']) {
      final url = 'https://media.example/mount/clip.$suffix?sig=a%2Fb';
      final entering = pip.enter(
          source: const Rect.fromLTWH(0, 0, 320, 180),
          playerId: 42,
          hasFirstFrame: true,
          playing: true,
          url: url,
          headers: const {'Authorization': 'test'});
      await tester.pump();
      await entering;
      expect(entries.last['url'], url);
      expect(entries.last['headers'], {'Authorization': 'test'});
      expect(entries.last['engine'], 'sampleBuffer');
      expect(entries.last['playerId'], 42);
      await event(tester, 'restore');
    }
    expect(controls, isEmpty);
    expect(restores, isEmpty);
  });

  testPip('only one AVPlayer fallback, with a fresh position and attempt',
      (tester) async {
    await prepare(tester);
    respond = (args) async {
      if (args['engine'] == 'sampleBuffer') {
        expectSync(controls, isEmpty);
        throw PlatformException(code: 'PIP_USE_AVPLAYER');
      }
      expectSync(controls, ['pause']);
      return 'avPlayer';
    };
    final entering = enter();
    await tester.pump();
    await entering;
    expect(entries.map((args) => args['engine']), ['sampleBuffer', 'avPlayer']);
    expect(entries.last['positionMs'], 7123);
    expect(entries.last['attempt'], isNot(entries.first['attempt']));
    await event(tester, 'error', request: entries.first);
    await event(tester, 'closed',
        overrides: {'attempt': entries.first['attempt']});
    expect(pip.nativeOwnsPlayback, true);
    expect(restores, isEmpty);
    await event(tester, 'state');
    await event(tester, 'restore');
    expect(restores, [
      [9400, true, 'restore']
    ]);
    expect(notices, isEmpty);
    expect(pip.busy, false);
  });

  testPip('both startup attempts fail and recover once before didStart',
      (tester) async {
    await prepare(tester);
    respond = (args) async {
      throw PlatformException(
          code: args['engine'] == 'sampleBuffer'
              ? 'PIP_USE_AVPLAYER'
              : 'DECODE_FAILED');
    };
    final failure = expectLater(enter(), throwsA(isA<PlatformException>()));
    await tester.pump();
    await failure;
    await event(tester, 'error', overrides: {'reason': 'DECODE_FAILED'});
    await event(tester, 'state');
    expect(entries, hasLength(2));
    expect(controls, ['pause']);
    expect(restores, [
      [7123, true, 'DECODE_FAILED']
    ]);
    expect(notices, ['DECODE_FAILED']);
    expect(pip.failureReported, true);
    expect(pip.keepPlaying, false);
  });

  testPip('sample-only startup failure leaves current playback untouched',
      (tester) async {
    await prepare(tester);
    respond = (_) async => throw PlatformException(code: 'TIMEOUT');
    final failure = expectLater(enter(), throwsA(isA<PlatformException>()));
    await tester.pump();
    await failure;
    expect(entries, hasLength(1));
    expect(controls, isEmpty);
    expect(restores, isEmpty);
    expect(sampleEnds, isEmpty);
    expect(notices, ['TIMEOUT']);
  });

  testPip('natural completion releases the handoff before playlist handling',
      (tester) async {
    await prepare(tester);
    final entering = enter();
    await tester.pump();
    await entering;
    await event(tester, 'state');
    await event(tester, 'completed', overrides: {'sourceGeneration': 6});
    await event(tester, 'completed', overrides: {'attempt': 0});
    expect(pip.busy, true);
    expect(sampleEnds, isEmpty);
    await event(tester, 'completed');
    await event(tester, 'completed');
    await event(tester, 'closed');
    expect(sampleEnds, [
      [9400, false, 'completed']
    ]);
    expect(controls, isEmpty);
    expect(notices, isEmpty);
    expect(pip.failureReported, false);
    expect(pip.keepPlaying, false);
  });

  for (final reason in [
    'PIP_RENDER_FAILED',
    'PIP_FRAME_TIMEOUT',
    'PIP_DECODE_FAILED',
    'PIP_SOURCE_STALLED',
    'PIP_RENDERER_STALLED',
    'PIP_CONVERSION_FAILED',
    'PIP_SUBSCRIPTION_LOST',
  ]) {
    testPip('$reason reports the live position and intent once',
        (tester) async {
      await prepare(tester);
      final entering = enter();
      await tester.pump();
      await entering;
      await event(tester, 'state');
      await event(tester, 'error', overrides: {'reason': reason});
      await event(tester, 'error', overrides: {'reason': reason});
      expect(sampleEnds, [
        [9400, true, reason]
      ]);
      expect(notices, [reason]);
      expect(controls, isEmpty);
      expect(entries, hasLength(1));
    });
  }

  testPip('an older attempt or changed source cannot close the new PiP',
      (tester) async {
    await prepare(tester);
    var entering = enter();
    await tester.pump();
    await entering;
    await event(tester, 'restore');
    entering = enter();
    await tester.pump();
    await entering;
    await event(tester, 'state');
    await event(tester, 'closed', request: entries.first);
    generation++;
    await event(tester, 'closed');
    expect(pip.presenting.value, true);
    expect(controls, isEmpty);
    await pip.dispose();
    expect(pip.keepPlaying, false);
  });

  testPip('iOS 12 to 14 negotiate AVPlayer before entering', (tester) async {
    sampleAvailable = false;
    await prepare(tester);
    final entering = enter();
    await tester.pump(Duration.zero);
    await entering;
    expect(entries.single['engine'], 'avPlayer');
    expect(controls, ['pause']);
    expect(pip.nativeOwnsPlayback, true);
    await event(tester, 'closed');
    expect(restores, [
      [9400, false, 'closed']
    ]);
  });
}
