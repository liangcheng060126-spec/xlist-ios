import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/diagnostic_log.dart';

void main() {
  test('redacts credentials, full URLs and signed tokens from messages', () {
    final text = DiagnosticLog.redact(
        '''password="secret space" token=abc123 Authorization: Bearer signedvalue
        {"password":"quoted-secret","username":"alice"}
        https://user:pass@example.com/private?token=secret
        content://provider/tree/private eyJabc.def.ghi''');
    for (final secret in [
      'secret space',
      'abc123',
      'signedvalue',
      'quoted-secret',
      'alice',
      'example.com',
      'provider',
      'eyJabc.def.ghi'
    ]) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });

  test(
      'rotates bounded files, sanitizes fields and clear allows further logging',
      () async {
    final directory = await Directory.systemTemp.createTemp('xlist-log-test-');
    final log = DiagnosticLog(maxBytes: 1024);
    try {
      await log.init(directory: directory);
      for (var i = 0; i < 25; i++) {
        log.record('test.event', {
          'index': i,
          'password': 'top-secret',
          'message': 'token=hidden ${'x' * 120}'
        });
      }
      await log.flush();
      final files = await directory.list().where((f) => f is File).toList();
      expect(files.length, 2);
      for (final file in files) {
        expect(await File(file.path).length(), lessThanOrEqualTo(1024));
      }
      final content = await log.read();
      expect(content, contains('"index":24'));
      expect(content, isNot(contains('"index":0,')));
      expect(content, isNot(contains('top-secret')));
      expect(content, isNot(contains('hidden')));
      await log.clear();
      expect(await log.read(), isEmpty);
      log.error(
          'test.error', StateError('password=hunter'), StackTrace.current);
      expect(await log.read(), contains('test.error'));
      expect(await log.read(), isNot(contains('hunter')));
    } finally {
      await log.flush();
      await directory.delete(recursive: true);
    }
  });

  test('unavailable diagnostic storage does not propagate write failures',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-log-failure-');
    final log = DiagnosticLog();
    await log.init(directory: directory);
    await directory.delete(recursive: true);
    log.record('after.removal');
    await expectLater(log.flush(), completes);
  });
}
