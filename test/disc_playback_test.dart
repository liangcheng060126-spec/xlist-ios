import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/disc_playback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Completer<Map<String, dynamic>>? pending;
  var fail = false;
  var incomplete = false;
  setUp(() {
    calls.clear();
    pending = null;
    fail = false;
    incomplete = false;
    messenger.setMockMethodCallHandler(DiscPlaybackSession.channel,
        (call) async {
      calls.add(call);
      if (call.method == 'close') return null;
      if (incomplete && call.arguments['allowPartial'] != true) {
        throw PlatformException(code: 'DVD_ISO_INCOMPLETE', message: '主影片不完整');
      }
      if (fail)
        throw PlatformException(
            code: 'DVD_ISO', message: 'ISO 播放需要服务器支持 HTTP Range');
      return pending == null
          ? {
              'session': 'dvd1',
              'url': 'http://127.0.0.1:12345/s/token/media',
              'missingBytes': incomplete ? 2048 : 0
            }
          : pending!.future;
    });
  });
  tearDown(() =>
      messenger.setMockMethodCallHandler(DiscPlaybackSession.channel, null));
  test('ordinary media skips native DVD handling', () async {
    final session = DiscPlaybackSession();
    await session.prepare('film.mp4', 'https://server/film.mp4', {});
    expect(session.url, isNull);
    expect(calls, isEmpty);
    await session.dispose();
    expect(calls, isEmpty);
  });
  test(
      'DVD forwards original authentication but player gets loopback; switching away closes it',
      () async {
    final session = DiscPlaybackSession();
    await session.prepare('Movie.ISO', 'https://server/disc?sign=private',
        {'Authorization': 'token'});
    expect(calls.single.arguments, {
      'url': 'https://server/disc?sign=private',
      'headers': {'Authorization': 'token'},
      'allowPartial': false
    });
    expect(session.url, startsWith('http://127.0.0.1:'));
    await session.prepare('next.mp4', 'https://server/next.mp4', {});
    expect(calls.last.method, 'close');
    expect(session.url, isNull);
  });
  test('closing page during ISO analysis releases late native session',
      () async {
    final session = DiscPlaybackSession();
    pending = Completer<Map<String, dynamic>>();
    final opening = session.prepare('film.iso', 'https://server/disc.iso', {});
    await Future<void>.delayed(Duration.zero);
    await session.dispose();
    pending!
        .complete({'session': 'late', 'url': 'http://127.0.0.1:12345/media'});
    await opening;
    expect(session.url, isNull);
    expect(calls.last.method, 'close');
    expect(calls.last.arguments['session'], 'late');
  });
  test(
      'background suspension does not retain DVD source, manual resume can reopen',
      () async {
    final session = DiscPlaybackSession();
    await session.prepare('film.iso', 'content://own/disc', {});
    await session.suspend();
    expect(session.url, isNull);
    expect(calls.last.method, 'close');
    await session.prepare('film.iso', 'content://own/disc', {});
    expect(session.url, isNotNull);
    await session.dispose();
  });
  test('range failure reaches the caller with its useful message', () async {
    final session = DiscPlaybackSession();
    fail = true;
    await expectLater(
        session.prepare('disc.iso', 'https://server/disc.iso', {}),
        throwsA(isA<PlatformException>()
            .having((e) => e.message, 'message', contains('Range'))));
    expect(session.url, isNull);
  });
  test('partial reading requires explicit opt-in and reports missing bytes',
      () async {
    incomplete = true;
    final session = DiscPlaybackSession();
    await expectLater(
        session.prepare('disc.iso', 'content://own/disc', {}),
        throwsA(isA<PlatformException>()
            .having((e) => e.code, 'code', 'DVD_ISO_INCOMPLETE')));
    expect(session.url, isNull);
    await session.prepare('disc.iso', 'content://own/disc', {},
        allowPartial: true);
    expect(calls.last.arguments['allowPartial'], true);
    expect(session.url, isNotNull);
    expect(session.missingBytes, 2048);
    await session.suspend();
    expect(session.missingBytes, 0);
  });
}
