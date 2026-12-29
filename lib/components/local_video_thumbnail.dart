import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/components/object_thumbnail.dart'
    show ThumbnailViewportState;

class LocalVideoThumbnail extends StatefulWidget {
  const LocalVideoThumbnail(
      {super.key,
      required this.uri,
      required this.name,
      required this.fileSize,
      required this.modified,
      required this.size,
      this.cache,
      required this.fallback});
  final VideoThumbnailCache? cache;
  final String uri, name;
  final int fileSize, modified;
  final double size;
  final Widget fallback;
  @override
  State<LocalVideoThumbnail> createState() => _LocalVideoThumbnailState();
}

class _LocalVideoThumbnailState extends State<LocalVideoThumbnail>
    with ThumbnailViewportState<LocalVideoThumbnail> {
  Future<String?>? _frame;
  LocalThumbnailRequest? _request;
  VoidCallback? _removeListener;
  bool get enabled =>
      !Get.isRegistered<PreferencesStorage>() ||
      Get.find<PreferencesStorage>().isShowPreview.val;
  String get memoryKey => sha256
      .convert(utf8.encode(
          '${widget.uri}|${widget.name}|${widget.fileSize}|${widget.modified}'))
      .toString();
  void _cancel() {
    _request?.cancel();
    _request = null;
  }

  @override
  void thumbnailVisibilityChanged(bool visible) {
    if (!visible) {
      _cancel();
      _frame = null;
    }
  }

  @override
  void initState() {
    super.initState();
    if (Get.isRegistered<PreferencesStorage>()) {
      _removeListener =
          GetStorage('PreferencesStorage').listenKey('isShowPreview', (_) {
        if (mounted) {
          setState(() {
            if (!enabled) {
              _cancel();
              _frame = null;
            }
          });
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant LocalVideoThumbnail old) {
    super.didUpdateWidget(old);
    if (old.uri != widget.uri ||
        old.fileSize != widget.fileSize ||
        old.modified != widget.modified ||
        old.name != widget.name ||
        old.cache != widget.cache) {
      _cancel();
      _frame = null;
    }
  }

  @override
  void dispose() {
    _removeListener?.call();
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled || !thumbnailInViewport) {
      _cancel();
      _frame = null;
      return widget.fallback;
    }
    final runtime = RuntimeDiagnostics.instance;
    runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_sample);
    _request ??= (widget.cache ?? VideoThumbnailCache.instance).requestLocal(
        uri: widget.uri,
        name: widget.name,
        size: widget.fileSize,
        modified: widget.modified);
    _frame ??= _request!.future;
    return SizedBox.square(
        dimension: widget.size,
        child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: FutureBuilder<String?>(
                future: _frame,
                builder: (context, snapshot) {
                  if (snapshot.data == null) {
                    if (snapshot.connectionState == ConnectionState.done) {
                      runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_icon);
                    }
                    return widget.fallback;
                  }
                  runtime.thumbnail(
                      memoryKey, RuntimeEvent.thumbnail_resolvable);
                  return Image.file(File(snapshot.data!),
                      width: widget.size,
                      height: widget.size,
                      fit: BoxFit.cover,
                      cacheWidth:
                          (widget.size * MediaQuery.devicePixelRatioOf(context))
                              .round(),
                      frameBuilder: (context, child, frame, sync) {
                    if (frame != null) {
                      runtime.thumbnail(
                          memoryKey, RuntimeEvent.thumbnail_loaded);
                    }
                    return child;
                  }, errorBuilder: (_, __, ___) {
                    runtime.thumbnail(memoryKey, RuntimeEvent.thumbnail_icon);
                    return widget.fallback;
                  });
                })));
  }
}
