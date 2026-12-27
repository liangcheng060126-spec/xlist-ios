import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/storages/user_storage.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/common/platform_features.dart';

/// Shared by list, grid and cover views so their request policies cannot drift.
class ObjectThumbnail extends StatelessWidget {
  final ObjectModel object;
  final double size;
  final bool enabled;
  final String? fallbackUrl;
  final String? parentPath;

  const ObjectThumbnail(
      {super.key,
      required this.object,
      required this.size,
      this.fallbackUrl,
      this.parentPath,
      this.enabled = true});

  @override
  Widget build(BuildContext context) {
    final user = Get.find<UserStorage>();
    final request = enabled
        ? MediaRequest.resolve(object.thumb,
            serverUrl: user.serverUrl.val,
            token: user.token.val,
            account: '${user.serverId.val}:${user.id.val}',
            provider: object.provider)
        : null;
    final fallback = Icon(
      FileType.getIcon(object.type ?? 0, object.name ?? ''),
      size: size,
      color: Theme.of(context).primaryColor,
    );
    final fallbackRequest = enabled
        ? MediaRequest.resolve(fallbackUrl,
            serverUrl: user.serverUrl.val,
            token: user.token.val,
            account: '${user.serverId.val}:${user.id.val}',
            provider: object.provider)
        : null;
    final videoFallback = supportsAndroidNativeFeatures &&
            enabled &&
            parentPath != null &&
            PreviewHelper.isVideo(object.name ?? '')
        ? _VideoFrameThumbnail(
            key: ValueKey(
                '${VideoThumbnailCache.identityFor(parentPath!, object)}:${identityHashCode(object)}'),
            object: object,
            path: parentPath!,
            size: size,
            fallback: fallback)
        : fallback;
    if (request == null && fallbackRequest == null) return videoFallback;
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    Widget image(MediaRequest source, Widget error) => CachedNetworkImage(
          key: ValueKey('${source.cacheKey}:${identityHashCode(object)}'),
          imageUrl: source.url,
          httpHeaders: source.headers,
          cacheKey: source.cacheKey,
          memCacheWidth: pixels,
          memCacheHeight: pixels,
          fit: BoxFit.cover,
          placeholder: (context, url) =>
              const Center(child: CupertinoActivityIndicator(radius: 8)),
          errorWidget: (context, url, exception) => error,
        );
    final backup =
        fallbackRequest == null || fallbackRequest.url == request?.url
            ? videoFallback
            : image(fallbackRequest, videoFallback);
    return SizedBox.square(
      dimension: size,
      child: request == null ? backup : image(request, backup),
    );
  }
}

class _VideoFrameThumbnail extends StatefulWidget {
  final ObjectModel object;
  final String path;
  final double size;
  final Widget fallback;
  const _VideoFrameThumbnail(
      {super.key,
      required this.object,
      required this.path,
      required this.size,
      required this.fallback});
  @override
  State<_VideoFrameThumbnail> createState() => _VideoFrameThumbnailState();
}

class _VideoFrameThumbnailState extends State<_VideoFrameThumbnail> {
  late final Future<String?> _frame =
      VideoThumbnailCache.instance.forObject(widget.path, widget.object);
  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _frame,
        builder: (context, snapshot) => snapshot.data == null
            ? widget.fallback
            : Image.file(File(snapshot.data!),
                width: widget.size,
                height: widget.size,
                fit: BoxFit.cover,
                cacheWidth:
                    (widget.size * MediaQuery.devicePixelRatioOf(context))
                        .round(),
                errorBuilder: (_, __, ___) => widget.fallback),
      );
}
