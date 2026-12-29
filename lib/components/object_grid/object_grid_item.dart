import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:get/get.dart';
import 'package:jiffy/jiffy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:xlist/components/object_thumbnail.dart';

import 'package:xlist/helper/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/constants/index.dart';

class ObjectGridItem extends StatefulWidget {
  final ObjectModel object;
  final bool isShowPreview;
  final String? previewFallback;
  final String? parentPath;
  final double iconSize;
  final double fontScale;

  const ObjectGridItem({
    Key? key,
    required this.object,
    required this.isShowPreview,
    this.previewFallback,
    this.parentPath,
    this.iconSize = 65,
    this.fontScale = 1,
  }) : super(key: key);

  @override
  _ObjectGridItemState createState() => _ObjectGridItemState();
}

class _ObjectGridItemState extends State<ObjectGridItem>
    with AutomaticKeepAliveClientMixin {
  ObjectModel get object => widget.object;

  /// 构建图标
  Widget _buildIcon() {
    if (widget.isShowPreview &&
        ((object.thumb?.isNotEmpty ?? false) ||
            widget.previewFallback != null ||
            (widget.parentPath != null &&
                (PreviewHelper.isVideo(object.name ?? '') ||
                    (PreviewHelper.isImage(object.name ?? '') &&
                        VideoThumbnailCache.instance.imageStoreEnabled))))) {
      return Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: widget.iconSize,
            height: widget.iconSize,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: ObjectThumbnail(
                  object: object,
                  size: widget.iconSize,
                  parentPath: widget.parentPath,
                  fallbackUrl: widget.previewFallback),
            ),
          ),
          PreviewHelper.isVideo(object.name ?? '')
              ? Positioned(
                  bottom: 0,
                  right: 0,
                  child: Padding(
                    padding: EdgeInsets.all(2.r),
                    child: Icon(
                      CupertinoIcons.video_camera_solid,
                      size: (widget.iconSize * 0.3).clamp(12, 22).toDouble(),
                      color: Colors.white.withOpacity(0.8),
                    ),
                  ),
                )
              : Container(),
        ],
      );
    }

    return Icon(
      FileType.getIcon(object.type ?? 0, object.name ?? ''),
      size: widget.iconSize,
      color: Get.theme.primaryColor,
    );
  }

  /// 构建列表项
  Widget _buildTitleAndTime() {
    final titleStyle = Get.textTheme.bodyLarge?.copyWith(
        fontSize: (Get.textTheme.bodyLarge?.fontSize ?? 16) * widget.fontScale,
        height: 1.3);
    final detailStyle = Get.textTheme.bodySmall?.copyWith(
        fontSize: ((Get.textTheme.bodySmall?.fontSize ?? 12) * widget.fontScale)
            .clamp(10, 16)
            .toDouble(),
        height: 1.3);
    // 格式化时间
    final modified = object.modified == null
        ? ''
        : '${Jiffy.parseFromDateTime(object.modified!).format(pattern: 'yyyy/MM/dd')}';

    return Column(
      children: [
        Container(
          alignment: Alignment.center,
          child: Text(
            object.name ?? '',
            maxLines: 2,
            textAlign: TextAlign.center,
            style: titleStyle,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          modified,
          style: detailStyle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          '${object.isDir! ? '∞' : CommonUtils.formatFileSize(object.size!)}',
          style: detailStyle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return Column(
      children: [
        _buildIcon(),
        SizedBox(height: 10 * widget.fontScale),
        _buildTitleAndTime(),
      ],
    );
  }

  @override
  bool get wantKeepAlive => true;
}
