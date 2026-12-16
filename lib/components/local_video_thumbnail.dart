import 'dart:io';
import 'package:flutter/material.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';

/// Uses local URI + modification metadata, never the currently selected server.
class LocalVideoThumbnail extends StatefulWidget {
  const LocalVideoThumbnail(
      {super.key,
      required this.uri,
      required this.name,
      required this.fileSize,
      required this.modified,
      required this.size,
      required this.fallback});
  final String uri, name;
  final int fileSize, modified;
  final double size;
  final Widget fallback;
  @override
  State<LocalVideoThumbnail> createState() => _LocalVideoThumbnailState();
}

class _LocalVideoThumbnailState extends State<LocalVideoThumbnail> {
  late Future<String?> _frame;
  Future<String?> _load() => VideoThumbnailCache.instance.forLocal(
      uri: widget.uri,
      name: widget.name,
      size: widget.fileSize,
      modified: widget.modified);
  @override
  void initState() {
    super.initState();
    _frame = _load();
  }

  @override
  void didUpdateWidget(covariant LocalVideoThumbnail old) {
    super.didUpdateWidget(old);
    if (old.uri != widget.uri ||
        old.fileSize != widget.fileSize ||
        old.modified != widget.modified ||
        old.name != widget.name) _frame = _load();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
      dimension: widget.size,
      child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: FutureBuilder<String?>(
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
                      errorBuilder: (_, __, ___) => widget.fallback))));
}
