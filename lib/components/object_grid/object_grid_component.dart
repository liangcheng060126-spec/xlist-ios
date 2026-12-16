import 'package:get/get.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:xlist/gen/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/components/index.dart';
import 'package:xlist/components/folder_drag_tile.dart';
import 'package:xlist/components/object_grid/object_grid_item.dart';
import 'package:xlist/services/grid_density.dart';
import 'package:xlist/components/folder_drag_mode_surface.dart';

class ObjectGridComponent extends StatelessWidget {
  final String path;
  final String tag;
  final String source;
  final UserModel userInfo;
  final List<ObjectModel> objects;
  final bool isShowPreview;
  final String? folderOrderScope;
  final void Function(String from, String to)? onFolderMove;
  final Widget? leading;
  final bool dragMode;
  final List<Widget> shortcuts;

  const ObjectGridComponent(
      {super.key,
      required this.path,
      required this.tag,
      required this.userInfo,
      required this.objects,
      required this.source,
      required this.isShowPreview,
      this.folderOrderScope,
      this.onFolderMove,
      this.leading,
      this.dragMode = false,
      this.shortcuts = const []});

  void _more(ObjectModel item) {
    HapticFeedback.selectionClick();
    BottomSheetHelper.showBarBottomSheet(MoreBottomSheet(
        path: path,
        tag: tag,
        userInfo: userInfo,
        object: item,
        source: source));
  }

  Widget _item(ObjectModel object, double iconSize, double fontScale) {
    final movable = FolderOrder.isFolder(object) &&
        dragMode &&
        onFolderMove != null &&
        folderOrderScope != null;
    Widget child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: dragMode
          ? null
          : () => ObjectHelper.click(
              path: path,
              type: object.type!,
              name: object.name!,
              objects: objects),
      onDoubleTap: !dragMode &&
              PreviewHelper.isVideo(object.name ?? '') &&
              !FolderOrder.isFolder(object)
          ? () => ObjectHelper.click(
              path: path,
              type: object.type!,
              name: object.name!,
              objects: objects,
              fullScreen: true)
          : null,
      onLongPress: dragMode ? null : () => _more(object),
      child: ObjectGridItem(
          iconSize: iconSize,
          fontScale: fontScale,
          parentPath: path,
          object: object,
          isShowPreview: isShowPreview,
          previewFallback:
              CommonUtils.imageThumbnailFallback(path, object, userInfo)),
    );
    if (movable) {
      child = FolderDragTile(
          scope: folderOrderScope!,
          name: object.name!,
          onMove: onFolderMove!,
          child: child);
    }
    return DragInteractionBlocker(child: child);
  }

  @override
  Widget build(BuildContext context) {
    if (objects.isEmpty && leading == null && shortcuts.isEmpty) {
      return SliverToBoxAdapter(
          child: Column(children: [
        SizedBox(height: 350.h),
        Assets.images.empty.image(width: 700.r),
        SizedBox(height: 50.h),
        Text('no_data'.tr, style: Get.textTheme.bodyMedium),
      ]));
    }
    if (Get.isRegistered<GridDensity>()) {
      return Obx(
          () => _buildGrid(context, Get.find<GridDensity>().columns.value));
    }
    return _buildGrid(context, 3);
  }

  Widget _buildGrid(BuildContext context, int columns) => SliverLayoutBuilder(
        builder: (context, constraints) {
          final tileWidth =
              (constraints.crossAxisExtent - 10 - 8 * (columns - 1)) / columns;
          final iconSize = (tileWidth * 0.65).clamp(32, 96).toDouble();
          final fontScale = (tileWidth / 100).clamp(0.78, 1.3).toDouble();
          final titleSize =
              (Get.textTheme.bodyLarge?.fontSize ?? 16) * fontScale;
          final detailSize =
              ((Get.textTheme.bodySmall?.fontSize ?? 12) * fontScale)
                  .clamp(10, 16)
                  .toDouble();
          final scaler = MediaQuery.textScalerOf(context);
          final rowHeight = iconSize +
              10 * fontScale +
              scaler.scale(titleSize) * 2.6 +
              scaler.scale(detailSize) * 2.6 +
              12;
          final entries = [if (leading != null) leading!, ...shortcuts];
          final offset = entries.length;
          return SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: rowHeight,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 8),
                delegate: SliverChildBuilderDelegate((context, index) {
                  if (index < offset)
                    return DragInteractionBlocker(
                        child: IgnorePointer(
                            ignoring: dragMode, child: entries[index]));
                  final object = objects[index - offset];
                  return KeyedSubtree(
                      key: ValueKey(
                          '${path}${object.name}:$columns:${tileWidth.toStringAsFixed(1)}:$dragMode'),
                      child: _item(object, iconSize, fontScale));
                }, childCount: objects.length + offset),
              ));
        },
      );
}
