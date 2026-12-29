import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/common/capability_channel.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

class CacheStoragePage extends StatefulWidget {
  const CacheStoragePage({super.key});
  @override
  State<CacheStoragePage> createState() => _CacheStoragePageState();
}

class _CacheStoragePageState extends State<CacheStoragePage> {
  static const channel = CapabilityMethodChannel('io.xlist/cache_storage');
  bool custom = false, busy = false;
  String directory = '', error = '';
  List<Map<String, dynamic>> entries = [];
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    if (!supportsAndroidChannel(PlatformCapability.cacheStorage)) return;
    try {
      final status = await channel.invokeMapMethod<String, dynamic>('status');
      final list = await channel.invokeListMethod<dynamic>('list') ?? [];
      if (!mounted) return;
      setState(() {
        custom = status?['custom'] == true;
        directory = status?['directory'] ?? '';
        entries = list.map((v) => Map<String, dynamic>.from(v)).toList()
          ..sort(
              (a, b) => (b['date'] as String).compareTo(a['date'] as String));
        error = '';
      });
    } catch (_) {
      if (mounted) setState(() => error = '目录不可访问，请重新选择文件夹');
    }
  }

  Future<void> action(String method) async {
    if (!supportsAndroidChannel(PlatformCapability.cacheStorage)) return;
    if (busy) return;
    setState(() => busy = true);
    try {
      final result = await channel.invokeMethod<dynamic>(method);
      await refresh();
      if (method == 'export' && result != null && mounted) {
        await showCupertinoDialog<void>(
            context: context,
            builder: (context) => CupertinoAlertDialog(
                    title: const Text('缓存导出完成'),
                    content: Text('已复制 ${result['copied']} 个文件，已有同名缓存会跳过。'),
                    actions: [
                      CupertinoDialogAction(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('知道了'))
                    ]));
      }
    } catch (_) {
      if (mounted) setState(() => error = '操作失败，请检查目录权限或重新选择');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    String? day;
    for (final row in entries) {
      if (day != row['date']) {
        day = row['date'];
        children.add(Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Text(day!,
                style: const TextStyle(fontWeight: FontWeight.bold))));
      }
      children.add(CupertinoListTile(
          title:
              Text('${(row['name'] as String).substring(0, 12)}…', maxLines: 1),
          subtitle: Text(
              '${row['date']} · ${((row['size'] as num) / 1024).toStringAsFixed(1)} KB'),
          leading: const Icon(CupertinoIcons.photo)));
    }
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final barColor = dark
        ? const Color.fromARGB(255, 18, 18, 18)
        : const Color.fromARGB(255, 242, 242, 247);
    return CupertinoPageScaffold(
        backgroundColor: barColor,
        navigationBar: CupertinoNavigationBar(
            backgroundColor: barColor,
            brightness: dark ? Brightness.dark : Brightness.light,
            border: Border.all(width: 0, color: Colors.transparent),
            middle: Text('本地缩略图缓存',
                style: TextStyle(color: theme.colorScheme.onSurface))),
        child: SafeArea(
            child:
                ListView(padding: const EdgeInsets.only(bottom: 30), children: [
          CupertinoListSection.insetGrouped(
              header: const Text('缓存保存位置'),
              children: [
                CupertinoListTile(
                    title: const Text('软件内部（默认）'),
                    trailing:
                        !custom ? const Icon(CupertinoIcons.check_mark) : null,
                    onTap: busy ? null : () => action('internal')),
                CupertinoListTile(
                    title: const Text('自定义文件夹'),
                    trailing:
                        custom ? const Icon(CupertinoIcons.check_mark) : null,
                    onTap: busy ? null : () => action('chooseCustom')),
              ],
              footer: Text(custom
                  ? '已启用自定义目录。再次点击可重新选择。\n$directory'
                  : '内部缓存可能由系统清理；选择自定义文件夹后会复制已有缓存并持续保存新缓存。')),
          CupertinoListSection.insetGrouped(
              children: [
                CupertinoListTile(
                    title: const Text('导出缓存到文件夹'),
                    leading: const Icon(CupertinoIcons.square_arrow_up),
                    onTap: busy ? null : () => action('export')),
              ],
              footer: const Text(
                  '导出到所选目录下的 Xlist-thumbnails/日期/，不改动当前缓存位置、不删除原文件。自定义缓存保留内部临时副本供图片显示。')),
          if (busy) const Center(child: CupertinoActivityIndicator()),
          if (error.isNotEmpty)
            Padding(padding: const EdgeInsets.all(20), child: Text(error)),
          Padding(
              padding: const EdgeInsets.all(20),
              child: Text('缓存记录 · ${entries.length} 个 · 按日期从新到旧')),
          if (entries.isEmpty) const Center(child: Text('暂无视频缩略图缓存')),
          ...children,
        ])));
  }
}
