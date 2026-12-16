import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:xlist/components/folder_drag_animation.dart';
import 'package:xlist/services/diagnostic_log.dart';

class FolderDragData {
  FolderDragData(this.scope, this.name);
  final String scope;
  final String name;
  Rect? destination;
}

/// Dropping changes display order inside a directory, never remote file paths.
class FolderDragTile extends StatefulWidget {
  const FolderDragTile(
      {super.key,
      required this.scope,
      required this.name,
      required this.onMove,
      required this.child});
  final String scope;
  final String name;
  final void Function(String from, String to) onMove;
  final Widget child;
  @override
  State<FolderDragTile> createState() => _FolderDragTileState();
}

class _FolderDragTileState extends State<FolderDragTile>
    with SingleTickerProviderStateMixin {
  final _tileKey = GlobalKey();
  late final Ticker _scrollTicker;
  ScrollPosition? _position;
  double _velocity = 0;
  Duration _lastFrame = Duration.zero;
  Offset? _lastPointerPosition;
  bool _dragging = false;
  Offset _grabPoint = Offset.zero;
  FolderDragData? _session;
  double _compact = 0;

  @override
  void initState() {
    super.initState();
    _scrollTicker = createTicker(_scrollFrame);
  }

  void _stop() {
    _dragging = false;
    _scrollTicker.stop();
    _lastFrame = Duration.zero;
    _velocity = 0;
    _position = null;
    _lastPointerPosition = null;
  }

  void _scrollFrame(Duration elapsed) {
    final seconds =
        ((elapsed - _lastFrame).inMicroseconds / 1000000).clamp(0.0, 0.032);
    _lastFrame = elapsed;
    final position = _position;
    if (position == null ||
        !position.hasContentDimensions ||
        !position.hasPixels) return;
    final next = (position.pixels + _velocity * seconds)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (next != position.pixels) position.jumpTo(next);
  }

  void _dragUpdate(DragUpdateDetails details) {
    // The first immediate-drag update may still contain the pointer-down
    // position. Edge scrolling must follow the latest actual pointer move.
    _updateScroll(_lastPointerPosition ?? details.globalPosition);
  }

  Rect get _rect {
    final box = _tileKey.currentContext!.findRenderObject() as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _finish(DraggableDetails details) {
    final rect = _rect;
    final target = details.wasAccepted ? _session?.destination ?? rect : rect;
    final iconSize = folderDragIconSize(rect.size);
    final size = Size.lerp(rect.size, Size.square(iconSize), _compact)!;
    final offset = Offset.lerp(
        -_grabPoint, Offset(-iconSize / 2, -iconSize / 2), _compact)!;
    showFolderDragRelease(context,
        from: (details.offset + offset) & size,
        to: target,
        originalSize: rect.size,
        compact: _compact,
        child: widget.child);
    DiagnosticLog.instance
        .record('folder.drag_end', {'accepted': details.wasAccepted});
    _stop();
  }

  void _updateScroll(Offset globalPosition) {
    final scrollable = Scrollable.maybeOf(context);
    final box = scrollable?.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final y = box.globalToLocal(globalPosition).dy;
    final edge = (box.size.height * .15).clamp(48.0, 88.0);
    final proximity = y < edge
        ? -((edge - y) / edge).clamp(0.0, 1.0)
        : y > box.size.height - edge
            ? ((y - box.size.height + edge) / edge).clamp(0.0, 1.0)
            : 0.0;
    // Frame-synchronised speed ramps up as the finger approaches an edge.
    _velocity = 850 * proximity * proximity.abs();
    _position = scrollable?.position;
    if (_velocity == 0) {
      _scrollTicker.stop();
      _lastFrame = Duration.zero;
    } else if (!_scrollTicker.isActive) {
      _scrollTicker.start();
    }
  }

  @override
  void dispose() {
    _stop();
    _scrollTicker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
      key: _tileKey,
      onPointerDown: (event) {
        _lastPointerPosition = event.position;
        _grabPoint = event.position - _rect.topLeft;
      },
      onPointerMove: (event) {
        _lastPointerPosition = event.position;
        if (_dragging) _updateScroll(event.position);
      },
      child: DragTarget<FolderDragData>(
        onWillAcceptWithDetails: (details) =>
            details.data.scope == widget.scope &&
            details.data.name != widget.name,
        onAcceptWithDetails: (details) {
          details.data.destination = _rect;
          widget.onMove(details.data.name, widget.name);
        },
        builder: (context, candidates, rejected) {
          final data = FolderDragData(widget.scope, widget.name);
          return AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                color: Theme.of(context)
                    .primaryColor
                    .withOpacity(candidates.isEmpty ? 0.025 : 0.10),
                border: Border.all(
                    color: candidates.isEmpty
                        ? Theme.of(context).primaryColor.withOpacity(0.16)
                        : Theme.of(context).primaryColor.withOpacity(0.75),
                    width: 1.2)),
            child: Draggable<FolderDragData>(
              data: data,
              dragAnchorStrategy: pointerDragAnchorStrategy,
              hitTestBehavior: HitTestBehavior.opaque,
              maxSimultaneousDrags: 1,
              onDragStarted: () {
                _dragging = true;
                _session = data;
                _compact = 0;
                DiagnosticLog.instance.record('folder.drag_start');
                HapticFeedback.selectionClick();
                final position = _lastPointerPosition;
                if (position != null) _updateScroll(position);
              },
              onDragUpdate: _dragUpdate,
              onDragEnd: _finish,
              feedback: Builder(builder: (context) {
                return FolderDragFeedback(
                    originalSize: _rect.size,
                    grabPoint: _grabPoint,
                    onProgress: (value) => _compact = value,
                    child: widget.child);
              }),
              childWhenDragging: Opacity(
                  opacity: .22, child: RepaintBoundary(child: widget.child)),
              child: Semantics(
                  hint: '拖动改变文件夹顺序',
                  child: RepaintBoundary(child: widget.child)),
            ),
          );
        },
      ));
}
