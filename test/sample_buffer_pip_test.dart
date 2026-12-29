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
  late bool fijkPlaying, playRequested;
  late Future<void> Function() resumeFijk;
  late Future<Object> Function(Map) respond;

  setUp(() {
    generation = 7;
    sampleAvailable = true;
    fijkPlaying = true;
    playRequested = false;
    entries.clear();
    restores.clear();
    sampleEnds.clear();
    notices.clear();
    controls.clear();
    resumeFijk = () async {
      controls.add('play');
      playRequested = true;
      fijkPlaying = true;
    };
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
      play: () => resumeFijk(),
      pause: () async {
        controls.add('pause');
        playRequested = false;
        fijkPlaying = false;
      },
      generation: () => generation,
      currentPositionMs: () => 7123,
      isPlaying: () => fijkPlaying,
      restore: (ms, playing, reason) async {
        restores.add([ms, playing, reason]);
        fijkPlaying = playing;
      },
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
          url: 'https://media.example/mount/movie.mkv',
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

  const sampleRoute = {
    'initialEngine': 'sampleBuffer',
    'routeReason': 'non_native_container',
    'hasNativeHeaders': 'yes',
    'containerHint': 'mkv',
  };

  List<Map> results(RuntimeEvent event) =>
      (RuntimeDiagnostics.instance.snapshot()['events'] as List)
          .where((row) => row['event'] == event.name)
          .map((row) => row['data'] as Map)
          .toList();

  Future<void> enterSource(String? url,
          {Map<String, String> headers = const {},
          String? fileName,
          bool playing = true}) =>
      pip.enter(
          source: const Rect.fromLTWH(0, 0, 320, 180),
          playerId: 42,
          url: url,
          fileName: fileName,
          headers: headers,
          playing: playing,
          positionMs: 5000);

  for (final suffix in ['mp4', 'MOV', 'm4v', 'M3U8']) {
    testPip('native-first $suffix resumes Fijk before one sample fallback',
        (tester) async {
      await prepare(tester);
      final url = 'https://media.example/movie.$suffix?token=private';
      respond = (args) async {
        if (args['engine'] == 'avPlayer') {
          expectSync(controls, ['pause']);
          expectSync(args['canFallbackToSample'], true);
          expectSync(args['allowFallback'], true);
          throw PlatformException(code: 'PIP_USE_SAMPLEBUFFER', details: {
            'reason': 'decoder_failed',
            'url': url,
            'attempt': 77123,
          });
        }
        expectSync(controls, ['pause', 'play']);
        expectSync(args['canFallbackToSample'], false);
        expectSync(args['allowFallback'], false);
        return 'sampleBuffer';
      };
      final headers = suffix.toLowerCase() == 'm3u8'
          ? const <String, String>{}
          : const {
              'Authorization': 'private',
              'Referer': 'https://alist.example/private',
              'User-Agent': 'private-client'
            };
      await enterSource(url, headers: headers);
      expect(entries.first['containerHint'], suffix.toLowerCase());
      final started = results(RuntimeEvent.pip_started).single;
      expect(started['initialEngine'], 'avPlayer');
      expect(started['routeReason'],
          suffix.toLowerCase() == 'm3u8' ? 'native_hls' : 'native_mp4');
      expect(started['hasNativeHeaders'], headers.isEmpty ? 'no' : 'yes');
      expect(entries.map((a) => a['engine']), ['avPlayer', 'sampleBuffer']);
      expect(entries.last['attempt'], (entries.first['attempt'] as int) + 1);
      expect(results(RuntimeEvent.pip_started).single['fallbackReason'],
          'decoder_failed');
      expect(results(RuntimeEvent.pip_failed), isEmpty);
      expect(notices, isEmpty);
      expect(pip.failureReported, false);
      await event(tester, 'restore');
      controls.clear();
      respond = (args) async => args['engine'] as String;
      await enterSource(url, headers: headers);
      expect(entries.last['engine'], 'sampleBuffer');
      expect(
          results(RuntimeEvent.pip_started).last['routeReason'], 'av_rejected');
      expect(results(RuntimeEvent.pip_started).last['initialEngine'],
          'sampleBuffer');
      expect(controls, isEmpty);
      await event(tester, 'restore');
      await enterSource('$url&changed=1', headers: headers);
      expect(entries.last['engine'], 'avPlayer');
    });
  }

  for (final url in [
    null,
    '',
    'https://media.example/movie',
    'ftp://media.example/movie.mp4',
    'https://media.example/a.mp4/movie',
    'https://media.example/movie.mkv',
    'https://media.example/movie.flv',
    'https://media.example/movie.avi',
    'https://media.example/movie.webm'
  ]) {
    testPip('conservative route for $url', (tester) async {
      await prepare(tester);
      await enterSource(url);
      expect(entries.single['engine'], 'sampleBuffer');
      expect(entries.single['canFallbackToSample'], false);
      expect(controls, isEmpty);
    });
  }

  for (final scheme in ['http', 'https', 'file', 'xlist-local']) {
    testPip('compatible $scheme MP4 prefers native playback', (tester) async {
      await prepare(tester);
      await enterSource('$scheme:///movie.mp4');
      expect(entries.single['engine'], 'avPlayer');
      expect(controls, ['pause']);
    });
  }

  for (final header in ['Authorization', 'Referer', 'User-Agent']) {
    for (final ext in ['mp4', 'mov', 'm4v']) {
      testPip('AList $ext with $header prefers native playback',
          (tester) async {
        await prepare(tester);
        await enterSource('https://alist.example/mount/movie.$ext',
            headers: {header: 'private'});
        expect(entries.single['engine'], 'avPlayer');
        expect(entries.single['containerHint'], ext);
        final started = results(RuntimeEvent.pip_started).single;
        expect(started['routeReason'], 'native_mp4');
        expect(started['initialEngine'], 'avPlayer');
        expect(started['hasNativeHeaders'], 'yes');
        expect(started['containerHint'], ext);
        expect(controls, ['pause']);
      });
    }
  }

  for (final authenticated in [false, true]) {
    testPip('HLS routes by native headers: $authenticated', (tester) async {
      await prepare(tester);
      await enterSource('https://alist.example/movie.M3U8?token=private',
          headers: authenticated ? {'Authorization': 'private'} : const {});
      expect(entries.single['engine'],
          authenticated ? 'sampleBuffer' : 'avPlayer');
      final started = results(RuntimeEvent.pip_started).single;
      expect(started['routeReason'], authenticated ? 'auth_hls' : 'native_hls');
      expect(started['containerHint'], 'm3u8');
      expect(started['hasNativeHeaders'], authenticated ? 'yes' : 'no');
    });
  }

  for (final ext in ['mp4', 'mkv']) {
    testPip('extensionless CDN uses only the safe $ext filename hint',
        (tester) async {
      await prepare(tester);
      await enterSource('https://cdn.example/download?token=private',
          fileName: 'secret-movie.$ext', headers: {'Authorization': 'private'});
      expect(entries.single['containerHint'], ext);
      expect(
          entries.single['engine'], ext == 'mp4' ? 'avPlayer' : 'sampleBuffer');
      expect(entries.single.containsKey('fileName'), false);
      final started = results(RuntimeEvent.pip_started).single;
      expect(started['containerHint'], ext);
      expect(started['routeReason'],
          ext == 'mp4' ? 'native_mp4' : 'non_native_container');
      expect(entries.single.toString(), isNot(contains('secret-movie')));
      expect(RuntimeDiagnostics.instance.snapshot().toString(),
          isNot(contains('secret-movie')));
    });
  }

  testPip('fallback route stays fixed for all six diagnostic events',
      (tester) async {
    await prepare(tester);
    respond = (args) async {
      if (args['engine'] == 'avPlayer') {
        throw PlatformException(
            code: 'PIP_USE_SAMPLEBUFFER',
            details: {'reason': 'decoder_failed'});
      }
      return 'sampleBuffer';
    };
    await enterSource('https://alist.example/download',
        fileName: 'secret-movie.mp4', headers: {'Authorization': 'private'});
    for (final entry in const {
      'pip_display_ready': 'display_ready',
      'pip_health': 'healthy',
      'pip_recovery': 'clock_stalled',
    }.entries) {
      await event(tester, 'diagnostic', overrides: {
        'event': entry.key,
        'diagnostics': {
          'reason': entry.value,
          'initialEngine': 'sampleBuffer',
          'routeReason': 'non_native_container',
          'hasNativeHeaders': 'no',
          'containerHint': 'secret-movie.mp4',
          'framePath': 'nv12',
          'displayedBuffer': 'yes',
          'displayedLuma': 'nonBlack',
          'displayedFormat': '420v',
          'preventsCapture': 'no',
          'outputObscured': 'no',
          'pipRenderSize': 'medium',
        },
      });
    }
    await event(tester, 'restore', overrides: {
      'diagnostics': {'checkpoint': 'end'}
    });
    await enterSource('https://alist.example/download',
        fileName: 'secret-movie.mp4', headers: {'Authorization': 'private'});
    await event(tester, 'error', overrides: {'reason': 'PIP_RENDER_FAILED'});
    for (final type in [
      RuntimeEvent.pip_started,
      RuntimeEvent.pip_display_ready,
      RuntimeEvent.pip_health,
      RuntimeEvent.pip_recovery,
      RuntimeEvent.pip_end
    ]) {
      final data = results(type).first;
      expect(data['engine'], 'sampleBuffer');
      expect(data['initialEngine'], 'avPlayer');
      expect(data['routeReason'], 'native_mp4');
      expect(data['hasNativeHeaders'], 'yes');
      expect(data['containerHint'], 'mp4');
      expect(data['fallbackReason'], 'decoder_failed');
    }
    final failed = results(RuntimeEvent.pip_failed).single;
    expect(failed['initialEngine'], 'sampleBuffer');
    expect(failed['routeReason'], 'av_rejected');
    expect(failed['hasNativeHeaders'], 'yes');
    expect(failed['containerHint'], 'mp4');
    expect(RuntimeDiagnostics.instance.snapshot().toString(),
        isNot(contains('secret-movie')));
  });

  testPip('paused native fallback never starts Fijk audio', (tester) async {
    await prepare(tester);
    respond = (args) async {
      if (args['engine'] == 'avPlayer') {
        throw PlatformException(
            code: 'PIP_USE_SAMPLEBUFFER',
            details: {'reason': 'decoder_failed'});
      }
      return 'sampleBuffer';
    };
    await enterSource('file:///movie.mp4', playing: false);
    expect(controls, ['pause']);
    expect(entries.map((args) => args['allowFallback']), [true, false]);
    expect(entries.last['engine'], 'sampleBuffer');
    expect(entries.last['playing'], false);
    expect(fijkPlaying, false);
    expect(restores, isEmpty);
  });

  testPip('paused fallback failure releases ownership without starting Fijk',
      (tester) async {
    await prepare(tester);
    respond = (args) async => throw PlatformException(
        code: args['engine'] == 'avPlayer'
            ? 'PIP_USE_SAMPLEBUFFER'
            : 'PIP_START_FAILED');
    await expectLater(enterSource('file:///movie.mp4', playing: false),
        throwsA(isA<PlatformException>()));
    expect(entries.map((args) => args['engine']), ['avPlayer', 'sampleBuffer']);
    expect(entries.map((args) => args['allowFallback']), [true, false]);
    expect(controls, ['pause']);
    expect(fijkPlaying, false);
    expect(pip.busy, false);
    expect(restores, isEmpty);
    expect(sampleEnds, isEmpty);
  });

  for (final failure in ['throws', 'timeout', 'background']) {
    testPip('native fallback $failure restores Fijk without a sample request',
        (tester) async {
      await prepare(tester);
      final gate = Completer<void>();
      resumeFijk = () async {
        controls.add('play');
        playRequested = true;
        if (failure == 'throws') throw StateError('resume failed');
        if (failure == 'timeout') {
          await gate.future;
          if (playRequested) fijkPlaying = true;
        }
        // Like beforeStart() returning false, background completes silently.
      };
      respond = (_) async => throw PlatformException(
          code: 'PIP_USE_SAMPLEBUFFER', details: {'reason': 'decoder_failed'});
      final result = expectLater(
          enterSource('https://media.example/movie.mp4'),
          throwsA(failure == 'timeout'
              ? isA<TimeoutException>()
              : failure == 'throws'
                  ? isA<StateError>()
                  : isA<PlatformException>()));
      await tester.pump();
      if (failure == 'timeout') {
        await tester.pump(const Duration(seconds: 10));
      }
      await result;
      expect(entries, hasLength(1));
      expect(entries.single['engine'], 'avPlayer');
      expect(controls, ['pause', 'play', 'pause']);
      expect(playRequested, false);
      expect(restores, [
        [5000, true, failure == 'timeout' ? 'TIMEOUT' : 'PIP_START_FAILED']
      ]);
      expect(fijkPlaying, true);
      expect(sampleEnds, isEmpty);
      expect(pip.busy, false);
      expect(pip.failureReported, true);
      expect(notices, hasLength(1));
      expect(results(RuntimeEvent.pip_started), isEmpty);
      // A later user pause wins over the timed-out start's completion.
      fijkPlaying = false;
      gate.complete();
      await tester.pump();
      expect(fijkPlaying, false);
      expect(restores, hasLength(1));
      expect(entries, hasLength(1));
      resumeFijk = () async {
        controls.add('play');
        fijkPlaying = true;
      };
      respond = (args) async => args['engine'] as String;
      await enterSource('https://media.example/movie.mp4');
      expect(entries.last['engine'], 'sampleBuffer');
    });
  }

  for (final reason in ['INVALID_ARGS', 'BUSY']) {
    testPip('$reason is reported as start_failed', (tester) async {
      await prepare(tester);
      respond = (_) async => throw PlatformException(code: reason);
      await expectLater(enter(), throwsA(isA<PlatformException>()));
      expect(results(RuntimeEvent.pip_failed).single['reason'], 'start_failed');
      expect(notices, [reason]);
      expect(pip.busy, false);
    });
  }

  testPip('AVPlayer completion releases ownership and records its engine once',
      (tester) async {
    await prepare(tester);
    await enterSource('file:///movie.mp4');
    final original = entries.single;
    await event(tester, 'completed', overrides: {
      'diagnostics': {'checkpoint': 'end', 'appState': 'background'}
    });
    await event(tester, 'completed', request: original);
    await event(tester, 'closed', request: original);
    expect(sampleEnds, [
      [9400, false, 'completed']
    ]);
    expect(restores, isEmpty);
    expect(pip.busy, false);
    expect(pip.keepPlaying, false);
    expect(pip.nativeOwnsPlayback, false);
    expect(results(RuntimeEvent.pip_end), [
      {
        'engine': 'avPlayer',
        'initialEngine': 'avPlayer',
        'routeReason': 'native_mp4',
        'hasNativeHeaders': 'no',
        'containerHint': 'mp4',
        'reason': 'completed',
        'checkpoint': 'end',
        'appState': 'background'
      }
    ]);
    expect(results(RuntimeEvent.pip_failed), isEmpty);
    expect(notices, isEmpty);
    await enterSource('file:///movie.mp4');
    expect(entries, hasLength(2));
    expect(pip.busy, true);
    await event(tester, 'completed', request: original);
    expect(pip.busy, true);
    expect(sampleEnds, hasLength(1));
  });

  testPip('native and sample fallback share the original deadline',
      (tester) async {
    await prepare(tester);
    final native = Completer<Object>();
    final sample = Completer<Object>();
    respond =
        (args) => args['engine'] == 'avPlayer' ? native.future : sample.future;
    final failure = expectLater(enterSource('https://media.example/movie.mp4'),
        throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(seconds: 6));
    native.completeError(PlatformException(
        code: 'PIP_USE_SAMPLEBUFFER', details: {'reason': 'decoder_failed'}));
    await tester.pump();
    expect(entries, hasLength(2));
    expect(controls, ['pause', 'play']);
    expect(entries.last['remainingMs'] as int,
        lessThanOrEqualTo(entries.first['remainingMs'] as int));
    await tester.pump(const Duration(seconds: 4));
    await failure;
    sample.complete('sampleBuffer');
    await tester.pump();
    expect(pip.busy, false);
    expect(notices, ['TIMEOUT']);
    expect(results(RuntimeEvent.pip_started), isEmpty);
    expect(results(RuntimeEvent.pip_failed).single['fallbackReason'],
        'decoder_failed');
  });

  testPip('AVPlayer didStart remains authoritative over a late fallback error',
      (tester) async {
    await prepare(tester);
    final native = Completer<Object>();
    respond = (_) => native.future;
    final entering = enterSource('https://media.example/movie.mp4');
    await tester.pump();
    await event(tester, 'state');
    await entering;
    native.completeError(PlatformException(code: 'PIP_USE_SAMPLEBUFFER'));
    await tester.pump();
    expect(entries, hasLength(1));
    expect(controls, ['pause']);
    expect(pip.nativeOwnsPlayback, true);
    expect(results(RuntimeEvent.pip_failed), isEmpty);
    expect(notices, isEmpty);
  });

  testPip('sample fallback requires both capability and an existing player',
      (tester) async {
    sampleAvailable = false;
    await prepare(tester);
    respond =
        (_) async => throw PlatformException(code: 'PIP_USE_SAMPLEBUFFER');
    await expectLater(
        enterSource('file:///movie.mp4'), throwsA(isA<PlatformException>()));
    expect(entries.single['canFallbackToSample'], false);
    expect(results(RuntimeEvent.pip_failed).single['routeReason'],
        'no_sample_engine');
    expect(controls, ['pause']);
    sampleAvailable = true;
    await pip.attach();
    await expectLater(
        pip.enter(
            source: const Rect.fromLTWH(0, 0, 320, 180),
            url: 'file:///other.mp4'),
        throwsA(isA<PlatformException>()));
    expect(entries, hasLength(2));
    expect(entries.last['canFallbackToSample'], false);
    expect(controls, ['pause', 'pause']);
  });

  for (final nativeFirst in [false, true]) {
    testPip('symmetric fallback cannot bounce twice: $nativeFirst',
        (tester) async {
      await prepare(tester);
      respond = (args) async => throw PlatformException(
          code: args['engine'] == 'avPlayer'
              ? 'PIP_USE_SAMPLEBUFFER'
              : 'PIP_USE_AVPLAYER');
      await expectLater(
          enterSource(nativeFirst
              ? 'https://media.example/movie.mp4'
              : 'https://media.example/movie.mkv'),
          throwsA(isA<PlatformException>()));
      expect(entries, hasLength(2));
      expect(entries.last['canFallbackToSample'], false);
      expect(notices, hasLength(1));
      expect(results(RuntimeEvent.pip_failed), hasLength(1));
      final failed = results(RuntimeEvent.pip_failed).single;
      expect(
          failed['initialEngine'], nativeFirst ? 'avPlayer' : 'sampleBuffer');
      expect(failed['engine'], nativeFirst ? 'sampleBuffer' : 'avPlayer');
      expect(failed['routeReason'],
          nativeFirst ? 'native_mp4' : 'non_native_container');
      expect(failed['containerHint'], nativeFirst ? 'mp4' : 'mkv');
    });
  }

  testPip('display timeout falls back once with a sanitized reason',
      (tester) async {
    await prepare(tester);
    respond = (args) async {
      if (args['engine'] == 'sampleBuffer') {
        throw PlatformException(
            code: 'PIP_USE_AVPLAYER', details: {'reason': 'display_timeout'});
      }
      return 'avPlayer';
    };
    await enter();
    expect(entries.map((a) => a['engine']), ['sampleBuffer', 'avPlayer']);
    expect(results(RuntimeEvent.pip_started).single['fallbackReason'],
        'display_timeout');
    expect(results(RuntimeEvent.pip_failed), isEmpty);
    expect(notices, isEmpty);
  });

  for (final pair in const {
    'PIP_DISPLAY_TIMEOUT': 'display_timeout',
    'PIP_DISPLAY_STALLED': 'display_stalled',
    'PIP_CLOCK_STALLED': 'clock_stalled',
  }.entries) {
    testPip('${pair.key} without fallback reports once and restores',
        (tester) async {
      await prepare(tester);
      await enter();
      await event(tester, 'error', overrides: {'reason': pair.key});
      expect(results(RuntimeEvent.pip_failed).single['reason'], pair.value);
      expect(notices, [pair.key]);
      expect(
          PictureInPictureSession.reasonText(pair.key), contains('已恢复应用内播放'));
    });
  }

  testPip('diagnostic callbacks require full identity and a known event',
      (tester) async {
    await prepare(tester);
    await enter();
    const fields = {
      'reason': 'healthy',
      'displayReady': 'yes',
      'clockState': 'advancing',
      'renderer': 'layer',
      'sourceDelta': 'high',
      'url': 'https://10.0.0.1/private.mp4?token=secret',
      'path': '/private/movie.mkv',
      'token': 'secret',
      'positionMs': 918273,
    };
    for (final invalid in <Map<String, Object>>[
      {'id': 'stale'},
      {'sourceGeneration': 6},
      {'attempt': 0},
      {'engine': 'avPlayer'},
      {'event': 'pip_failed'},
    ]) {
      await event(tester, 'diagnostic', overrides: {
        'event': 'pip_health',
        'diagnostics': fields,
        ...invalid,
      });
    }
    expect(results(RuntimeEvent.pip_health), isEmpty);
    for (final missing in ['sourceGeneration', 'attempt', 'engine']) {
      final args = Map<Object?, Object?>.from(entries.last)
        ..remove(missing)
        ..['event'] = 'pip_health'
        ..['diagnostics'] = fields;
      await messenger.handlePlatformMessage(
          PictureInPictureSession.channel.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall('diagnostic', args)),
          null);
      await tester.pump();
    }
    expect(results(RuntimeEvent.pip_health), isEmpty);
    generation++;
    await event(tester, 'diagnostic', overrides: {
      'event': 'pip_health',
      'diagnostics': fields,
    });
    expect(results(RuntimeEvent.pip_health), isEmpty);
    generation--;
    for (final pair in const {
      'pip_display_ready': 'display_ready',
      'pip_health': 'healthy',
      'pip_recovery': 'clock_stalled',
    }.entries) {
      await event(tester, 'diagnostic', overrides: {
        'event': pair.key,
        'diagnostics': {...fields, 'reason': pair.value},
      });
      final row = results(RuntimeEvent.values.byName(pair.key)).single;
      expect(row, {
        ...sampleRoute,
        'engine': 'sampleBuffer',
        'reason': pair.value,
        'displayReady': 'yes',
        'clockState': 'advancing',
        'renderer': 'layer',
        'sourceDelta': 'high'
      });
    }
    await event(tester, 'restore', overrides: {'diagnostics': fields});
    expect(results(RuntimeEvent.pip_end).single['reason'], 'restore');
    await event(tester, 'diagnostic', overrides: {
      'event': 'pip_health',
      'diagnostics': fields,
    });
    expect(results(RuntimeEvent.pip_health), hasLength(1));
    generation++;
    await event(tester, 'diagnostic', overrides: {
      'event': 'pip_health',
      'diagnostics': fields,
    });
    expect(results(RuntimeEvent.pip_health), hasLength(1));
  });

  for (final ending in ['closed', 'restore', 'completed']) {
    testPip('$ending adds pip_end without changing old counters',
        (tester) async {
      await prepare(tester);
      await enter();
      await event(tester, ending, overrides: {
        'diagnostics': {
          'checkpoint': 'end',
          'recoveryCount': '1',
          'playerId': 918273,
        }
      });
      expect(results(RuntimeEvent.pip_end), [
        {
          ...sampleRoute,
          'engine': 'sampleBuffer',
          'reason': ending,
          'checkpoint': 'end',
          'recoveryCount': '1'
        }
      ]);
      expect(results(RuntimeEvent.pip_failed), isEmpty);
      expect(results(RuntimeEvent.pip_closed),
          ending == 'closed' ? [{}] : isEmpty);
      expect(results(RuntimeEvent.pip_restored),
          ending == 'restore' ? [{}] : isEmpty);
      await event(tester, ending, overrides: {
        'diagnostics': {'checkpoint': 'end'}
      });
      expect(results(RuntimeEvent.pip_end), hasLength(1));
    });
  }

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
        unorderedEquals([
          'engine',
          'phase',
          'reason',
          'framePath',
          'appState',
          'elapsed',
          ...sampleRoute.keys
        ]));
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
      final expectedReason =
          scenario == 'compatible' ? 'sample_failures' : 'non_native_container';
      expect(results(RuntimeEvent.pip_started).last['routeReason'],
          expectedReason);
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
    expect(entries.map((args) => args['allowFallback']), [true, false]);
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
