import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:xlist/models/vmess_node.dart';
import 'package:xlist/services/proxy_service.dart';
import 'vmess_node_editor.dart';

class ProxySettingsPage extends StatefulWidget {
  const ProxySettingsPage({super.key});
  @override
  State<ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<ProxySettingsPage> {
  final controller = ProxyService.to;
  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      final message = error is FormatException
          ? error.message
          : error is PlatformException
              ? error.message ?? '代理操作失败'
              : '代理操作失败，请重试';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _import({bool clipboard = false}) async {
    var initial = '';
    if (clipboard) {
      try {
        initial = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
      } catch (_) {}
    }
    if (!mounted) return;
    var content = initial;
    String? validation;
    List<VmessNode>? parsed;
    parsed = await showDialog<List<VmessNode>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('导入 VMess 节点'),
                  content: SizedBox(
                      width: 420,
                      child: SingleChildScrollView(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text(
                            '粘贴 vmess:// 链接，一行一个；也支持节点 JSON 或 Base64 节点列表。'),
                        const SizedBox(height: 12),
                        TextFormField(
                            initialValue: initial,
                            onChanged: (value) => content = value,
                            keyboardType: TextInputType.visiblePassword,
                            smartDashesType: SmartDashesType.disabled,
                            smartQuotesType: SmartQuotesType.disabled,
                            minLines: 4,
                            maxLines: 8,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                                hintText: 'vmess://…',
                                border: const OutlineInputBorder(),
                                errorText: validation)),
                      ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消')),
                    TextButton(
                        onPressed: () {
                          try {
                            Navigator.pop(context, VmessNode.import(content));
                          } catch (error) {
                            update(() => validation = error is FormatException
                                ? error.message
                                : '节点内容无效');
                          }
                        },
                        child: const Text('下一步'))
                  ],
                )));
    if (!mounted || parsed == null) return;
    final nodes = parsed;
    final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: Text('导入 ${nodes.length} 个节点？'),
              content: SingleChildScrollView(
                  child: Text(nodes
                          .take(15)
                          .map((n) =>
                              '${n.name}\n${n.endpoint} · ${n.transport}${n.tls ? ' + TLS' : ''}')
                          .join('\n\n') +
                      (nodes.length > 15 ? '\n…' : ''))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消')),
                TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('导入'))
              ],
            ));
    if (confirm != true || !mounted) return;
    await _run(() async {
      final count = await controller.add(nodes);
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已添加 $count 个节点，重复节点已跳过')));
    });
  }

  Future<void> _edit(VmessNode node) async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => VmessNodeEditor(
            node: node,
            onSave: (value) => controller.updateNode(node.id, value))));
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('节点已保存')));
    }
  }

  Future<void> _delete(VmessNode node) async {
    final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('删除节点？'),
                content: Text(node.name),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('删除'))
                ]));
    if (confirm == true) await _run(() => controller.remove(node.id));
  }

  String _bytes(int value) {
    if (value < 1024) return '$value B';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
    if (value < 1024 * 1024 * 1024)
      return '${(value / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(value / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  String get _status =>
      const {
        'starting': '正在启动…',
        'running': '运行中',
        'stopping': '正在断开…',
        'error': '启动失败或已断开',
      }[controller.stage.value] ??
      '已关闭';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('内置代理')),
        body: SafeArea(child: Obx(() {
          if (controller.loading.value)
            return const Center(child: CircularProgressIndicator());
          return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Card(
                    child: Column(children: [
                  SwitchListTile(
                      title: const Text('仅代理 Xlist'),
                      subtitle: Text(_status),
                      value: controller.enabled,
                      onChanged: controller.available.value &&
                              !controller.busy.value &&
                              controller.stage.value != 'stopping' &&
                              (controller.enabled ||
                                  controller.selected != null)
                          ? (value) => _run(() => controller.toggle(value))
                          : null),
                  if (controller.transitioning) const LinearProgressIndicator(),
                  const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Text(
                          '其他应用不经过此代理。开启后，软件内所有服务器连接（含局域网地址）、图片、下载和播放均走所选节点。\n\n局域网地址由节点访问，节点必须能访问对应网络。关闭后恢复直连。首次开启需允许系统 VPN 连接；会替代当前其他 VPN。')),
                ])),
                if (controller.error.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(controller.error.value,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
                if (!controller.available.value)
                  TextButton(
                      onPressed: controller.reload, child: const Text('重新加载')),
                if (controller.stage.value == 'running')
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                          '↓ ${_bytes(controller.downloadRate.value)}/s    ↑ ${_bytes(controller.uploadRate.value)}/s\n'
                          '下载 ${_bytes(controller.downloaded.value)}    上传 ${_bytes(controller.uploaded.value)}')),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(
                      onPressed: controller.transitioning ||
                              !controller.available.value
                          ? null
                          : () => _import(),
                      icon: const Icon(Icons.add),
                      label: const Text('添加节点')),
                  OutlinedButton.icon(
                      onPressed: controller.transitioning ||
                              !controller.available.value
                          ? null
                          : () => _import(clipboard: true),
                      icon: const Icon(Icons.content_paste),
                      label: const Text('从剪贴板导入')),
                ]),
                const Padding(
                    padding: EdgeInsets.only(top: 24, bottom: 8),
                    child: Text('选择节点',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 18))),
                if (controller.nodes.isEmpty)
                  const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Text('尚未添加节点，请先导入 VMess 配置。')),
                for (final node in controller.nodes)
                  Card(
                      child: ListTile(
                    leading: Radio<String>(
                        value: node.id,
                        groupValue: controller.selectedId.value,
                        onChanged: controller.transitioning
                            ? null
                            : (_) => _run(() => controller.select(node.id))),
                    title: Text(node.name),
                    subtitle: Text(
                        '${node.endpoint}\n${node.transport.toUpperCase()}${node.tls ? ' · TLS' : ''}'),
                    isThreeLine: true,
                    onTap: controller.transitioning
                        ? null
                        : () => _run(() => controller.select(node.id)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                          tooltip: '编辑节点',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: controller.transitioning
                              ? null
                              : () => _edit(node)),
                      IconButton(
                          tooltip: '删除节点',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: controller.transitioning
                              ? null
                              : () => _delete(node)),
                    ]),
                  )),
              ]);
        })),
      );
}
