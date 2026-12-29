import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:xlist/helper/fijk_helper.dart';
import 'package:xlist/services/diagnostic_log.dart';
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
  // File writes need a real async zone even when the first session is a widget test.
  setUpAll(() => DiagnosticLog.instance.flush());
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

  test('container hints normalize suffixes without exporting names or queries',
      () {
    const cases = [
      ['https://cdn.example/download?name=movie.mp4', 'clip.mp4', 'mp4'],
      ['https://cdn.example/download', 'clip.mkv', 'mkv'],
      ['https://cdn.example/movie.MOV?token=private', 'clip.mkv', 'mov'],
      ['https://cdn.example/movie.m4v', null, 'm4v'],
      ['https://cdn.example/movie.m3u8', null, 'm3u8'],
      ['https://cdn.example/movie.flv', null, 'flv'],
      ['https://cdn.example/movie.avi', null, 'avi'],
      ['https://cdn.example/movie.webm', null, 'webm'],
      ['https://cdn.example/movie.ts', null, 'ts'],
      ['https://cdn.example/movie.secret-extension', 'clip.mp4', 'other'],
      ['https://cdn.example/folder.mp4/download', 'clip.mkv', 'mkv'],
      ['https://cdn.example/movie.', 'secret-movie.MP4', 'mp4'],
      ['https://cdn.example/download', 'secret-movie', 'unknown'],
      ['http://[invalid', 'secret-movie.mp4', 'mp4'],
      [null, null, 'unknown'],
      ['', '', 'unknown'],
    ];
    for (final row in cases) {
      expect(
          PictureInPictureSession.containerHintFor(
              url: row[0], fileName: row[1]),
          row[2]);
    }
  });

  test('display and clock failures have specific recovery notices', () {
    expect(PictureInPictureSession.reasonText('PIP_DISPLAY_TIMEOUT'),
        '小窗画面准备超时，已恢复应用内播放');
    expect(PictureInPictureSession.reasonText('PIP_DISPLAY_STALLED'),
        '小窗画面渲染异常，已恢复应用内播放');
    expect(PictureInPictureSession.reasonText('PIP_CLOCK_STALLED'),
        '小窗播放时钟异常，已恢复应用内播放');
  });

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
      expect(calls.where((call) => call.method == 'update'), isEmpty);
      expect(pip.presenting.value, false);
      final args =
          calls.singleWhere((call) => call.method == 'enter').arguments as Map;
      expect(args['rect'], [10.0, 20.0, 310.0, 200.0]);
      expect(args['remainingMs'], inInclusiveRange(1, 10000));
      expect(args['sourceGeneration'], 7);
      expect(args['positionMs'], 1234);
      expect(args['engine'], 'avPlayer');
      expect(args['containerHint'], 'unknown');
      expect(args['canFallbackToSample'], false);
      expect(args['allowFallback'], true);
      expect(args['attempt'], 1);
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
      await event(tester, pip, 'state',
          {'sourceGeneration': 7, 'active': true, 'attempt': 1});
      expect(pip.presenting.value, false);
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
  testWidgets('AVPlayer completion supports restore-only callers and reentry',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final returned = <List<Object>>[];
    var generation = 4;
    late PictureInPictureSession pip;
    pip = PictureInPictureSession(
        play: () async {},
        pause: () async {},
        generation: () => generation,
        restore: (position, playing, reason) async {
          expectSync(pip.busy, false);
          expectSync(pip.nativeOwnsPlayback, false);
          returned.add([position, playing, reason]);
        });
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      await pip.enter(
          source: const Rect.fromLTWH(0, 0, 300, 180),
          url: 'file:///movie.mp4',
          positionMs: 1234,
          playing: true);
      await event(
          tester, pip, 'state', {'sourceGeneration': 4, 'active': true});
      for (var i = 0; i < 2; i++) {
        await event(tester, pip, 'completed', {
          'sourceGeneration': 4,
          'positionMs': 30000,
          'playing': true,
          'diagnostics': {'checkpoint': 'end'},
        });
      }
      expect(returned, [
        [30000, false, 'completed']
      ]);
      expect(pip.keepPlaying, false);
      final ends = (RuntimeDiagnostics.instance.snapshot()['events'] as List)
          .where((row) => row['event'] == 'pip_end');
      expect(ends, hasLength(1));
      expect(ends.single['data']['engine'], 'avPlayer');
      expect(ends.single['data']['reason'], 'completed');
      generation++;
      await pip.enter(
          source: const Rect.fromLTWH(0, 0, 300, 180),
          url: 'file:///next.mp4',
          playing: false);
      expect(pip.busy, true);
      expect(calls.where((call) => call.method == 'enter'), hasLength(2));
      await event(tester, pip, 'completed', {'sourceGeneration': 4});
      expect(pip.busy, true);
      expect(returned, hasLength(1));
    } finally {
      await pip.dispose();
      debugDefaultTargetPlatformOverride = null;
      await RuntimeDiagnostics.instance.clear();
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
    final enter = pip.enter(
        source: const Rect.fromLTWH(10, 20, 300, 180),
        pixelRatio: 3,
        playerId: 9,
        hasFirstFrame: true,
        speed: 1.5);
    expect(pip.presenting.value, true);
    await tester.pump();
    await enter;
    expect((calls.last.arguments as Map)['rect'], [30, 60, 930, 600]);
    expect((calls.last.arguments as Map).keys, unorderedEquals(['id', 'rect']));
    expect(calls.first.arguments, isNull);
    expect(pip.busy, false);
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
  const signedUrl = 'https://private.example/hidden.mp4?sig=fake-signature';
  const localUri = 'xlist-local://external/hidden-id';
  const filename = 'private-recording.mkv';
  const credential = 'Bearer fake-credential';
  const subtitle = 'private-subtitle-line';
  const sensitive = 'Authorization: $credential Referer: $signedUrl '
      '$localUri /private/$filename $subtitle';

  void expectPrivate(String output) {
    for (final literal in [
      'Authorization',
      'fake-credential',
      'Referer',
      'private.example',
      'hidden.mp4',
      'fake-signature',
      'xlist-local://',
      'hidden-id',
      filename,
      subtitle,
    ]) {
      expect(output, isNot(contains(literal)));
    }
  }

  test('Fijk logs exclude options, sources, subtitles and native errors',
      () async {
    const root = MethodChannel('befovy.com/fijk');
    const native = MethodChannel('befovy.com/fijkplayer/903');
    const events = MethodChannel('befovy.com/fijkplayer/event/903');
    final levels = <int>[];
    final lines = <String>[];
    final sources = <String>[];
    messenger.setMockMethodCallHandler(root, (call) async {
      if (call.method == 'createPlayer') return 903;
      if (call.method == 'logLevel') levels.add(call.arguments['level'] as int);
      return null;
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'setDataSource') {
        sources.add(call.arguments['url'] as String);
        if (sources.last == localUri) {
          throw PlatformException(code: 'native', message: sensitive);
        }
      }
      return null;
    });
    try {
      await runZoned(() async {
        await FijkLog.setLevel(FijkLogLevel.All);
        final player = FijkPlayer();
        try {
          await FijkHelper.setFijkOption(player,
              hardwareDecode: false,
              headers: const {
                'Authorization': credential,
                'Referer': signedUrl
              });
          await player.setDataSource(signedUrl);
          await player.setDataSource('/private/$filename');
          await messenger.handlePlatformMessage(
              events.name,
              const StandardMethodCodec().encodeSuccessEnvelope(
                  {'event': 'timed_text', 'content': subtitle}),
              null);
          expect(player.value.timedText, subtitle);
          await player.setDataSource(localUri);
          expect(player.value.exception.code, isNot(FijkException.ok));
          FijkLog.e(sensitive, tag: localUri);
        } finally {
          await player.release();
          await FijkLog.setLevel(FijkLogLevel.Error);
        }
      },
          zoneSpecification: ZoneSpecification(
              print: (_, __, ___, message) => lines.add(message)));
      expect(sources, [signedUrl, '/private/$filename', localUri]);
      expect(levels, isNotEmpty);
      expect(
          levels, everyElement(greaterThanOrEqualTo(FijkLogLevel.Error.level)));
      expect(lines.join(), contains('playback failed'));
      expectPrivate(lines.join());
    } finally {
      for (final channel in [root, native, events]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    }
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
          Error.throwWithStackTrace(
              PlatformException(code: 'restore', message: sensitive),
              StackTrace.fromString(sensitive));
        },
        failureNotice: notices.add);
    try {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await pip.attach();
      await pip.update(ready: true, playing: true);
      final entering = pip.enter(url: 'file:///sandbox/movie.mp4');
      await tester.pump();
      await entering;
      final output = await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('pip-log-');
        try {
          await DiagnosticLog.instance.init(directory: directory);
          for (var i = 0; i < 2; i++) {
            await messenger.handlePlatformMessage(
                PictureInPictureSession.channel.name,
                const StandardMethodCodec()
                    .encodeMethodCall(MethodCall('error', {
                  'id': pip.id,
                  'sourceGeneration': 4,
                  'reason': 'TIMEOUT',
                })),
                null);
          }
          return await DiagnosticLog.instance.read();
        } finally {
          await directory.delete(recursive: true);
        }
      });
      final failure = const LineSplitter()
          .convert(output!)
          .map((line) => jsonDecode(line) as Map)
          .singleWhere((row) => row['event'] == 'video.pip_restore_error');
      expect(failure.keys, unorderedEquals(['time', 'event', 'failure']));
      expect(failure['failure'], 'platform_exception');
      expectPrivate(output);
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
