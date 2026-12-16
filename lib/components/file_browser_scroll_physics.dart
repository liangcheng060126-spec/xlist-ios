import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Preserve platform edge/refresh behaviour while keeping fast flings readable.
class FileBrowserScrollPhysics extends ScrollPhysics {
  const FileBrowserScrollPhysics({super.parent});

  static const double cacheExtent = 600;

  @override
  FileBrowserScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      FileBrowserScrollPhysics(parent: buildParent(ancestor));

  @override
  double get maxFlingVelocity => 2200;

  @override
  double carriedMomentum(double existingVelocity) => 0;

  @override
  Simulation? createBallisticSimulation(
          ScrollMetrics position, double velocity) =>
      super.createBallisticSimulation(position,
          velocity.clamp(-maxFlingVelocity, maxFlingVelocity).toDouble());
}
