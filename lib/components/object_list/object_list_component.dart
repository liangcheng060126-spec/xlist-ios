import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/components/folder_drag_tile.dart';
import 'package:xlist/components/folder_drag_mode_surface.dart';
import 'package:get/get.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import 'package:xlist/gen/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/components/index.dart';
import 'package:xlist/components/object_list/object_list_item.dart';

class ObjectListComponent extends StatefulWidget {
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

  const ObjectListComponent({
    Key? key,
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
    this.shortcuts = const [],
  }) : super(key: key);

  @override
  _ObjectListComponentState createState() => _ObjectListComponentState();
}

class _ObjectListComponentState extends State<ObjectListComponent> {
  String get path => widget.path;
  List<ObjectModel> get objects => widget.objects;

  @override
  void initState() {
    super.initState();
  }

  /// 构建侧滑按钮
  List<Widget> _buildSlidableAction(ObjectModel object) {
    return [
      SlidableAction(
        flex: 1,
        onPressed: (context) async {
          await HapticFeedback.selectionClick();
          BottomSheetHelper.showBarBottomSheet(
            MoreBottomSheet(
              path: path,
              tag: widget.tag,
              userInfo: widget.userInfo,
              object: object,
              source: widget.source,
            ),
          );
        },
        backgroundColor: Colors.grey,
        foregroundColor: Colors.white,
        icon: CupertinoIcons.ellipsis_circle,
        label: 'more'.tr,
      ),
      SlidableAction(
        flex: 1,
        onPressed: (context) =>
            CommonUtils.addFavorite(object, widget.path, object.name!),
        backgroundColor: Get.theme.primaryColor,
        foregroundColor: Colors.white,
        icon: CupertinoIcons.star,
        label: 'favorite'.tr,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (objects.isEmpty && widget.leading == null && widget.shortcuts.isEmpty) {
      return SliverToBoxAdapter(
        child: Column(
          children: [
            SizedBox(height: 350.h),
            Assets.images.empty.image(width: 700.r),
            SizedBox(height: 50.h),
            Text('no_data'.tr, style: Get.textTheme.bodyMedium),
          ],
        ),
      );
    }

    final entries = [
      if (widget.leading != null) widget.leading!,
      ...widget.shortcuts
    ];
    final offset = entries.length;
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (BuildContext context, int slot) {
          if (slot < offset)
            return DragInteractionBlocker(
                child: IgnorePointer(
                    ignoring: widget.dragMode, child: entries[slot]));
          final index = slot - offset;
          final object = objects[index];
          Widget child = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: widget.dragMode
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    BottomSheetHelper.showBarBottomSheet(MoreBottomSheet(
                        path: path,
                        tag: widget.tag,
                        userInfo: widget.userInfo,
                        object: object,
                        source: widget.source));
                  },
            onTap: widget.dragMode
                ? null
                : () => ObjectHelper.click(
                      path: path,
                      type: object.type!,
                      name: object.name!,
                      objects: objects,
                    ),
            onDoubleTap: !widget.dragMode &&
                    PreviewHelper.isVideo(object.name ?? '') &&
                    !FolderOrder.isFolder(object)
                ? () => ObjectHelper.click(
                    path: path,
                    type: object.type!,
                    name: object.name!,
                    objects: objects,
                    fullScreen: true)
                : null,
            child: Slidable(
              enabled: !widget.dragMode,
              startActionPane: PermissionHelper.canDelete(widget.userInfo)
                  ? ActionPane(
                      motion: ScrollMotion(),
                      children: [
                        SlidableAction(
                          flex: 1,
                          onPressed: (context) async {
                            await ObjectHelper.remove(
                              path: widget.path,
                              name: object.name!,
                              source: widget.source,
                              pageTag: widget.tag,
                            );
                          },
                          backgroundColor: Colors.redAccent,
                          foregroundColor: Colors.white,
                          icon: CupertinoIcons.delete,
                          label: 'delete'.tr,
                        )
                      ],
                    )
                  : null,
              endActionPane: ActionPane(
                motion: ScrollMotion(),
                children: _buildSlidableAction(object),
              ),
              child: Column(
                children: [
                  ObjectListItem(
                    parentPath: path,
                    object: object,
                    isShowPreview: widget.isShowPreview,
                    previewFallback: CommonUtils.imageThumbnailFallback(
                        path, object, widget.userInfo),
                  ),
                  Container(
                    padding: EdgeInsets.only(top: CommonUtils.isPad ? 0 : 20.r),
                    child: CommonUtils.isPad
                        ? Divider(height: 1.r, indent: 90, endIndent: 10)
                        : Divider(height: 1.r, indent: 190.r, endIndent: 15.r),
                  ),
                ],
              ),
            ),
          );
          if (FolderOrder.isFolder(object) &&
              widget.dragMode &&
              widget.onFolderMove != null &&
              widget.folderOrderScope != null) {
            child = FolderDragTile(
                scope: widget.folderOrderScope!,
                name: object.name!,
                onMove: widget.onFolderMove!,
                child: child);
          }
          return KeyedSubtree(
              key: ValueKey('${path}${object.name}:${widget.dragMode}'),
              child: DragInteractionBlocker(child: child));
        },
        childCount: objects.length + offset,
      ),
    );
  }
}
