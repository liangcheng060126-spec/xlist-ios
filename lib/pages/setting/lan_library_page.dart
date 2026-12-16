import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xlist/services/lan_library_service.dart';

class LanLibraryPage extends StatefulWidget {
  const LanLibraryPage({super.key});
  @override
  State<LanLibraryPage> createState() => _LanLibraryPageState();
}

class _LanLibraryPageState extends State<LanLibraryPage>
    with WidgetsBindingObserver {
  final service = LanLibraryService.to;
  late final address = TextEditingController(
      text: service.host.value == '0.0.0.0' ? '' : service.host.value);
  late final port = TextEditingController(text: '${service.port.value}');
  Timer? _timer;
  bool _refreshing = false;
  String? _failure;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    if (_refreshing || service.busy.value) return;
    _refreshing = true;
    try {
      await service.refresh();
    } catch (_) {
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _failure = null);
    try {
      await action();
    } catch (e) {
      if (mounted)
        setState(() => _failure = e is FormatException
            ? e.message
            : service.error.value.isNotEmpty
                ? service.error.value
                : '操作失败，请重试');
    }
  }

  Future<void> _apply({bool start = false}) async {
    FocusScope.of(context).unfocus();
    await service.configure(address.text, port.text, start: start);
    if (!mounted) return;
    address.text = service.host.value == '0.0.0.0' ? '' : service.host.value;
    port.text = '${service.port.value}';
    if (!start) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(service.running.value ? '地址已保存并应用' : '地址已保存，点击下方按钮启动网页端')));
    }
  }

  void _selectAddress(String value) {
    setState(() {
      address.text = value;
      _failure = null;
    });
    service.error.value = '';
  }

  Future<void> _qr(String url) => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
            title: const Text('扫码打开 Xlist 网页端'),
            content: SizedBox(
                width: 280,
                child: Obx(
                    () => service.running.value && service.urls.contains(url)
                        ? Column(mainAxisSize: MainAxisSize.min, children: [
                            AspectRatio(
                                aspectRatio: 1,
                                child: QrImageView(
                                    data: url,
                                    backgroundColor: Colors.white,
                                    padding: const EdgeInsets.all(18))),
                            const SizedBox(height: 12),
                            SelectableText(url),
                          ])
                        : const Text('共享已停止或地址已变更，请重新生成二维码。'))),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'))
            ],
          ));
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _poll();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    address.dispose();
    port.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('局域网网页端')),
        body: SafeArea(
            child: Obx(() =>
                ListView(padding: const EdgeInsets.all(20), children: [
                  Icon(Icons.devices_rounded,
                      size: 60, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 20),
                  Text('把 Xlist 带到其他设备',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  const Text(
                      '同一 Wi-Fi 或手机热点内，浏览器打开下方地址，即可浏览已保存的服务器、已授权本地目录和收藏，查看图片、播放音视频或下载文件。'),
                  SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('打开软件时自动共享'),
                      subtitle:
                          const Text('开启后立即启动，下次打开 Xlist 自动恢复；关闭开关会停止网页端。'),
                      value: service.enabled.value,
                      onChanged: service.busy.value
                          ? null
                          : (v) => _run(() async {
                                if (v) await _apply(start: true);
                                await service.setEnabled(v);
                              })),
                  SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Root 共享保活'),
                      subtitle: Text(service.rootActive.value
                          ? '系统级保活已生效，划掉最近任务后仍可访问网页端。'
                          : '授予 Xlist Root 后保护共享进程；意外退出时恢复网页端。强行停止仍会停止服务。'),
                      value: service.rootEnabled.value,
                      onChanged: service.busy.value || service.rootBusy.value
                          ? null
                          : (v) => _run(() => service.setRootKeepAlive(v))),
                  if (service.rootBusy.value)
                    const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('请在 Root 授权弹窗中允许 Xlist，正在等待授权…')),
                  if (service.rootError.isNotEmpty)
                    Text(service.rootError.value,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 12),
                  TextField(
                      controller: address,
                      enabled: !service.busy.value,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(
                          labelText: '局域网监听 IP',
                          hintText: '留空自动识别',
                          helperMaxLines: 3,
                          helperText:
                              '选择手机已有 IP，或留空自动识别。要固定新 IP，请先在 Wi-Fi／路由器设置中配置。')),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    ActionChip(
                        label: const Text('自动识别 IP'),
                        avatar: const Icon(Icons.wifi_find, size: 18),
                        onPressed: service.busy.value
                            ? null
                            : () => _selectAddress('')),
                    for (final ip in service.availableAddresses)
                      ActionChip(
                          label: Text('使用 $ip'),
                          onPressed: service.busy.value
                              ? null
                              : () => _selectAddress(ip)),
                  ]),
                  if (service.availableAddresses.isEmpty)
                    const Text('暂未发现局域网 IP，请连接 Wi-Fi 或开启热点。'),
                  const SizedBox(height: 16),
                  TextField(
                      controller: port,
                      enabled: !service.busy.value,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: '端口', helperText: '1024–65535，默认 5244')),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                      onPressed: service.busy.value
                          ? null
                          : () => _run(() => _apply()),
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存地址并应用')),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                      onPressed: service.busy.value
                          ? null
                          : () => _run(() => _apply(start: true)),
                      icon: const Icon(Icons.wifi_tethering),
                      label:
                          Text(service.running.value ? '刷新共享内容' : '立即启动网页端')),
                  if (service.busy.value)
                    const Padding(
                        padding: EdgeInsets.all(12),
                        child: LinearProgressIndicator()),
                  const SizedBox(height: 20),
                  Text(service.running.value ? '网页端已启动' : '网页端未启动',
                      style: Theme.of(context).textTheme.titleMedium),
                  for (final url in service.urls)
                    Card(
                        child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SelectableText(url),
                                  const SizedBox(height: 8),
                                  Wrap(spacing: 8, children: [
                                    TextButton.icon(
                                        onPressed: () => _qr(url),
                                        icon: const Icon(Icons.qr_code_2),
                                        label: const Text('二维码')),
                                    TextButton.icon(
                                        onPressed: () => _run(() async {
                                              await Clipboard.setData(
                                                  ClipboardData(text: url));
                                              if (mounted)
                                                ScaffoldMessenger.of(
                                                        this.context)
                                                    .showSnackBar(
                                                        const SnackBar(
                                                            content: Text(
                                                                '网页端地址已复制')));
                                            }),
                                        icon: const Icon(Icons.copy),
                                        label: const Text('复制地址')),
                                  ]),
                                ]))),
                  if (service.running.value) ...[
                    Text(
                        '传输连接 ${service.connections.value} · 已发送 ${(service.sent.value / 1048576).toStringAsFixed(1)} MB'),
                    OutlinedButton.icon(
                        onPressed: service.busy.value
                            ? null
                            : () => _run(service.stop),
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: const Text('本次停止')),
                  ],
                  if (_failure != null || service.error.isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(_failure ?? service.error.value,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error))),
                  const SizedBox(height: 16),
                  const Text(
                      '访问此地址的局域网设备可读取并下载共享内容。服务器账号和节点配置保留在手机端。新增或修改服务器、收藏、本地授权后，点击“刷新共享内容”更新。'),
                  const SizedBox(height: 12),
                  const Text('手机需保持联网。通知栏可停止全部局域网分享；网页端独立运行，不影响原有单集／文件夹分享入口。'),
                ]))),
      );
}
