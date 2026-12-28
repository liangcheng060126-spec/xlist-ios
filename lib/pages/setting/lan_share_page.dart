import 'package:xlist/helper/diagnostic_share.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xlist/services/lan_share_service.dart';

class LanSharePage extends StatefulWidget {
  const LanSharePage({super.key, this.source});
  final LanShareSource? source;
  @override
  State<LanSharePage> createState() => _LanSharePageState();
}

class _LanSharePageState extends State<LanSharePage>
    with WidgetsBindingObserver {
  final controller = LanShareService.to;
  Timer? _timer;
  bool _refreshing = false;
  String? _failure;
  bool get _folder => widget.source?.isFolder ?? controller.folder.value;
  bool get _iso =>
      !_folder &&
      (widget.source?.title ?? controller.title.value)
          .toLowerCase()
          .endsWith('.iso');
  bool get _asf =>
      !_folder &&
      RegExp(r'\.(wmv|asf|iso)$', caseSensitive: false)
          .hasMatch(widget.source?.title ?? controller.title.value);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    if (_refreshing || controller.busy.value) return;
    _refreshing = true;
    try {
      await controller.refresh();
    } catch (_) {
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      setState(() => _failure = null);
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() => _failure = error is FormatException
          ? error.message
          : error is PlatformException
              ? error.message ?? '分享操作失败'
              : '分享操作失败，请重试');
    }
  }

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
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _bytes(int value) => value < 1024 * 1024
      ? '${(value / 1024).toStringAsFixed(1)} KB'
      : '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _showQr(String url) => showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('扫码观看'),
          content: SizedBox(
            width: 280,
            child: SingleChildScrollView(
              child: Obx(() {
                final active =
                    controller.running.value && controller.urls.contains(url);
                return Column(mainAxisSize: MainAxisSize.min, children: [
                  if (active) ...[
                    AspectRatio(
                      aspectRatio: 1,
                      child: QrImageView(
                        data: url,
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.all(20),
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                        semanticsLabel: '当前局域网播放链接二维码',
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text('另一台设备连接同一 Wi-Fi 或手机热点后，扫码即可在浏览器观看。'),
                    const SizedBox(height: 12),
                    SelectableText(url,
                        style: Theme.of(dialogContext).textTheme.bodySmall),
                  ] else
                    const Text('此分享链接已失效，请关闭后重新生成二维码。'),
                ]);
              }),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('关闭')),
          ],
        ),
      );
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(widget.source == null
                ? '局域网分享'
                : widget.source!.isFolder
                    ? '局域网文件夹分享'
                    : '局域网视频分享')),
        body: SafeArea(
            child: Obx(() =>
                ListView(padding: const EdgeInsets.all(20), children: [
                  Icon(Icons.connected_tv_rounded,
                      size: 64, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 20),
                  Text(controller.running.value ? '正在分享' : '让同一 Wi-Fi 的设备一起看',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  Text(_folder
                      ? '手机作为分享端，其他设备打开链接即可访问整个文件夹及子文件夹，在线播放音视频或下载文件。也支持手机热点。'
                      : '手机作为分享端，其他设备打开下面的链接，即可在浏览器观看这一集。也支持手机热点，接收设备需连接到该热点。'),
                  if (_folder)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                            '文件按需读取，音视频优先由浏览器直接解码，WMV / ASF / DVD ISO 自动使用手机兼容播放。接收端可获取此文件夹中的文件；停止分享后链接立即失效。')),
                  if (!_folder && widget.source?.directory.isNotEmpty == true)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('同时生成同目录文件列表，可在网页切换音视频或下载其他文件；不包含子文件夹。')),
                  if (_iso)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                            'DVD ISO 自动读取最长主影片并兼容网页播放，无需下载整张镜像。支持标准 ISO9660 / UDF 1.02；不含光盘菜单、解密及多角度交错播放。服务器需支持 HTTP Range。')),
                  if (_iso && widget.source?.allowPartialIso == true)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('已选择播放可读取部分；网页也会提示镜像不完整，并在现有内容末尾停止。')),
                  if (_asf && !_iso)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                            'WMV / ASF 将自动使用浏览器兼容播放，按需转换为 HLS；不需要关闭“浏览器直接解码”。')),
                  if (!_folder && !_asf)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('浏览器直接解码'),
                      subtitle:
                          const Text('手机只转发原始流，由接收设备解析和解码，减少首播等待。更改后重新分享生效。'),
                      value: controller.browserDecode.value,
                      onChanged: controller.busy.value
                          ? null
                          : controller.setBrowserDecode,
                    ),
                  if (!_folder && !_asf && !controller.browserDecode.value)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动兼容浏览器'),
                      subtitle: Text(controller.compatibilityAvailable.value
                          ? '优先保留画质转封装，必要时转码。更改后重新分享生效，转码会增加耗电和发热。'
                          : '此设备仅支持原流分享，请关闭自动兼容。'),
                      value: controller.compatible.value,
                      onChanged: controller.busy.value
                          ? null
                          : controller.setCompatible,
                    ),
                  if (widget.source != null) ...[
                    const SizedBox(height: 20),
                    Text(
                        '${_folder ? '当前文件夹' : '当前视频'}：${widget.source!.title}'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                        onPressed: controller.busy.value
                            ? null
                            : () =>
                                _run(() => controller.start(widget.source!)),
                        icon: const Icon(Icons.wifi_tethering),
                        label: Text(_folder
                            ? controller.running.value
                                ? '重新分享文件夹'
                                : '开始分享文件夹'
                            : controller.running.value
                                ? '重新分享这一集'
                                : '开始分享这一集')),
                  ] else if (!controller.running.value) ...[
                    const SizedBox(height: 24),
                    const Text('长按文件夹可选择“局域网分享文件夹”；也可打开视频，在“更多”菜单选择“局域网分享本集”。'),
                  ],
                  if (controller.busy.value)
                    const Padding(
                        padding: EdgeInsets.all(16),
                        child: LinearProgressIndicator()),
                  if (controller.running.value) ...[
                    const SizedBox(height: 24),
                    Text(controller.title.value,
                        style: Theme.of(context).textTheme.titleMedium),
                    if (controller.conversionLabel.isNotEmpty)
                      Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(controller.conversionLabel)),
                    for (final url in controller.urls)
                      Card(
                          child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(url),
                                    const SizedBox(height: 12),
                                    Wrap(spacing: 8, children: [
                                      TextButton.icon(
                                          onPressed: () => _showQr(url),
                                          icon: const Icon(Icons.qr_code_2),
                                          label: const Text('生成二维码')),
                                      TextButton.icon(
                                          onPressed: () => _run(() async {
                                                await Clipboard.setData(
                                                    ClipboardData(text: url));
                                                if (mounted) {
                                                  ScaffoldMessenger.of(
                                                          this.context)
                                                      .showSnackBar(
                                                          const SnackBar(
                                                              content: Text(
                                                                  '分享链接已复制')));
                                                }
                                              }),
                                          icon: const Icon(Icons.copy),
                                          label: const Text('复制链接')),
                                      TextButton.icon(
                                          onPressed: () => _run(() async {
                                                await DiagnosticShare.share(url,
                                                    subject:
                                                        controller.title.value);
                                              }),
                                          icon: const Icon(Icons.share),
                                          label: const Text('分享链接')),
                                    ]),
                                  ]))),
                    if (controller.urls.isEmpty)
                      const Text('当前没有可用的局域网地址，请恢复 Wi-Fi 或热点连接。'),
                    const SizedBox(height: 12),
                    Text(
                        '传输连接 ${controller.connections.value} · 已发送 ${_bytes(controller.sent.value)}'),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                        onPressed: controller.busy.value
                            ? null
                            : () => _run(controller.stop),
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: const Text('停止分享')),
                    const SizedBox(height: 16),
                    const Text(
                        '退出此页面可继续分享，也可从通知栏或设置停止。停止时会结束转换并清理临时视频。重新分享会生成新链接，旧链接失效。请保持手机联网。'),
                  ],
                  if (_failure != null || controller.error.isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.only(top: 20),
                        child: Text(_failure ?? controller.error.value,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error))),
                ]))),
      );
}
