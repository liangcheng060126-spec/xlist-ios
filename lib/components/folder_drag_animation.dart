import 'dart:ui' show lerpDouble;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

double folderDragIconSize(Size original) =>
    (original.shortestSide * .70).clamp(32.0, 64.0);

/// Starts at the original card/grab point, then becomes a small folder at the finger.
class FolderDragFeedback extends StatelessWidget {
  const FolderDragFeedback(
      {super.key,
      required this.originalSize,
      required this.grabPoint,
      required this.onProgress,
      required this.child});
  final Size originalSize;
  final Offset grabPoint;
  final ValueChanged<double> onProgress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final iconSize = folderDragIconSize(originalSize);
    return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        builder: (context, compact, _) {
          onProgress(compact);
          return Transform.translate(
              offset: Offset.lerp(
                  -grabPoint, Offset(-iconSize / 2, -iconSize / 2), compact)!,
              child: FolderDragMorph(
                  key: const ValueKey('folder-drag-feedback'),
                  originalSize: originalSize,
                  compact: compact,
                  size:
                      Size.lerp(originalSize, Size.square(iconSize), compact)!,
                  child: child));
        });
  }
}

class FolderDragMorph extends StatelessWidget {
  const FolderDragMorph(
      {super.key,
      required this.originalSize,
      required this.size,
      required this.compact,
      required this.child});
  final Size originalSize, size;
  final double compact;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
      size: size,
      child: Material(
          color: Theme.of(context).colorScheme.surface,
          elevation: lerpDouble(4, 10, compact)!,
          shadowColor: Colors.black26,
          borderRadius: BorderRadius.circular(lerpDouble(24, 18, compact)!),
          clipBehavior: Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            if (compact < 1)
              Opacity(
                  opacity: 1 - compact,
                  child: FittedBox(
                      fit: BoxFit.contain,
                      child: SizedBox.fromSize(
                          size: originalSize,
                          child: RepaintBoundary(child: child)))),
            if (compact > 0)
              Opacity(
                  opacity: compact,
                  child: Center(
                      child: Icon(CupertinoIcons.folder_fill,
                          size: folderDragIconSize(originalSize) * .72,
                          color: Theme.of(context).primaryColor))),
          ])));
}

/// Owns its ticker in the overlay so reordering/removing the source tile cannot
/// interrupt the release animation. No delayed callbacks belong to the tile.
void showFolderDragRelease(BuildContext context,
    {required Rect from,
    required Rect to,
    required Size originalSize,
    required double compact,
    required Widget child}) {
  final overlay = Overlay.of(context);
  final overlayBox = overlay.context.findRenderObject() as RenderBox;
  final origin = overlayBox.localToGlobal(Offset.zero);
  late final OverlayEntry entry;
  entry = OverlayEntry(
      builder: (_) => _FolderDragRelease(
          from: from.shift(-origin),
          to: to.shift(-origin),
          originalSize: originalSize,
          compact: compact,
          child: child,
          onComplete: () {
            entry.remove();
            entry.dispose();
          }));
  overlay.insert(entry);
}

class _FolderDragRelease extends StatefulWidget {
  const _FolderDragRelease(
      {required this.from,
      required this.to,
      required this.originalSize,
      required this.compact,
      required this.child,
      required this.onComplete});
  final Rect from, to;
  final Size originalSize;
  final double compact;
  final Widget child;
  final VoidCallback onComplete;
  @override
  State<_FolderDragRelease> createState() => _FolderDragReleaseState();
}

class _FolderDragReleaseState extends State<_FolderDragRelease>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 220))
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) widget.onComplete();
      })
      ..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_controller.value);
        final rect = Rect.lerp(widget.from, widget.to, t)!;
        return Positioned.fromRect(
            rect: rect,
            child: IgnorePointer(
                child: ExcludeSemantics(
                    child: FolderDragMorph(
                        key: const ValueKey('folder-drag-release'),
                        originalSize: widget.originalSize,
                        size: rect.size,
                        compact: widget.compact * (1 - t),
                        child: widget.child))));
      });
}
