// Severity names are the public report vocabulary.
// ignore_for_file: constant_identifier_names
import 'dart:convert';
import 'diagnostic_schema.dart';

enum FindingSeverity { P0, P1, P2, P3, pending }

enum FindingCode {
  coreStartup,
  database,
  storage,
  playbackFailures,
  notificationFallback,
  downloadUnavailable,
  thumbnailCoverage,
  verificationPending
}

class DiagnosticFinding {
  const DiagnosticFinding(this.severity, this.code);
  final FindingSeverity severity;
  final FindingCode code;
  Map<String, String> toJson() =>
      {'severity': severity.name, 'code': code.name};
  String get message => const {
        FindingCode.coreStartup: '核心启动失败',
        FindingCode.database: '数据库检查异常',
        FindingCode.storage: '本地存储检查异常',
        FindingCode.playbackFailures: '播放失败比例偏高（至少 5 次尝试）',
        FindingCode.notificationFallback: '通知服务使用 Dart 回退，后台能力待验证',
        FindingCode.downloadUnavailable: '下载初始化未就绪',
        FindingCode.thumbnailCoverage: '缩略图可解析提供率偏低（至少 20 个样本）',
        FindingCode.verificationPending: '存在未知或未测试项目，需继续验收',
      }[code]!;
}

/// Both renderers consume the same already filtered model; raw logs are excluded.
class DiagnosticReport {
  DiagnosticReport(
      {required List<ProbeResult> probes,
      Map<String, Object?> current = const {},
      Map<String, Object?> previous = const {},
      DateTime? checkedAt})
      : _model = {
          'schema_version': 1,
          'checkedAt': checkedAt?.toUtc().toIso8601String() ?? 'unknown',
          'probes': {for (final p in probes) p.id.name: p.toJson()},
          'current': DiagnosticWhitelist.map(current),
          'previous': DiagnosticWhitelist.map(previous),
        };
  final Map<String, Object?> _model;
  Map<String, dynamic> get _probes =>
      Map<String, dynamic>.from(_model['probes'] as Map);
  Map<String, dynamic> get _counters => Map<String, dynamic>.from(
      ((_model['current'] as Map)['counters'] as Map?) ?? {});
  int count(RuntimeEvent event) => (_counters[event.name] as int?) ?? 0;
  int get playbackSamples =>
      _counters.containsKey(RuntimeEvent.playback_sample.name)
          ? count(RuntimeEvent.playback_sample)
          : (count(RuntimeEvent.playback_attempt) -
                  count(RuntimeEvent.playback_cancelled) -
                  count(RuntimeEvent.playback_superseded))
              .clamp(0, 1000000000);
  ProbeStatus status(ProbeId id) {
    final value = (_probes[id.name] as Map?)?['status'];
    return ProbeStatus.values
        .firstWhere((s) => s.name == value, orElse: () => ProbeStatus.untested);
  }

  List<DiagnosticFinding> get findings {
    final result = <DiagnosticFinding>[];
    if (count(RuntimeEvent.app_core_failed) > 0)
      result.add(
          const DiagnosticFinding(FindingSeverity.P0, FindingCode.coreStartup));
    if (status(ProbeId.database_ready) == ProbeStatus.failed)
      result.add(
          const DiagnosticFinding(FindingSeverity.P0, FindingCode.database));
    if ([
      ProbeId.storage_support,
      ProbeId.storage_documents,
      ProbeId.storage_temporary,
      ProbeId.diagnostics_storage
    ].any((id) => status(id) == ProbeStatus.failed)) {
      result.add(
          const DiagnosticFinding(FindingSeverity.P1, FindingCode.storage));
    }
    final attempts = playbackSamples;
    if (attempts >= 5 && count(RuntimeEvent.playback_failed) / attempts >= 0.2)
      result.add(const DiagnosticFinding(
          FindingSeverity.P1, FindingCode.playbackFailures));
    if (status(ProbeId.audio_service_mode) == ProbeStatus.degraded ||
        count(RuntimeEvent.notification_init_fallback) > 0)
      result.add(const DiagnosticFinding(
          FindingSeverity.P2, FindingCode.notificationFallback));
    if ([ProbeStatus.degraded, ProbeStatus.failed]
        .contains(status(ProbeId.download_init)))
      result.add(const DiagnosticFinding(
          FindingSeverity.P2, FindingCode.downloadUnavailable));
    final samples = count(RuntimeEvent.thumbnail_sample);
    if (samples >= 20 &&
        count(RuntimeEvent.thumbnail_resolvable) / samples < 0.5)
      result.add(const DiagnosticFinding(
          FindingSeverity.P3, FindingCode.thumbnailCoverage));
    if (ProbeId.values.any((id) =>
        [ProbeStatus.unknown, ProbeStatus.untested].contains(status(id))))
      result.add(const DiagnosticFinding(
          FindingSeverity.pending, FindingCode.verificationPending));
    return result;
  }

  Map<String, Object?> toJson() => {
        ...DiagnosticWhitelist.map(_model),
        'samples': {
          'playback': {
            'count': playbackSamples,
            'status': playbackSamples == 0 ? 'untested' : 'available'
          },
          'thumbnail': {
            'count': count(RuntimeEvent.thumbnail_sample),
            'status': count(RuntimeEvent.thumbnail_sample) == 0
                ? 'untested'
                : 'available'
          },
        },
        'adapters': {
          'thumbnail': {
            for (final event in RuntimeEvent.values
                .where((e) => e.name.startsWith('thumbnail_')))
              event.name: count(event)
          },
          'pip': {
            for (final event
                in RuntimeEvent.values.where((e) => e.name.startsWith('pip_')))
              event.name: count(event)
          },
          'local': {
            for (final event in RuntimeEvent.values.where((e) =>
                e.name.startsWith('local_') || e.name.startsWith('inspector_')))
              event.name: count(event)
          },
        },
        'findings': findings.map((f) => f.toJson()).toList(),
      };
  String toMarkdown() {
    final data = toJson();
    final text = StringBuffer('# Xlist 运行期自检报告\n\n');
    text.writeln('Schema: 1 · 检查时间: ${data['checkedAt']}\n');
    text.writeln('## 发现的问题\n');
    for (final finding in findings) {
      text.writeln('- ${finding.severity.name}: ${finding.message}');
    }
    if (findings.isEmpty) text.writeln('- 当前本地检查通过；原生行为仍需真机验收。');
    text.writeln('\n## 本地探针\n');
    for (final entry in (data['probes'] as Map).entries) {
      text.writeln(
          '- ${entry.key.toString().replaceAll('_', '.')}: ${jsonEncode(entry.value)}');
    }
    text.writeln('\n## 本次运行\n\n${jsonEncode(data['current'])}');
    text.writeln('\n原生抽帧 / PiP / 本地文件与只读检查器计数：${jsonEncode(data['adapters'])}');
    text.writeln('\n样本状态：${jsonEncode(data['samples'])}');
    text.writeln('\n## 上一会话\n\n${jsonEncode(data['previous'])}');
    text.writeln('\n零样本为 untested，缺失信息为 unknown。本报告不包含原始日志或可识别内容。');
    text.writeln(
        '\n```json\n${const JsonEncoder.withIndent('  ').convert(data)}\n```');
    return text.toString();
  }
}
