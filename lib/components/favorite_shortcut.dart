import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/routes/app_pages.dart';

/// A virtual entry: it is never sent to the server as a filesystem path.
class FavoriteShortcut extends StatelessWidget {
  const FavoriteShortcut({super.key, this.list = false});
  final bool list;
  void _open() => Get.toNamed(Routes.SETTING_FAVORITE);

  @override
  Widget build(BuildContext context) {
    final icon = Stack(alignment: Alignment.center, children: [
      Icon(CupertinoIcons.folder_fill,
          size: list ? 45 : 65, color: Get.theme.primaryColor),
      const Padding(
          padding: EdgeInsets.only(top: 10),
          child: Icon(CupertinoIcons.star_fill, color: Colors.white, size: 22)),
    ]);
    if (list)
      return CupertinoListTile(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          leadingSize: 48,
          leading: icon,
          title: const Text('收藏夹'),
          subtitle: const Text('已收藏的文件和文件夹'),
          trailing: const CupertinoListTileChevron(),
          onTap: _open);
    return LayoutBuilder(builder: (context, constraints) {
      final size = (constraints.maxWidth * 0.65).clamp(32, 96).toDouble();
      final scale = (constraints.maxWidth / 100).clamp(0.78, 1.3).toDouble();
      return Semantics(
          button: true,
          label: '收藏夹，打开已收藏文件',
          child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _open,
              child: Column(children: [
                Stack(alignment: Alignment.center, children: [
                  Icon(CupertinoIcons.folder_fill,
                      size: size, color: Get.theme.primaryColor),
                  Padding(
                      padding: EdgeInsets.only(top: size * 0.15),
                      child: Icon(CupertinoIcons.star_fill,
                          color: Colors.white, size: size * 0.34)),
                ]),
                const SizedBox(height: 8),
                Text('收藏夹',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Get.textTheme.bodyLarge?.copyWith(
                        fontSize:
                            (Get.textTheme.bodyLarge?.fontSize ?? 16) * scale)),
                const SizedBox(height: 4),
                Text('一键直达',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Get.textTheme.bodySmall?.copyWith(
                        fontSize:
                            ((Get.textTheme.bodySmall?.fontSize ?? 12) * scale)
                                .clamp(10, 16)
                                .toDouble())),
              ])));
    });
  }
}
