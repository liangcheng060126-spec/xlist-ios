import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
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
    final runtime = RuntimeDiagnostics.instance;
    final memoryKey = sha256
        .convert(utf8.encode(
            '${user.serverId.val}:${user.id.val}:${user.serverUrl.val}:${user.token.val}:$parentPath:${object.name}:${object.thumb}:$fallbackUrl'))
        .toString();
    if (enabled) runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_sample);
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
    final videoFallback = supportsPlatformChannel(
                PlatformCapability.videoThumbnails) &&
            enabled &&
            parentPath != null &&
            (PreviewHelper.isVideo(object.name ?? '') ||
                (PreviewHelper.isImage(object.name ?? '') &&
                    VideoThumbnailCache.instance.imageStoreEnabled))
        ? _VideoFrameThumbnail(
            key: ValueKey(
                '${VideoThumbnailCache.identityFor(parentPath!, object)}:${identityHashCode(object)}'),
            object: object,
            memoryKey: memoryKey,
            path: parentPath!,
            size: size,
            fallback: fallback)
        : fallback;
    if (enabled && (request != null || fallbackRequest != null))
      runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_resolvable);
    if (request == null && fallbackRequest == null) {
      if (enabled && videoFallback is Icon)
        runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_icon);
      return videoFallback;
    }
    final pixels =
        (size * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 384);
    Widget image(MediaRequest source, Widget error) => CachedNetworkImage(
          key: ValueKey('${source.cacheKey}:${identityHashCode(object)}'),
          imageUrl: source.url,
          httpHeaders: source.headers,
          cacheKey: source.cacheKey,
          memCacheWidth: pixels,
          memCacheHeight: pixels,
          fit: BoxFit.cover,
          imageBuilder: (context, provider) {
            runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_loaded);
            return Image(
                image: ResizeImage.resizeIfNeeded(pixels, pixels, provider),
                fit: BoxFit.cover);
          },
          placeholder: (context, url) =>
              const Center(child: CupertinoActivityIndicator(radius: 8)),
          errorWidget: (context, url, exception) {
            runtime.thumbnail(
                memoryKey,
                error is Icon
                    ? RuntimeEvent.thumbnail_icon
                    : RuntimeEvent.thumbnail_backup);
            return error;
          },
        );
    final backup = PreviewHelper.isImage(object.name ?? '') &&
            VideoThumbnailCache.instance.imageStoreEnabled &&
            parentPath != null
        ? _ImageFallbackThumbnail(
            object: object,
            path: parentPath!,
            size: size,
            fallback:
                fallbackRequest == null || fallbackRequest.url == request?.url
                    ? fallback
                    : image(fallbackRequest, fallback))
        : fallbackRequest == null || fallbackRequest.url == request?.url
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
  final Object memoryKey;
  final double size;
  final Widget fallback;
  const _VideoFrameThumbnail(
      {super.key,
      required this.object,
      required this.path,
      required this.memoryKey,
      required this.size,
      required this.fallback});
  @override
  State<_VideoFrameThumbnail> createState() => _VideoFrameThumbnailState();
}

class _VideoFrameThumbnailState extends State<_VideoFrameThumbnail> {
  late final Future<String?> _frame =
      PreviewHelper.isImage(widget.object.name ?? '')
          ? VideoThumbnailCache.instance
              .imageForObject(widget.path, widget.object)
          : VideoThumbnailCache.instance.forObject(widget.path, widget.object);
  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _frame,
        builder: (context, snapshot) {
          if (snapshot.data == null) {
            if (snapshot.connectionState == ConnectionState.done) {
              RuntimeDiagnostics.instance
                  .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_icon);
            }
            return widget.fallback;
          }
          RuntimeDiagnostics.instance
              .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_resolvable);
          return Image.file(File(snapshot.data!),
              width: widget.size,
              height: widget.size,
              fit: BoxFit.cover,
              cacheWidth: (widget.size * MediaQuery.devicePixelRatioOf(context))
                  .round()
                  .clamp(1, 384),
              cacheHeight:
                  (widget.size * MediaQuery.devicePixelRatioOf(context))
                      .round()
                      .clamp(1, 384),
              frameBuilder: (context, child, frame, synchronous) {
            if (frame != null)
              RuntimeDiagnostics.instance
                  .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_loaded);
            return child;
          }, errorBuilder: (_, __, ___) {
            RuntimeDiagnostics.instance
                .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_icon);
            return widget.fallback;
          });
        },
      );
}

class _ImageFallbackThumbnail extends StatelessWidget {
  const _ImageFallbackThumbnail(
      {required this.object,
      required this.path,
      required this.size,
      required this.fallback});
  final ObjectModel object;
  final String path;
  final double size;
  final Widget fallback;
  @override
  Widget build(BuildContext context) => _VideoFrameThumbnail(
      key: ValueKey(
          'nas-image:${VideoThumbnailCache.identityFor(path, object)}'),
      object: object,
      path: path,
      memoryKey: VideoThumbnailCache.identityFor(path, object),
      size: size,
      fallback: fallback);
}
