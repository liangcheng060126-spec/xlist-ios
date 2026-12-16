import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/pages/homepage/controller.dart';

class HiddenFoldersPage extends StatefulWidget {
  const HiddenFoldersPage({super.key});
  @override
  State<HiddenFoldersPage> createState() => _HiddenFoldersPageState();
}

class _HiddenFoldersPageState extends State<HiddenFoldersPage> {
  final _controller = Get.find<HomepageController>();
  bool _busy = false;
  String _error = '';

  Future<void> _restore([String? name]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _controller.restoreHiddenFolder(name);
    } catch (_) {
      if (mounted) setState(() => _error = '恢复失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = _controller.hiddenFolderNames;
    return Scaffold(
      appBar: AppBar(title: const Text('隐藏的文件夹'), actions: [
        TextButton(
            onPressed: names.isEmpty || _busy ? null : () => _restore(),
            child: const Text('全部恢复')),
      ]),
      body: SafeArea(
          child: Column(children: [
        const Padding(
            padding: EdgeInsets.all(16),
            child: Text('当前服务器在主页面隐藏的文件夹。点击即可恢复显示。')),
        if (_error.isNotEmpty)
          Text(_error, style: const TextStyle(color: Colors.red)),
        Expanded(
            child: names.isEmpty
                ? const Center(child: Text('没有隐藏的文件夹'))
                : ListView.builder(
                    itemCount: names.length,
                    itemBuilder: (context, index) => ListTile(
                          leading: const Icon(Icons.folder_off_outlined),
                          title: Text(names[index]),
                          trailing: const Text('恢复'),
                          onTap: _busy ? null : () => _restore(names[index]),
                        ))),
      ])),
    );
  }
}
