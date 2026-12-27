import 'package:flutter/widgets.dart';

/// iPad popovers require a nonempty anchor, even without a laid-out widget.
Rect sharePositionOrigin([BuildContext? context]) {
  final active = context != null && context.mounted ? context : null;
  final render = active?.findRenderObject();
  if (render is RenderBox &&
      render.attached &&
      render.hasSize &&
      !render.size.isEmpty) {
    final rect = render.localToGlobal(Offset.zero) & render.size;
    if (rect.isFinite && !rect.isEmpty) return rect;
  }
  final views = WidgetsBinding.instance.platformDispatcher.views;
  final view = active == null
      ? (views.isEmpty ? null : views.first)
      : View.maybeOf(active);
  final size = view == null
      ? const Size(2, 2)
      : view.physicalSize / view.devicePixelRatio;
  return Rect.fromLTWH(size.width / 2, size.height / 2, 1, 1);
}
