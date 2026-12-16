import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/helper/navigation_config.dart';
import 'package:xlist/pages/homepage/controller.dart';

class NavigationSettingsPage extends StatefulWidget {
  const NavigationSettingsPage({super.key});
  @override
  State<NavigationSettingsPage> createState() => _NavigationSettingsPageState();
}

class _NavigationSettingsPageState extends State<NavigationSettingsPage> {
  late final List<int> _selected =
      List.of(Get.find<HomepageController>().navigationTabs);
  String _message = '';

  void _save() => Get.find<HomepageController>().setNavigationTabs(_selected);

  void _toggle(int id, bool enabled) {
    if (!enabled && _selected.length == 1) {
      setState(() => _message = '至少保留一个导航入口');
      return;
    }
    setState(() {
      _message = '';
      if (enabled) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
    _save();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('自定义导航栏'), actions: [
          TextButton(
              onPressed: () {
                setState(() {
                  _selected
                    ..clear()
                    ..addAll(NavigationConfig.defaults);
                  _message = '';
                });
                _save();
              },
              child: const Text('恢复默认')),
        ]),
        body: SafeArea(
            child: Column(children: [
          const Padding(
              padding: EdgeInsets.all(16),
              child: Text('选择 1～5 个入口，拖动右侧图标调整顺序。设置即时保存。长按底部导航可再次调整。')),
          if (_message.isNotEmpty)
            Padding(
                padding: const EdgeInsets.all(8),
                child:
                    Text(_message, style: const TextStyle(color: Colors.red))),
          Expanded(
              child: ReorderableListView(
            buildDefaultDragHandles: false,
            onReorder: (oldIndex, newIndex) {
              setState(() {
                if (newIndex > oldIndex) newIndex--;
                _selected.insert(newIndex, _selected.removeAt(oldIndex));
              });
              _save();
            },
            children: [
              for (var i = 0; i < _selected.length; i++)
                CheckboxListTile(
                  key: ValueKey(_selected[i]),
                  title: Text(NavigationConfig.labels[_selected[i]]),
                  value: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  onChanged: (value) => _toggle(_selected[i], value ?? false),
                  secondary: ReorderableDragStartListener(
                      index: i,
                      child: const Padding(
                          padding: EdgeInsets.all(12),
                          child: Icon(Icons.drag_handle))),
                ),
            ],
          )),
          for (var id = 0; id < 5; id++)
            if (!_selected.contains(id))
              CheckboxListTile(
                  title: Text(NavigationConfig.labels[id]),
                  value: false,
                  controlAffinity: ListTileControlAffinity.leading,
                  onChanged: (value) => _toggle(id, value ?? false)),
        ])),
      );
}
