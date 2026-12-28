import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xlist/services/diagnostic_exports.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:xlist/helper/diagnostic_share.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/services/runtime_self_check.dart';
import 'package:xlist/services/diagnostic_report.dart';

class DiagnosticLogPage extends StatefulWidget {
  const DiagnosticLogPage({super.key});
  @override
  State<DiagnosticLogPage> createState() => _DiagnosticLogPageState();
}

class _DiagnosticLogPageState extends State<DiagnosticLogPage> {
  String _content = '';
  bool _busy = false;
  final _log = DiagnosticLog.instance;
  final _check = RuntimeSelfCheck.instance;
  final _runtime = RuntimeDiagnostics.instance;
  DiagnosticReport get _report => DiagnosticReport(
      probes: _check.lastResults,
      current: _runtime.snapshot(),
      previous: _runtime.previous,
      checkedAt: _check.checkedAt);
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final content = await _log.read();
      if (mounted)
        setState(() => _content = content.length > 64000
            ? '…仅预览最近内容\n${content.substring(content.length - 64000)}'
            : content);
    } catch (_) {
      if (mounted) setState(() => _content = '暂时无法读取本地日志');
    }
  }

  void _notice(String message) {
    if (mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run({bool copy = false, bool export = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final generation = DiagnosticExports.instance.generation;
    try {
      await _check.run();
      if (!mounted || !DiagnosticExports.instance.isCurrent(generation)) return;
      final report = _report;
      if (copy) {
        await Clipboard.setData(ClipboardData(text: report.toMarkdown()));
        _notice('已复制脱敏自检报告');
      }
      if (export) {
        await DiagnosticExports.instance.export(report, generation: generation,
            share: (file) async {
          if (!mounted) return;
          await DiagnosticShare.shareXFiles(
              [XFile(file.path, mimeType: 'text/markdown')],
              subject: 'Xlist 脱敏自检报告',
              sharePositionOrigin: sharePositionOrigin(context));
        });
      }
      await _refresh();
    } catch (_) {
      _notice('自检报告操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('清空诊断记录？'),
                content: const Text('清空本地日志、运行统计、会话摘要及临时报告；后续活动会重新记录。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('清空'))
                ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await DiagnosticExports.instance.clear(clearData: () async {
        await _check.clear();
        await _log.clear();
      });
      await _refresh();
    } catch (_) {
      _notice('部分记录暂时无法清理，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    int total(ProbeStatus status) =>
        _check.lastResults.where((p) => p.status == status).length;
    return Scaffold(
        appBar: AppBar(title: const Text('诊断日志'), actions: [
          IconButton(
              tooltip: '分享脱敏自检报告',
              onPressed: _busy ? null : () => _run(export: true),
              icon: const Icon(Icons.share_outlined)),
          IconButton(
              tooltip: '清空诊断记录',
              onPressed: _busy ? null : _clear,
              icon: const Icon(Icons.delete_outline)),
        ]),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          if (_busy) const LinearProgressIndicator(),
          Card(
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('运行期自检',
                            style: Theme.of(context).textTheme.titleLarge),
                        Text(
                            '上次检查：${_check.checkedAt?.toLocal().toString().split('.').first ?? '尚未检查'}'),
                        Text(
                            '通过 ${total(ProbeStatus.passed)} · 降级 ${total(ProbeStatus.degraded)} · 异常 ${total(ProbeStatus.failed)} · 待验证 ${total(ProbeStatus.unknown) + total(ProbeStatus.untested)}'),
                        const SizedBox(height: 8),
                        const Text('发现的问题'),
                        for (final finding in report.findings)
                          Text('${finding.severity.name} · ${finding.message}'),
                        const SizedBox(height: 8),
                        Text(
                            '播放尝试 ${report.count(RuntimeEvent.playback_attempt)} · 真实首帧 ${report.count(RuntimeEvent.playback_first_frame)} · 失败 ${report.count(RuntimeEvent.playback_failed)}'),
                        Text(
                            '缩略图样本 ${report.count(RuntimeEvent.thumbnail_sample)} · 可解析 ${report.count(RuntimeEvent.thumbnail_resolvable)} · 加载成功 ${report.count(RuntimeEvent.thumbnail_loaded)}'),
                      ]))),
          const SizedBox(height: 12),
          ElevatedButton.icon(
              onPressed: _busy ? null : () => _run(copy: true),
              icon: const Icon(Icons.copy),
              label: const Text('运行自检并复制报告')),
          Wrap(spacing: 12, children: [
            OutlinedButton(
                onPressed: _busy ? null : () => _run(export: true),
                child: const Text('导出报告')),
            TextButton(
                onPressed: _busy ? null : _run, child: const Text('重新检查')),
          ]),
          const Text('自检仅访问本机，不发送网络请求、不申请权限。分享内容为白名单脱敏报告。下方详细日志仅供本地预览。'),
          const Divider(),
          SelectableText(_content.isEmpty ? '暂无本地日志' : _content,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ])));
  }
}
