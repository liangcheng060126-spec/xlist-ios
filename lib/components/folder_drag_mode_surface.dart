import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Marks content that must never be mistaken for an empty-space gesture.
class DragInteractionBlocker extends SingleChildRenderObjectWidget {
  const DragInteractionBlocker({super.key, required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _DragInteractionBlocker();
}

class _DragInteractionBlocker extends RenderProxyBox {
  @override
  bool hitTestSelf(Offset position) => true;
}

class FolderDragModeSurface extends StatelessWidget {
  const FolderDragModeSurface(
      {super.key,
      required this.active,
      required this.onActivate,
      required this.onDone,
      required this.child});
  final bool active;
  final VoidCallback onActivate;
  final VoidCallback onDone;
  final Widget child;

  void _longPress(BuildContext context, LongPressStartDetails details) {
    if (active) return;
    final result = HitTestResult();
    RendererBinding.instance
        .hitTestInView(result, details.globalPosition, View.of(context).viewId);
    if (result.path.any((entry) => entry.target is _DragInteractionBlocker))
      return;
    onActivate();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !active,
        onPopInvoked: (didPop) {
          if (!didPop && active) onDone();
        },
        child: Column(children: [
          if (active)
            Material(
              color: Theme.of(context).primaryColor.withOpacity(0.09),
              child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 4),
                  child: Row(children: [
                    const Icon(Icons.drag_indicator, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(
                        child: Text('拖动模式 · 拖动文件夹调整顺序',
                            style: TextStyle(fontSize: 13))),
                    TextButton(onPressed: onDone, child: const Text('完成')),
                  ])),
            ),
          Expanded(
              key: const ValueKey('folder-drag-content'),
              child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPressStart:
                      active ? null : (details) => _longPress(context, details),
                  child: child)),
        ]),
      );
}
