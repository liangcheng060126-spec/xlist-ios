import 'dart:math' as math;
import 'package:flutter/widgets.dart';

enum ComicPageFit { width, screen, fill }

/// Coordinates are relative to the image, not a viewport-sized scroll child.
class ComicPageLayout {
  ComicPageLayout(this.viewport, double aspect)
      : content = Size(viewport.width,
            viewport.width / (aspect.isFinite && aspect > 0 ? aspect : .7));
  final Size viewport, content;
  double get minimum => math.min(1, viewport.height / content.height);
  double get covering => math.max(1, viewport.height / content.height);
  double get maximum => math.max(3, covering * 2);
  double clampScale(double scale) => scale.clamp(minimum, maximum);
  double fit(ComicPageFit mode) => mode == ComicPageFit.screen
      ? minimum
      : mode == ComicPageFit.fill
          ? covering
          : 1;

  Offset clampPosition(Offset position, double scale) {
    final x = math.max(0.0, (content.width * scale - viewport.width) / 2);
    final y = math.max(0.0, (content.height * scale - viewport.height) / 2);
    return Offset(position.dx.clamp(-x, x), position.dy.clamp(-y, y));
  }

  Offset initial(double scale, {bool top = true}) => Offset(0,
      top ? math.max(0.0, (content.height * scale - viewport.height) / 2) : 0);

  Offset zoomAt(
          Offset position, double previous, double next, Offset imagePoint) =>
      clampPosition(
          position +
              (imagePoint - content.center(Offset.zero)) * (previous - next),
          next);

  Offset resizeFrom(ComicPageLayout previous, Offset position,
          double previousScale, double scale) =>
      clampPosition(
          Offset(
              position.dx *
                  content.width *
                  scale /
                  (previous.content.width * previousScale),
              position.dy *
                  content.height *
                  scale /
                  (previous.content.height * previousScale)),
          scale);
}
