import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xlist/models/vmess_node.dart';

class VmessNodeEditor extends StatefulWidget {
  const VmessNodeEditor({
    super.key,
    required this.node,
    required this.onSave,
  });

  final VmessNode node;
  final Future<void> Function(VmessNode) onSave;

  @override
  State<VmessNodeEditor> createState() => _VmessNodeEditorState();
}

class _VmessNodeEditorState extends State<VmessNodeEditor> {
  final _form = GlobalKey<FormState>();
  late final Map<String, dynamic> _draft = widget.node.toJson();
  late final Map<String, TextEditingController> _fields = {
    for (final name in [
      'name',
      'address',
      'port',
      'uuid',
      'host',
      'path',
      'sni',
      'alpn',
      'dns'
    ])
      name: TextEditingController(text: _draft[name].toString()),
  };
  bool _saving = false, _showUuid = false;
  String? _error;

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    for (final field in _fields.entries) {
      _draft[field.key] = field.value.text.trim();
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final node = VmessNode.fromJson(_draft);
      await widget.onSave(node);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is FormatException
            ? error.message
            : error is PlatformException
                ? error.message ?? '节点保存失败，请重试'
                : '节点保存失败，请重试';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_error!)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _text(String name, String label,
      {String? hint, bool required = false, bool number = false}) {
    final uuid = name == 'uuid';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        key: ValueKey('node-$name'),
        controller: _fields[name],
        enabled: !_saving,
        keyboardType:
            number ? TextInputType.number : TextInputType.visiblePassword,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        autocorrect: false,
        enableSuggestions: false,
        obscureText: uuid && !_showUuid,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
          suffixIcon: uuid
              ? IconButton(
                  tooltip: _showUuid ? '隐藏 UUID' : '显示 UUID',
                  onPressed: _saving
                      ? null
                      : () => setState(() => _showUuid = !_showUuid),
                  icon:
                      Icon(_showUuid ? Icons.visibility_off : Icons.visibility),
                )
              : null,
        ),
        validator: (value) {
          final text = (value ?? '').trim();
          if (required && text.isEmpty) return '请填写$label';
          if (name == 'port') {
            final port = int.tryParse(text) ?? 0;
            if (port < 1 || port > 65535) return '端口需为 1～65535';
          }
          return null;
        },
      ),
    );
  }

  Widget _choice(String name, String label, Map<String, String> values) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: DropdownButtonFormField<String>(
          key: ValueKey('node-$name'),
          value: _draft[name] as String,
          isExpanded: true,
          decoration: InputDecoration(
              labelText: label, border: const OutlineInputBorder()),
          items: values.entries
              .map((entry) =>
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)))
              .toList(),
          onChanged:
              _saving ? null : (value) => setState(() => _draft[name] = value),
        ),
      );

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_saving,
        child: Scaffold(
          appBar: AppBar(title: const Text('编辑节点'), actions: [
            TextButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '保存中…' : '保存')),
          ]),
          body: SafeArea(
            child: Form(
              key: _form,
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 20),
                    child: Text('修改当前使用节点的连接参数后，会自动重新连接。仅修改名称不会中断连接。'),
                  ),
                  _text('name', '节点名称'),
                  _text('address', '地址',
                      hint: '域名或 IP，不含协议和路径', required: true),
                  _text('port', '端口', required: true, number: true),
                  _text('uuid', '用户 ID（UUID）', required: true),
                  const Padding(
                      padding: EdgeInsets.only(bottom: 20),
                      child: Text('额外 ID（alterId）：0 · VMess AEAD')),
                  _choice('security', '加密方式', const {
                    'auto': 'auto',
                    'aes-128-gcm': 'aes-128-gcm',
                    'chacha20-poly1305': 'chacha20-poly1305',
                    'none': 'none',
                    'zero': 'zero',
                  }),
                  _choice('transport', '传输协议', const {
                    'tcp': 'TCP',
                    'ws': 'WebSocket',
                    'grpc': 'gRPC',
                    'httpupgrade': 'HTTPUpgrade',
                  }),
                  if (_draft['transport'] == 'tcp')
                    _choice('headerType', '伪装类型',
                        const {'none': 'none', 'http': 'http'}),
                  _text('host', 'Host / gRPC Authority', hint: '可留空'),
                  _text('path', '路径 / gRPC 服务名', hint: '可留空'),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('TLS'),
                    subtitle: const Text('开启后验证服务器证书'),
                    value: _draft['tls'] == true,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _draft['tls'] = value),
                  ),
                  const SizedBox(height: 16),
                  _text('sni', 'TLS 服务器名称（SNI）', hint: '留空使用节点地址'),
                  _text('alpn', 'ALPN', hint: '例如 h2,http/1.1；可留空'),
                  _text('dns', 'DNS', hint: 'IPv4 或 IPv6 地址', required: true),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                  FilledButton(
                      onPressed: _saving ? null : _save,
                      child: const Text('保存修改')),
                ],
              ),
            ),
          ),
        ),
      );
}
