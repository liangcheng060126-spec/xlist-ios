import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/storages/user_storage.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/common/platform_features.dart';

const _waiting = Center(child: CupertinoActivityIndicator(radius: 8));

/// Slivers may retain a cache extent outside the viewport. Release heavy work
/// there too; the next visible frame acquires a fresh consumer automatically.
mixin ThumbnailViewportState<T extends StatefulWidget> on State<T> {
  ScrollPosition? _thumbnailPosition;
  bool thumbnailInViewport = true;
  bool _visibilityScheduled = false;

  void thumbnailVisibilityChanged(bool visible) {}

  void _checkThumbnailVisibility() {
    if (_visibilityScheduled) return;
    _visibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityScheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
      if (box is! RenderBox ||
          viewport is! RenderBox ||
          !box.hasSize ||
          !viewport.hasSize) return;
      final visible = (box.localToGlobal(Offset.zero) & box.size)
          .overlaps(viewport.localToGlobal(Offset.zero) & viewport.size);
      if (visible != thumbnailInViewport) {
        setState(() {
          thumbnailInViewport = visible;
          thumbnailVisibilityChanged(visible);
        });
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (_thumbnailPosition != position) {
      _thumbnailPosition?.removeListener(_checkThumbnailVisibility);
      _thumbnailPosition = position;
      position?.addListener(_checkThumbnailVisibility);
    }
    _checkThumbnailVisibility();
  }

  @override
  void dispose() {
    _thumbnailPosition?.removeListener(_checkThumbnailVisibility);
    super.dispose();
  }
}

/// One request policy for lists, grids and cover views.
class ObjectThumbnail extends StatefulWidget {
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
  State<ObjectThumbnail> createState() => _ObjectThumbnailState();
}

class _ObjectThumbnailState extends State<ObjectThumbnail> {
  final _listeners = <VoidCallback>[];
  @override
  void initState() {
    super.initState();
    _listeners.add(GetStorage('UserStorage').listen(() {
      if (mounted) setState(() {});
    }));
    if (Get.isRegistered<PreferencesStorage>()) {
      _listeners
          .add(GetStorage('PreferencesStorage').listenKey('isShowPreview', (_) {
        if (mounted) setState(() {});
      }));
    }
  }

  @override
  void dispose() {
    for (final remove in _listeners) {
      remove();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final object = widget.object, size = widget.size;
    final user = Get.find<UserStorage>();
    final runtime = RuntimeDiagnostics.instance;
    final enabled = widget.enabled &&
        (!Get.isRegistered<PreferencesStorage>() ||
            Get.find<PreferencesStorage>().isShowPreview.val);
    final memoryKey = sha256
        .convert(utf8.encode(
            '${VideoThumbnailCache.identityFor(widget.parentPath ?? '', object)}|${object.thumb}|${widget.fallbackUrl}'))
        .toString();
    if (enabled) runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_sample);
    MediaRequest? resolve(String? value) => enabled
        ? MediaRequest.resolve(value,
            serverUrl: user.serverUrl.val,
            token: user.token.val,
            account: '${user.serverId.val}:${user.id.val}',
            provider: object.provider)
        : null;
    final icon = Icon(FileType.getIcon(object.type ?? 0, object.name ?? ''),
        size: size, color: Theme.of(context).primaryColor);
    final iosImage = supportsIosChannel(PlatformCapability.videoThumbnails) &&
        PreviewHelper.isImage(object.name ?? '') &&
        object.isDir != true;
    final pixels =
        (size * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 480);
    Widget frame({Widget? error}) => enabled &&
            widget.parentPath != null &&
            supportsPlatformChannel(PlatformCapability.videoThumbnails) &&
            (PreviewHelper.isVideo(object.name ?? '') ||
                (PreviewHelper.isImage(object.name ?? '') &&
                    VideoThumbnailCache.instance.imageThumbnailEnabled))
        ? _VideoFrameThumbnail(
            key: ValueKey(memoryKey),
            object: object,
            memoryKey: memoryKey,
            path: widget.parentPath!,
            size: size,
            fallback: error ?? icon)
        : icon;
    Widget image(MediaRequest source, Widget error) => CachedNetworkImage(
        key: ValueKey(source.cacheKey),
        imageUrl: source.url,
        httpHeaders: source.headers,
        cacheKey: source.cacheKey,
        memCacheWidth: pixels,
        memCacheHeight: pixels,
        fit: BoxFit.cover,
        imageBuilder: (context, provider) => Image(
            image: ResizeImage.resizeIfNeeded(pixels, pixels, provider),
            fit: BoxFit.cover,
            frameBuilder: (context, child, frame, synchronous) {
              if (frame != null)
                runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_loaded);
              return child;
            }),
        placeholder: (_, __) => _waiting,
        errorWidget: (_, __, ___) {
          runtime.thumbnail(
              memoryKey,
              error is Icon
                  ? RuntimeEvent.thumbnail_icon
                  : RuntimeEvent.thumbnail_backup);
          return error;
        });
    final thumb = resolve(object.thumb);
    if (iosImage) {
      if (thumb != null) {
        runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_resolvable);
      }
      // Even a distinct signed thumb can redirect to a full original. Every
      // iOS image URL must pass the bounded native download/ImageIO pipeline.
      final backup = frame();
      if (!enabled || widget.parentPath == null) return backup;
      return SizedBox.square(
          dimension: size,
          child: _CachedImageThumbnail(
              key: ValueKey(memoryKey),
              path: widget.parentPath!,
              object: object,
              memoryKey: memoryKey,
              size: size,
              fallback: backup));
    }
    final fallbackRequest = resolve(widget.fallbackUrl);
    final native = frame();
    final androidNasImage =
        supportsAndroidChannel(PlatformCapability.videoThumbnails) &&
            PreviewHelper.isImage(object.name ?? '') &&
            VideoThumbnailCache.instance.imageStoreEnabled &&
            widget.parentPath != null;
    final backup = androidNasImage
        ? frame(
            error:
                fallbackRequest == null ? icon : image(fallbackRequest, icon))
        : fallbackRequest == null || fallbackRequest.url == thumb?.url
            ? native
            : image(fallbackRequest, native);
    if (thumb != null || fallbackRequest != null) {
      runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_resolvable);
    } else if (native is Icon && enabled) {
      runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_icon);
    }
    return SizedBox.square(
        dimension: size, child: thumb == null ? backup : image(thumb, backup));
  }
}

Widget _fileImage(BuildContext context, String file, double size,
    Object memoryKey, Widget fallback) {
  final pixels =
      (size * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 480);
  return Image.file(File(file),
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: pixels,
      cacheHeight: pixels, frameBuilder: (context, child, frame, synchronous) {
    if (frame != null)
      RuntimeDiagnostics.instance
          .thumbnail(memoryKey, RuntimeEvent.thumbnail_loaded);
    return child;
  }, errorBuilder: (_, __, ___) {
    RuntimeDiagnostics.instance.thumbnail(
        memoryKey,
        fallback is Icon
            ? RuntimeEvent.thumbnail_icon
            : RuntimeEvent.thumbnail_backup);
    return fallback;
  });
}

/// Check the local image-v1 cache before even constructing a network image.
class _CachedImageThumbnail extends StatefulWidget {
  const _CachedImageThumbnail(
      {super.key,
      required this.path,
      required this.object,
      required this.memoryKey,
      required this.size,
      required this.fallback});
  final String path;
  final ObjectModel object;
  final Object memoryKey;
  final double size;
  final Widget fallback;
  @override
  State<_CachedImageThumbnail> createState() => _CachedImageThumbnailState();
}

class _CachedImageThumbnailState extends State<_CachedImageThumbnail> {
  late final _cached = VideoThumbnailCache.instance
      .cachedImageForObject(widget.path, widget.object);
  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
      future: _cached,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return _waiting;
        return snapshot.data == null
            ? widget.fallback
            : _fileImage(context, snapshot.data!, widget.size, widget.memoryKey,
                widget.fallback);
      });
}

class _VideoFrameThumbnail extends StatefulWidget {
  const _VideoFrameThumbnail(
      {super.key,
      required this.object,
      required this.path,
      required this.memoryKey,
      required this.size,
      required this.fallback});
  final ObjectModel object;
  final String path;
  final Object memoryKey;
  final double size;
  final Widget fallback;
  @override
  State<_VideoFrameThumbnail> createState() => _VideoFrameThumbnailState();
}

class _VideoFrameThumbnailState extends State<_VideoFrameThumbnail>
    with ThumbnailViewportState<_VideoFrameThumbnail> {
  LocalThumbnailRequest? _request;
  final _listeners = <VoidCallback>[];
  @override
  void thumbnailVisibilityChanged(bool visible) {
    if (!visible) {
      _request?.cancel();
      _request = null;
    }
  }

  @override
  void initState() {
    super.initState();
    void retire() {
      _request?.cancel();
      _request = null;
      if (mounted) setState(() {});
    }

    _listeners.add(GetStorage('UserStorage').listen(retire));
    if (Get.isRegistered<PreferencesStorage>()) {
      _listeners.add(GetStorage('PreferencesStorage')
          .listenKey('isShowPreview', (_) => retire()));
    }
  }

  @override
  void didUpdateWidget(covariant _VideoFrameThumbnail old) {
    super.didUpdateWidget(old);
    if (old.memoryKey != widget.memoryKey || old.path != widget.path) {
      _request?.cancel();
      _request = null;
    }
  }

  @override
  void dispose() {
    for (final remove in _listeners) {
      remove();
    }
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!thumbnailInViewport) return widget.fallback;
    if (Get.isRegistered<PreferencesStorage>() &&
        !Get.find<PreferencesStorage>().isShowPreview.val) {
      _request?.cancel();
      _request = null;
      return widget.fallback;
    }
    _request ??=
        VideoThumbnailCache.instance.requestObject(widget.path, widget.object);
    return FutureBuilder<String?>(
        future: _request!.future,
        builder: (context, snapshot) {
          // Waiting must never build a fallback which could download an original.
          if (snapshot.connectionState != ConnectionState.done) return _waiting;
          if (snapshot.data == null) {
            RuntimeDiagnostics.instance
                .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_icon);
            return widget.fallback;
          }
          RuntimeDiagnostics.instance
              .thumbnail(widget.memoryKey, RuntimeEvent.thumbnail_resolvable);
          return _fileImage(context, snapshot.data!, widget.size,
              widget.memoryKey, widget.fallback);
        });
  }
}
