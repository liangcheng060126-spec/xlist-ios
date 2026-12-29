import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/diagnostic_exports.dart';
import 'package:xlist/services/diagnostic_report.dart';

void main() {
  test('Revision 2 export excludes bookmarks SQL sessions headers and paths',
      () async {
    final dir = await Directory.systemTemp.createTemp('export-privacy-r2-');
    final service = DiagnosticExports(directory: () async => dir);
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
      final report = DiagnosticReport(probes: [], current: {
        for (final key in [
          'bookmark',
          'table',
          'value',
          'id',
          'cacheKey',
          'headers',
          'path'
        ])
          key: secrets,
        'events': [
          {
            'event': 'pip_failed',
            'data': {
              'engine': 'sampleBuffer',
              'framePath': 'direct',
              'reason': 'renderer_failed',
              'phase': 'active',
              'appState': 'background',
              'elapsed': 'lt5000',
              'id': secrets[3],
              'headers': {'Authorization': secrets[5]},
              'NSError.userInfo': secrets,
              'attempt': 817711,
              'generation': 817712,
              'playerId': 817713,
              'fallbackReason': 'https://10.0.2.1/media-private.mp4',
            }
          }
        ],
      });
      final file = await service.export(report, generation: service.generation);
      expect(file, isNotNull);
      final output = await file!.readAsString();
      expect(output, contains('renderer_failed'));
      for (final secret in [
        ...secrets,
        'https://',
        '10.0.2.1',
        'media-private.mp4',
        'playerId',
        'generation',
        'userInfo'
      ]) {
        expect(output, isNot(contains(secret)));
      }
    } finally {
      await service.clear();
      await dir.delete(recursive: true);
    }
  });
  test(
      'paused export from disposed page cannot publish after another page clears',
      () async {
    final dir = await Directory.systemTemp.createTemp('exports-epoch-');
    final pause = Completer<Directory>();
    var calls = 0;
    final service = DiagnosticExports(
        directory: () => ++calls == 1 ? pause.future : Future.value(dir));
    try {
      final old = service.export(DiagnosticReport(probes: []),
          generation: service.generation);
      await service.clear();
      pause.complete(dir);
      expect(await old, isNull);
      expect(dir.listSync(), isEmpty);
      final fresh = await service.export(DiagnosticReport(probes: []),
          generation: service.generation);
      expect(fresh, isNotNull);
      expect(await fresh!.exists(), isTrue);
    } finally {
      await service.clear();
      await dir.delete(recursive: true);
    }
  });
  test('clear removes diagnostic files from root and share_plus only',
      () async {
    final dir = await Directory.systemTemp.createTemp('exports-clean-');
    final service = DiagnosticExports(directory: () async => dir);
    try {
      await Directory('${dir.path}/share_plus').create();
      for (final root in [dir.path, '${dir.path}/share_plus']) {
        for (final name in [
          'Xlist-SelfCheck-1.2.3-43.md',
          'Xlist-SelfCheck-unknown-unknown.md',
          'Xlist-SelfCheck-1.2.3-43.md.tmp-0',
          'xlist-diagnostics.txt',
          'business.md',
          'picture.jpg'
        ]) {
          await File('$root/$name').writeAsString('data');
        }
      }
      await service.clear();
      for (final root in [dir, Directory('${dir.path}/share_plus')]) {
        expect(
            root
                .listSync()
                .whereType<File>()
                .map((f) => f.uri.pathSegments.last),
            unorderedEquals(['business.md', 'picture.jpg']));
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });
  test(
      'simultaneous exports publish atomically and clear cleans sharing copies',
      () async {
    final dir = await Directory.systemTemp.createTemp('exports-queue-');
    final service = DiagnosticExports(directory: () async => dir);
    try {
      await Future.wait(List.generate(
          4,
          (_) => service.export(DiagnosticReport(probes: []),
                  generation: service.generation, share: (file) async {
                expect(await file.readAsString(), contains('```json'));
                await Directory('${dir.path}/share_plus').create();
                await file.copy(
                    '${dir.path}/share_plus/${file.uri.pathSegments.last}');
              })));
      await service.clear();
      expect(await dir.list(recursive: true).where((f) => f is File).isEmpty,
          isTrue);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
