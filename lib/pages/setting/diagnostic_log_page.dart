import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:xlist/common/platform_features.dart';

class DiagnosticLogPage extends StatefulWidget {
  const DiagnosticLogPage({super.key});
  @override
  State<DiagnosticLogPage> createState() => _DiagnosticLogPageState();
}

class _DiagnosticLogPageState extends State<DiagnosticLogPage> {
  String _content = '';
  bool _busy = false;
  final _log = DiagnosticLog.instance;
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
            ? '…仅预览最近内容，分享可导出全部日志\n${content.substring(content.length - 64000)}'
            : content);
    } catch (_) {
      if (mounted) setState(() => _content = '暂时无法读取日志，请重试');
    }
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      final file = await _log.export();
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      await Share.shareXFiles([XFile(file.path)],
          subject: 'Xlist 诊断日志',
          sharePositionOrigin:
              box == null ? null : box.localToGlobal(Offset.zero) & box.size);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('日志导出失败，请重试')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('清空诊断日志？'),
                content: const Text('清空后会继续自动记录新的日志。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('清空')),
                ]));
    if (confirm != true) return;
    await _log.clear();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('诊断日志'), actions: [
        IconButton(
            tooltip: '刷新',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh)),
        IconButton(
            tooltip: '分享日志',
            onPressed: _busy ? null : _share,
            icon: const Icon(Icons.share_outlined)),
        IconButton(
            tooltip: '清空日志',
            onPressed: _busy ? null : _clear,
            icon: const Icon(Icons.delete_outline)),
      ]),
      body: SafeArea(
          child: Column(children: [
        if (_busy) const LinearProgressIndicator(),
        Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
                '自动记录异常、请求耗时和慢帧，最多保留约 1 MB。日志仅保存在手机，不自动上传；不记录请求正文、密码和令牌。'
                '${supportsAndroidNativeFeatures ? '复现问题后可分享日志，或通过 USB 调试导出。' : '复现问题后可通过右上角分享按钮导出日志。'}')),
        const Divider(height: 1),
        Expanded(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: SelectableText(_content.isEmpty ? '暂无日志' : _content,
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 12)))),
      ])));
}
