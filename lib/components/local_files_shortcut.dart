import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:xlist/pages/local_files/view.dart';

class LocalFilesShortcut extends StatelessWidget {
  const LocalFilesShortcut({super.key, this.list = false});
  final bool list;
  @override
  Widget build(BuildContext context) {
    void open() => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const LocalFilesPage()));
    final color = Theme.of(context).primaryColor;
    if (list)
      return CupertinoListTile(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          leadingSize: 48,
          leading: Icon(Icons.phone_android_rounded, size: 38, color: color),
          title: const Text('本地文件'),
          subtitle: const Text('手机中的文件和文件夹'),
          trailing: const CupertinoListTileChevron(),
          onTap: open);
    return LayoutBuilder(builder: (context, constraints) {
      final size = (constraints.maxWidth * 0.65).clamp(32, 96).toDouble();
      final scale = (constraints.maxWidth / 100).clamp(0.78, 1.3).toDouble();
      return Semantics(
          button: true,
          label: '本地文件，浏览手机存储',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: open,
            child: Column(children: [
              Stack(alignment: Alignment.center, children: [
                Icon(CupertinoIcons.folder_fill, size: size, color: color),
                Padding(
                    padding: EdgeInsets.only(top: size * 0.15),
                    child: Icon(Icons.phone_android_rounded,
                        size: size * 0.34, color: Colors.white)),
              ]),
              const SizedBox(height: 8),
              Text('本地文件',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontSize:
                          (Theme.of(context).textTheme.bodyLarge?.fontSize ??
                                  16) *
                              scale)),
              const SizedBox(height: 4),
              Text('手机存储',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontSize:
                          ((Theme.of(context).textTheme.bodySmall?.fontSize ??
                                      12) *
                                  scale)
                              .clamp(10, 16)
                              .toDouble())),
            ]),
          ));
    });
  }
}
