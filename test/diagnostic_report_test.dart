import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/diagnostic_report.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

void main() {
  test('Revision 4 history imports without losing stable PiP counters or enums',
      () {
    const old = {
      'revision': 4,
      'counters': {
        'pip_attempt': 4,
        'pip_started': 3,
        'pip_closed': 1,
        'pip_restored': 2,
        'pip_failed': 1,
        'pip_unsupported': 0
      },
      'events': [
        {
          'event': 'pip_started',
          'data': {
            'engine': 'avPlayer',
            'framePath': 'avPlayer',
            'reason': 'started',
            'phase': 'active',
            'appState': 'background',
            'elapsed': 'lt5000',
            'fallbackReason': 'renderer_failed'
          }
        },
        {
          'event': 'pip_failed',
          'data': {
            'engine': 'sampleBuffer',
            'framePath': 'copy',
            'reason': 'source_stalled'
          }
        },
        {'event': 'pip_closed', 'data': <String, Object?>{}},
      ],
    };
    expect(DiagnosticWhitelist.map(old), old);
    final report = DiagnosticReport(probes: [], current: old, previous: old);
    final model = report.toJson();
    for (final key in ['current', 'previous']) {
      expect((model[key] as Map)['events'], old['events']);
      expect((model[key] as Map)['counters'], old['counters']);
    }
    final counts = (model['adapters'] as Map)['pip'] as Map;
    for (final entry in (old['counters'] as Map).entries) {
      expect(counts[entry.key], entry.value);
    }
    for (final name in [
      'pip_display_ready',
      'pip_health',
      'pip_recovery',
      'pip_end'
    ]) {
      expect(counts[name], 0);
    }
  });

  test('Revision 5 history imports with no new route or output fields required',
      () {
    const old = {
      'revision': 5,
      'counters': {'pip_started': 1, 'pip_health': 2, 'pip_end': 1},
      'events': [
        {
          'event': 'pip_health',
          'data': {
            'engine': 'sampleBuffer',
            'framePath': 'copy',
            'reason': 'healthy',
            'displayReady': 'yes',
            'clockState': 'advancing',
            'checkpoint': 'bg_3s'
          }
        },
        {
          'event': 'pip_end',
          'data': {
            'engine': 'avPlayer',
            'reason': 'restore',
            'checkpoint': 'end',
          }
        }
      ]
    };
    expect(DiagnosticWhitelist.map(old), old);
    final report = DiagnosticReport(probes: [], current: old, previous: old);
    for (final key in ['current', 'previous']) {
      final imported = report.toJson()[key] as Map;
      expect(imported['events'], old['events']);
      expect(imported['counters'], old['counters']);
      expect(imported.toString(), isNot(contains('initialEngine')));
      expect(imported.toString(), isNot(contains('displayedBuffer')));
    }
    final counts = (report.toJson()['adapters'] as Map)['pip'] as Map;
    expect(counts['pip_health'], 2);
    expect(counts['pip_end'], 1);
  });

  test('Revision 6 report keeps output and route enums with stable counters',
      () {
    final report = DiagnosticReport(probes: [], current: {
      'counters': {
        'pip_attempt': 1,
        'pip_started': 1,
        'pip_failed': 0,
        'pip_closed': 1,
        'pip_display_ready': 1,
        'pip_health': 3,
        'pip_recovery': 1,
        'pip_end': 1
      },
      'events': [
        for (final entry in const {
          'pip_display_ready': 'display_ready',
          'pip_health': 'degraded',
          'pip_recovery': 'requires_flush',
          'pip_end': 'closed',
        }.entries)
          {
            'event': entry.key,
            'data': {
              'reason': entry.value,
              'engine': 'sampleBuffer',
              'renderer': 'layer',
              'framePath': 'nv12',
              'displayedBuffer': 'yes',
              'displayedLuma': 'nonBlack',
              'displayedFormat': '420v',
              'preventsCapture': 'no',
              'outputObscured': 'no',
              'pipRenderSize': 'medium',
              'initialEngine': 'avPlayer',
              'routeReason': 'native_mp4',
              'hasNativeHeaders': 'yes',
              'containerHint': 'mp4',
              'displayReady': 'yes',
              'clockDrift': 'lt100ms',
              'clockState': 'advancing',
              'fallbackReason': 'decoder_failed',
              'recoveryCount': '1',
              'url': 'https://10.0.0.1/private.mp4?token=secret',
              'path': '/private/video.mkv',
              'NSError': 'raw native exception',
              'positionMs': 928374,
              'unknownKey': 'Bearer private-token',
            }
          }
      ],
    });
    final pip = (report.toJson()['adapters'] as Map)['pip'] as Map;
    expect(pip['pip_started'], 1);
    expect(pip['pip_failed'], 0);
    expect(pip['pip_closed'], 1);
    expect(pip['pip_health'], 3);
    expect(pip['pip_end'], 1);
    for (final output in [jsonEncode(report.toJson()), report.toMarkdown()]) {
      for (final safe in [
        'display_ready',
        'degraded',
        'requires_flush',
        'clockDrift',
        'lt100ms',
        'decoder_failed',
        'recoveryCount',
        'nv12',
        'displayedBuffer',
        'displayedLuma',
        'displayedFormat',
        'preventsCapture',
        'outputObscured',
        'pipRenderSize',
        'initialEngine',
        'native_mp4',
        'hasNativeHeaders',
        'containerHint'
      ]) {
        expect(output, contains(safe));
      }
      for (final secret in [
        'https://',
        '10.0.0.1',
        'private.mp4',
        'secret',
        '/private/',
        'raw native exception',
        '928374',
        'private-token',
        'unknownKey'
      ]) {
        expect(output, isNot(contains(secret)));
      }
    }
  });

  test('PiP enums survive both renderers without raw native payloads', () {
    final data = {
      'reason': 'source_stalled',
      'engine': 'sampleBuffer',
      'framePath': 'copy',
      'phase': 'active',
      for (final key in [
        'displayedBuffer',
        'displayedLuma',
        'displayedFormat',
        'preventsCapture',
        'outputObscured',
        'pipRenderSize',
        'initialEngine',
        'routeReason',
        'hasNativeHeaders',
        'containerHint'
      ])
        key: 'secret-movie.mp4',
      'appState': 'background',
      'elapsed': 'gte5000',
      'fallbackReason': 'https://10.0.0.1/private.mp4',
      'headers': {'Authorization': 'Bearer token'},
      'NSError': {'userInfo': 'private message'},
      'id': 'pip-private',
      'attempt': 74521,
      'generation': 74522,
      'playerId': 74523,
      'count': 74524,
    };
    final summary = {
      'events': [
        {'event': 'pip_failed', 'data': data},
        {'event': 'local_share', 'data': data},
        {
          'event': 'pip_started',
          'data': {'reason': 'source_stalled'}
        },
      ]
    };
    final report = DiagnosticReport(
        probes: [],
        current: summary,
        previous: summary,
        checkedAt: DateTime.utc(2026));
    for (final key in ['current', 'previous']) {
      final rows = (report.toJson()[key] as Map)['events'] as List;
      expect(rows.first['data'], {
        'reason': 'source_stalled',
        'engine': 'sampleBuffer',
        'framePath': 'copy',
        'phase': 'active',
        'appState': 'background',
        'elapsed': 'gte5000',
      });
      expect(rows.skip(1).map((row) => row['data']), everyElement(isEmpty));
    }
    for (final output in [report.toMarkdown(), jsonEncode(report.toJson())]) {
      expect(output, contains('source_stalled'));
      for (final secret in [
        'https://',
        '10.0.0.1',
        'private.mp4',
        'secret-movie.mp4',
        'Bearer',
        'userInfo',
        'pip-private',
        '7452'
      ]) {
        expect(output, isNot(contains(secret)));
      }
    }
  });

  test('Revision 2 private material is excluded from JSON and Markdown', () {
    const secrets = [
      'bookmark-private-base64',
      'private_sql_table',
      'private_column_value',
      'pip-session-private',
      'cache-digest-private',
      'Bearer private-media-token',
      '/private/Documents/secret.mp4'
    ];
    final unsafe = <String, Object?>{
      for (final name in [
        'bookmark',
        'table',
        'value',
        'id',
        'cacheKey',
        'headers',
        'path'
      ])
        name: secrets,
      'events': [
        for (final secret in secrets)
          {
            'event': 'thumbnail_loaded',
            'data': {'path': secret, 'status': secret}
          }
      ],
    };
    final report = DiagnosticReport(probes: [
      ProbeResult(ProbeId.database_ready, ProbeStatus.passed, unsafe)
    ], current: unsafe, previous: unsafe);
    for (final secret in secrets) {
      expect(report.toMarkdown(), isNot(contains(secret)));
      expect(jsonEncode(report.toJson()), isNot(contains(secret)));
    }
  });
  test('Markdown embeds JSON from the identical whitelist model', () {
    final report = DiagnosticReport(
        probes: [ProbeResult(ProbeId.database_ready, ProbeStatus.passed)],
        checkedAt: DateTime.utc(2026, 12, 28));
    final json =
        report.toMarkdown().split('```json\n').last.split('\n```').first;
    expect(jsonDecode(json), report.toJson());
    expect(report.status(ProbeId.device_info_ready), ProbeStatus.untested);
    expect(((report.toJson()['samples'] as Map)['playback'] as Map)['status'],
        'untested');
    expect(((report.toJson()['samples'] as Map)['thumbnail'] as Map)['status'],
        'untested');
    expect(report.findings.any((f) => f.severity == FindingSeverity.pending),
        isTrue);
  });
  test('deterministic findings include P0 P1 P2 P3 and pending', () {
    final report = DiagnosticReport(probes: [
      ProbeResult(ProbeId.database_ready, ProbeStatus.failed),
      ProbeResult(ProbeId.storage_temporary, ProbeStatus.failed),
      ProbeResult(ProbeId.download_init, ProbeStatus.degraded),
    ], current: {
      'counters': {
        'app_core_failed': 1,
        'playback_attempt': 5,
        'playback_failed': 1,
        'notification_init_fallback': 1,
        'thumbnail_sample': 20,
        'thumbnail_resolvable': 9,
      }
    });
    expect(report.findings.map((f) => f.severity).toSet(),
        FindingSeverity.values.toSet());
    expect(report.findings.map((f) => f.code),
        contains(FindingCode.playbackFailures));
    expect(report.findings.map((f) => f.code),
        contains(FindingCode.thumbnailCoverage));
  });
  test('ratio findings respect playback >=5 and thumbnail >=20', () {
    for (final pair in [
      [4, 19],
      [0, 0]
    ]) {
      final report = DiagnosticReport(probes: [], current: {
        'counters': {
          'playback_attempt': pair[0],
          'playback_failed': pair[0],
          'thumbnail_sample': pair[1],
          'thumbnail_resolvable': 0,
        }
      });
      expect(report.findings.map((f) => f.code),
          isNot(contains(FindingCode.playbackFailures)));
      expect(report.findings.map((f) => f.code),
          isNot(contains(FindingCode.thumbnailCoverage)));
    }
    final cancelled = DiagnosticReport(probes: [], current: {
      'counters': {
        'playback_attempt': 5,
        'playback_failed': 1,
        'playback_cancelled': 1,
      }
    });
    expect(cancelled.findings.map((f) => f.code),
        isNot(contains(FindingCode.playbackFailures)));
  });
  const attacks = [
    '中文私人影片.mp4',
    '192.168.17.29',
    '2001:db8:abcd::42',
    r'\\private-host\私人目录\secret.txt',
    'file:///private/秘密文件.txt',
    'content://media/private/8231',
    'https://alice:pass123@private.example/path',
    'https://private.example/movie?token=secret123&signature=abcXYZ',
    'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJwcml2YXRlIn0.signature',
    'Exception(PlatformException(code, 嵌套异常内容, StackTrace /private/app/main.dart:42))',
    'PRIVATE\nInjected: secret\r\nMore secrets',
    'device-name-private',
    'IDFV-A1B2C3',
    'account-private-123',
    'server-private-234',
    'task-private-345',
  ];
  for (var i = 0; i < attacks.length; i++) {
    test('privacy adversarial payload $i is rejected at every export boundary',
        () {
      final attack = attacks[i];
      final injected = <String, Object?>{
        for (final key in [
          'version',
          'build',
          'gitRevision',
          'buildChannel',
          'systemVersion',
          'machine',
          'hostPlatform',
          'capabilityProfile',
          'deviceClass',
          'mode',
          'state',
          'failure',
          'status',
          'api',
          'stage',
          'address',
          'scheme',
          'checkedAt'
        ])
          key: attack,
        'url': attack,
        'message': attack,
        'stack': attack,
        'deviceName': attack,
        'events': [
          {
            'event': attack,
            'data': {'status': attack, 'message': attack}
          }
        ],
        'current': {
          'previous': {
            'data': {'failure': attack, 'url': attack}
          }
        },
        'capabilities': {attack: attack},
      };
      final report = DiagnosticReport(probes: [
        ProbeResult(ProbeId.app_build, ProbeStatus.failed, injected)
      ], current: injected, previous: injected);
      final text = report.toMarkdown();
      expect(text, isNot(contains(attack)));
      expect(jsonEncode(report.toJson()), isNot(contains(attack)));
      for (final fragment in [
        'private.example',
        'alice',
        'pass123',
        'secret123',
        '中文私人影片',
        '私人目录',
        '秘密文件',
        '嵌套异常内容',
        'PRIVATE',
        'IDFV-A1B2C3',
        '192.168.17.29',
        '2001:db8:abcd::42',
        'file://',
        'content://',
        'https://'
      ]) {
        expect(text, isNot(contains(fragment)));
      }
      expect(text, isNot(contains('"message"')));
      expect(text, isNot(contains('"stack"')));
    });
  }
  test('field types and enum domains reject identifiers and nested payloads',
      () {
    final injected = <String, Object?>{
      'machine': 12345678,
      'failure': 87654321,
      'deviceClass': 'auth_login',
      'address': {'gitRevision': 'abcdef123456'},
      'status': [192, 168, 17, 29],
      'isPhysicalDevice': 12345678,
      'available': {'count': 98765432},
      'port': 65536,
      'httpStatus': 600,
    };
    expect(DiagnosticWhitelist.map(injected), isEmpty);
    final report = DiagnosticReport(probes: [
      ProbeResult(ProbeId.device_info_ready, ProbeStatus.failed, injected)
    ], current: {
      'events': [
        {'event': 'app_ready', 'data': injected}
      ]
    }, previous: {
      'errors': [injected],
      'events': [
        {'event': 'app_ready', 'data': injected}
      ]
    });
    for (final text in [jsonEncode(report.toJson()), report.toMarkdown()]) {
      for (final forbidden in [
        '12345678',
        '87654321',
        'auth_login',
        'abcdef123456',
        '192',
        '98765432',
        '65536',
        '600'
      ]) {
        expect(text, isNot(contains(forbidden)), reason: forbidden);
      }
    }
  });
  test('legal scalar types survive only their declared field', () {
    expect(
        DiagnosticWhitelist.map({
          'port': 443,
          'httpStatus': 204,
          'deviceClass': 'iPad',
          'failure': 'timeout',
          'available': true,
          'elapsed': 'lt250',
          'count': 3
        }),
        {
          'port': 443,
          'httpStatus': 204,
          'deviceClass': 'iPad',
          'failure': 'timeout',
          'available': true,
          'elapsed': 'lt250',
          'count': 3,
        });
    for (final key in [
      'machine',
      'failure',
      'deviceClass',
      'status',
      'address',
      'api'
    ]) {
      expect(DiagnosticWhitelist.value(key, true), isNull);
      expect(DiagnosticWhitelist.value(key, 12345678), isNull);
      expect(DiagnosticWhitelist.value(key, {'count': 1}), isNull);
      expect(DiagnosticWhitelist.value(key, [192, 168, 17, 29]), isNull);
    }
  });
}
