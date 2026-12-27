import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/helper/playback_gestures.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/common/platform_features.dart';

class GestureSettingsPage extends StatefulWidget {
  const GestureSettingsPage({super.key});
  @override
  State<GestureSettingsPage> createState() => _GestureSettingsPageState();
}

class _GestureSettingsPageState extends State<GestureSettingsPage> {
  late PlaybackGestures config = PlaybackGestures.decode(
      Get.find<PreferencesStorage>().playbackGestures.val);
  String error = '';
  bool saving = false;

  Future<void> save(PlaybackGestures next) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await Get.find<PreferencesStorage>().setPlaybackGestures(next.encode());
      if (mounted)
        setState(() {
          config = next;
          error = '';
        });
    } catch (_) {
      if (mounted) setState(() => error = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget region(String name, PlaybackGestureAction action,
          PlaybackGestures Function(PlaybackGestureAction) change) =>
      ListTile(
        title: Text('$name · 上下滑动'),
        trailing: DropdownButton<PlaybackGestureAction>(
          value: action,
          underline: const SizedBox(),
          items: [
            for (final a in PlaybackGestureAction.values)
              DropdownMenuItem(value: a, child: Text(a.label))
          ],
          onChanged: !config.enabled || saving
              ? null
              : (value) => save(change(value!)),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('手势设置'), actions: [
          Builder(
              builder: (context) => TextButton(
                  style: TextButton.styleFrom(
                      foregroundColor: IconTheme.of(context).color),
                  onPressed:
                      saving ? null : () => save(const PlaybackGestures()),
                  child: const Text('恢复默认'))),
        ]),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          SwitchListTile(
              title: const Text('播放滑动手势'),
              subtitle: Text(supportsAndroidNativeFeatures
                  ? '适用于软件内的服务器及本地视频'
                  : '适用于软件内的服务器视频'),
              value: config.enabled,
              onChanged:
                  saving ? null : (v) => save(config.copyWith(enabled: v))),
          const SizedBox(height: 12),
          Container(
              height: 112,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  color:
                      Theme.of(context).colorScheme.primary.withOpacity(.08)),
              child: Row(children: [
                for (final entry in {
                  '左侧': config.left,
                  '中间': config.center,
                  '右侧': config.right
                }.entries)
                  Expanded(
                      child: Center(
                          child: Text('${entry.key}\n↕\n${entry.value.label}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(height: 1.5)))),
              ])),
          region('左侧', config.left, (v) => config.copyWith(left: v)),
          region('中间', config.center, (v) => config.copyWith(center: v)),
          region('右侧', config.right, (v) => config.copyWith(right: v)),
          SwitchListTile(
              title: const Text('左右滑动调整进度'),
              value: config.horizontalSeek,
              onChanged: !config.enabled || saving
                  ? null
                  : (v) => save(config.copyWith(horizontalSeek: v))),
          SwitchListTile(
              title: const Text('反转视频切换方向'),
              subtitle: Text(config.reverse ? '上滑上一集，下滑下一集' : '上滑下一集，下滑上一集'),
              value: config.reverse,
              onChanged: !config.enabled || saving
                  ? null
                  : (v) => save(config.copyWith(reverse: v))),
          const Divider(),
          ListTile(
              title: const Text('滑动灵敏度'),
              trailing: Text('${config.sensitivity.toStringAsFixed(1)}×')),
          Slider(
              value: config.sensitivity,
              min: .5,
              max: 2,
              divisions: 15,
              label: '${config.sensitivity.toStringAsFixed(1)}×',
              onChanged: !config.enabled || saving
                  ? null
                  : (v) =>
                      setState(() => config = config.copyWith(sensitivity: v)),
              onChangeEnd: (v) => save(config.copyWith(sensitivity: v))),
          Padding(
              padding: const EdgeInsets.all(16),
              child: Text('区域按手指落点划分，滑动中不跨区。切换视频需滑过一定距离，松手才执行；列表首尾不循环。'
                  '点按、双击、长按倍速与底部进度条保持原有操作。'
                  '${supportsAndroidNativeFeatures ? '局域网页播放器可在网页的“手势设置”中单独配置。' : ''}')),
          if (error.isNotEmpty)
            Text(error, style: const TextStyle(color: Colors.red)),
        ])),
      );
}
