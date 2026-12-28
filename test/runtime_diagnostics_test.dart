import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

class _Notification extends PlayerNotificationService {
  _Notification(this.fail);
  final bool fail;
  @override
  Future<PlayerNotificationHandler> createNativeHandler() async {
    if (fail) throw MissingPluginException('private details');
    return PlayerNotificationHandler();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Revision 2 private material never persists', () async {
    final dir = await Directory.systemTemp.createTemp('privacy-r2-');
    final runtime = RuntimeDiagnostics();
    const secrets = [
      'bookmark-private-base64',
      'private_sql_table',
      'private_column_value',
      'pip-session-private',
      'cache-digest-private',
      'Bearer private-media-token',
      '/private/Documents/secret.mp4'
    ];
    try {
      await runtime.init(dir);
      for (final secret in secrets) {
        runtime.record(RuntimeEvent.thumbnail_loaded, {
          'bookmark': secret,
          'table': secret,
          'value': secret,
          'id': secret,
          'cacheKey': secret,
          'headers': {'Authorization': secret},
          'path': secret,
          'status': secret,
          'count': secret,
        });
      }
      await runtime.persist();
      final output =
          await File('${dir.path}/session-summary.json').readAsString();
      for (final secret in secrets) {
        expect(output, isNot(contains(secret)));
        expect(jsonEncode(runtime.snapshot()), isNot(contains(secret)));
      }
    } finally {
      await runtime.clear();
      await dir.delete(recursive: true);
    }
  });
  late RuntimeDiagnostics diagnostics;
  setUp(() {
    diagnostics = RuntimeDiagnostics();
  });
  tearDown(() async {
    await diagnostics.clear();
    await RuntimeDiagnostics.instance.clear();
  });
  int count(RuntimeEvent event) =>
      ((diagnostics.snapshot()['counters'] as Map)[event.name] as int?) ?? 0;
  test('adapter events are counts only even for otherwise whitelisted context',
      () {
    for (final event in RuntimeEvent.values.where((e) =>
        e.name.startsWith('pip_') ||
        e.name.startsWith('local_') ||
        e.name.startsWith('inspector_'))) {
      diagnostics.record(event, {
        'count': 123,
        'status': 'success',
        'headers': {'Authorization': 'secret'}
      });
    }
    for (final row in diagnostics.snapshot()['events'] as List) {
      expect((row as Map)['data'], isEmpty);
    }
  });
  test('a playback attempt counts actual first frame and failure once', () {
    final attempt = diagnostics.beginPlayback();
    for (var i = 0; i < 10; i++) {
      diagnostics.playback(attempt, RuntimeEvent.playback_first_frame);
    }
    diagnostics.playback(attempt, RuntimeEvent.playback_failed,
        error: StateError('private'));
    diagnostics.playback(attempt, RuntimeEvent.playback_failed,
        error: StateError('private'));
    expect(count(RuntimeEvent.playback_first_frame), 1);
    expect(count(RuntimeEvent.playback_failed), 1);
  });
  test('superseded and cleared attempts cannot affect the new attempt',
      () async {
    final old = diagnostics.beginPlayback();
    final current = diagnostics.beginPlayback(old);
    diagnostics.playback(old, RuntimeEvent.playback_first_frame);
    diagnostics.playback(current, RuntimeEvent.playback_first_frame);
    expect(count(RuntimeEvent.playback_superseded), 1);
    expect(count(RuntimeEvent.playback_first_frame), 1);
    await diagnostics.clear();
    diagnostics.playback(current, RuntimeEvent.playback_failed,
        error: StateError('old'));
    expect(diagnostics.snapshot()['counters'], isEmpty);
  });
  test('successful superseded playback remains an eligible ratio sample', () {
    final first = diagnostics.beginPlayback();
    diagnostics.playback(first, RuntimeEvent.playback_first_frame);
    final second = diagnostics.beginPlayback(first);
    diagnostics.playback(second, RuntimeEvent.playback_failed,
        error: StateError('private'));
    expect(count(RuntimeEvent.playback_sample), 2);
    expect(count(RuntimeEvent.playback_superseded), 1);
  });
  test('HTTP groups retain counts beyond recent events', () {
    for (var i = 0; i < 100; i++) {
      diagnostics.record(RuntimeEvent.http_complete, {
        'api': 'fs_list',
        'httpStatus': 200,
        'status': 'success',
        'elapsed': 'lt250',
      });
    }
    final group = (diagnostics.snapshot()['http'] as List).single as Map;
    expect(group['count'], 100);
    expect(group['api'], 'fs_list');
    expect(group['httpStatus'], 200);
    expect((diagnostics.snapshot()['events'] as List).length, 64);
  });
  test('thumbnail de-duplication and event/error buffers stay bounded', () {
    for (var i = 0; i < 1000; i++) {
      diagnostics.thumbnail('in-memory-key', RuntimeEvent.thumbnail_loaded);
      diagnostics.failure(
          RuntimeEvent.global_exception, StateError('raw error $i'));
    }
    expect(count(RuntimeEvent.thumbnail_loaded), 1);
    expect((diagnostics.snapshot()['events'] as List).length, 64);
    expect((diagnostics.snapshot()['errors'] as List).length,
        lessThanOrEqualTo(32));
    expect(jsonEncode(diagnostics.snapshot()), isNot(contains('raw error')));
    expect(
        jsonEncode(diagnostics.snapshot()), isNot(contains('in-memory-key')));
  });
  test('native AudioService and Dart fallback report distinct modes', () async {
    final native = await _Notification(false).init();
    final fallback = await _Notification(true).init();
    expect(native.runtimeMode, NotificationRuntimeMode.nativeAudioService);
    expect(fallback.runtimeMode, NotificationRuntimeMode.dartFallback);
    expect(fallback.failure, FailureKind.missing_plugin);
    final counters = RuntimeDiagnostics.instance.snapshot()['counters'] as Map;
    expect(counters[RuntimeEvent.notification_init_native.name], 1);
    expect(counters[RuntimeEvent.notification_init_fallback.name], 1);
  });
  test(
      'session summary rotates, filters imported text and clears queued writes',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-summary-test-');
    try {
      await diagnostics.init(directory);
      diagnostics.record(RuntimeEvent.app_ready);
      await diagnostics.persist();
      final next = RuntimeDiagnostics();
      await next.init(directory);
      expect(
          (next.previous['counters'] as Map)[RuntimeEvent.app_ready.name], 1);
      final queued = next.persist();
      await next.clear();
      await queued;
      expect(await File('${directory.path}/session-summary.json').exists(),
          isFalse);
      expect(await File('${directory.path}/session-summary.json.tmp').exists(),
          isFalse);
      expect(next.snapshot()['events'], isEmpty);
      expect(next.previous, isEmpty);
    } finally {
      await diagnostics.clear();
      await directory.delete(recursive: true);
    }
  });
  test('corrupt history preserves storage and fresh writes and clear',
      () async {
    final dir = await Directory.systemTemp.createTemp('corrupt-history-');
    try {
      await File('${dir.path}/session-summary.json').writeAsString('{broken');
      await diagnostics.init(dir);
      expect(diagnostics.storageReady, isTrue);
      expect(diagnostics.previous, isEmpty);
      diagnostics.record(RuntimeEvent.app_ready);
      await diagnostics.persist();
      final saved = jsonDecode(
          await File('${dir.path}/session-summary.json').readAsString()) as Map;
      expect((saved['current']['counters'] as Map)['app_ready'], 1);
      await diagnostics.clear();
      expect(dir.listSync(), isEmpty);
    } finally {
      await diagnostics.clear();
      await dir.delete(recursive: true);
    }
  });
  test('disk history uses field-level filtering before either renderer',
      () async {
    final dir = await Directory.systemTemp.createTemp('history-privacy-');
    try {
      await File('${dir.path}/session-summary.json').writeAsString(jsonEncode({
        'current': {
          'machine': 12345678,
          'events': [
            {
              'event': 'app_ready',
              'data': {
                'machine': 12345678,
                'failure': 87654321,
                'deviceClass': 'auth_login',
                'address': {'gitRevision': 'abcdef123456'},
                'status': [192, 168, 17, 29]
              }
            }
          ],
          'counters': {
            'app_ready': {'count': 12345678},
            'accountId': 12345678
          },
          'errors': [
            {
              'failure': 87654321,
              'count': [192, 168, 17, 29]
            }
          ],
        }
      }));
      await diagnostics.init(dir);
      final text = jsonEncode(diagnostics.previous);
      for (final bad in [
        '12345678',
        '87654321',
        'auth_login',
        'abcdef123456',
        '192',
        'accountId'
      ]) {
        expect(text, isNot(contains(bad)));
      }
      expect(diagnostics.storageReady, isTrue);
    } finally {
      await diagnostics.clear();
      await dir.delete(recursive: true);
    }
  });
}
