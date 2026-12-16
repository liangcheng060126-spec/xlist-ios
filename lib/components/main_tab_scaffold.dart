import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Build tabs on first use and retain their state when switching tabs.
class MainTabScaffold extends StatefulWidget {
  const MainTabScaffold(
      {super.key,
      required this.currentIndex,
      required this.onChanged,
      required this.builders,
      this.tabIds = const [0, 1, 2, 3],
      this.onCustomize});
  final int currentIndex;
  final ValueChanged<int> onChanged;
  final List<Widget Function()> builders;
  final List<int> tabIds;
  final VoidCallback? onCustomize;

  @override
  State<MainTabScaffold> createState() => _MainTabScaffoldState();
}

class _MainTabScaffoldState extends State<MainTabScaffold> {
  final Set<int> _visited = {};

  @override
  Widget build(BuildContext context) {
    final current = widget.tabIds.contains(widget.currentIndex)
        ? widget.currentIndex
        : widget.tabIds.first;
    final home = widget.tabIds.contains(0) ? 0 : widget.tabIds.first;
    _visited.add(current);
    const items = [
      BottomNavigationBarItem(
          icon: Icon(CupertinoIcons.house),
          activeIcon: Icon(CupertinoIcons.house_fill),
          label: '首页'),
      BottomNavigationBarItem(
          icon: Icon(CupertinoIcons.folder_badge_person_crop), label: '服务器'),
      BottomNavigationBarItem(
          icon: Icon(CupertinoIcons.list_bullet), label: '播放列表'),
      BottomNavigationBarItem(icon: Icon(CupertinoIcons.gear), label: '设置'),
      BottomNavigationBarItem(
          icon: Icon(CupertinoIcons.star),
          activeIcon: Icon(CupertinoIcons.star_fill),
          label: '收藏'),
    ];
    return PopScope(
      canPop: current == home,
      onPopInvoked: (didPop) {
        if (!didPop) widget.onChanged(home);
      },
      child: Scaffold(
        body: IndexedStack(index: current, children: [
          for (var i = 0; i < widget.builders.length; i++)
            TickerMode(
                enabled: i == current,
                child: _visited.contains(i)
                    ? widget.builders[i]()
                    : const SizedBox()),
        ]),
        bottomNavigationBar: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: widget.onCustomize,
          child: widget.tabIds.length == 1
              ? Material(
                  child: SafeArea(
                      top: false,
                      child: InkWell(
                          onTap: () => widget.onChanged(current),
                          child: SizedBox(
                              height: 56,
                              child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    IconTheme(
                                        data: IconThemeData(
                                            color:
                                                Theme.of(context).primaryColor),
                                        child: items[current].activeIcon),
                                    Text(items[current].label!,
                                        style: TextStyle(
                                            color: Theme.of(context)
                                                .primaryColor)),
                                  ])))))
              : BottomNavigationBar(
                  currentIndex: widget.tabIds.indexOf(current),
                  onTap: (index) => widget.onChanged(widget.tabIds[index]),
                  type: BottomNavigationBarType.fixed,
                  selectedItemColor: Theme.of(context).primaryColor,
                  unselectedItemColor: CupertinoColors.systemGrey,
                  showUnselectedLabels: true,
                  items: [for (final id in widget.tabIds) items[id]],
                ),
        ),
      ),
    );
  }
}
