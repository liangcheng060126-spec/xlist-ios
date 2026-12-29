import 'dart:math';

import 'package:flutter/material.dart';

/// FijkSlider is like Slider in Flutter SDK.
/// FijkSlider support [cacheValue] which can be used
/// to show the player's cached buffer.
/// The [colors] is used to make colorful painter to draw the line and circle.
class NewFijkSlider extends StatefulWidget {
  final double value;
  final double cacheValue;

  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback? onChangeCancel;

  final double min;
  final double max;

  final NewFijkSliderColors colors;

  const NewFijkSlider({
    Key? key,
    required this.value,
    required this.onChanged,
    this.cacheValue = 0.0,
    this.onChangeStart,
    this.onChangeCancel,
    required this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.colors = const NewFijkSliderColors(),
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() {
    return _NewFijkSliderState();
  }
}

class _NewFijkSliderState extends State<NewFijkSlider> {
  bool dragging = false;
  double dragValue = 0;
  static const double inset = 12;
  bool get enabled =>
      widget.min.isFinite && widget.max.isFinite && widget.max > widget.min;
  double fraction(double value) => enabled && value.isFinite
      ? ((value - widget.min) / (widget.max - widget.min))
          .clamp(0.0, 1.0)
          .toDouble()
      : 0;
  double valueAt(double x, double width) {
    final track = max(0.0, width - 2 * inset);
    return track == 0
        ? widget.min
        : widget.min +
            ((x - inset) / track).clamp(0.0, 1.0) * (widget.max - widget.min);
  }

  void update(double x, double width) {
    setState(() => dragValue = valueAt(x, width));
    widget.onChanged(dragValue);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
      height: 48,
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: !enabled
                ? null
                : (details) {
                    final value = valueAt(details.localPosition.dx, width);
                    widget.onChangeStart?.call(value);
                    widget.onChanged(value);
                    widget.onChangeEnd(value);
                  },
            onHorizontalDragStart: !enabled
                ? null
                : (details) {
                    dragValue = widget.value;
                    setState(() => dragging = true);
                    widget.onChangeStart?.call(dragValue);
                    update(details.localPosition.dx, width);
                  },
            onHorizontalDragUpdate: !enabled
                ? null
                : (details) => update(details.localPosition.dx, width),
            onHorizontalDragEnd: !enabled
                ? null
                : (_) {
                    setState(() => dragging = false);
                    widget.onChangeEnd(dragValue);
                  },
            onHorizontalDragCancel: () {
              setState(() => dragging = false);
              widget.onChangeCancel?.call();
            },
            child: CustomPaint(
                size: Size(width, 48),
                painter: _SliderPainter(
                    fraction(dragging ? dragValue : widget.value),
                    fraction(widget.cacheValue),
                    dragging,
                    colors: widget.colors)));
      }));
}

/// Colors for the FijkSlider
class NewFijkSliderColors {
  const NewFijkSliderColors({
    this.playedColor = const Color.fromRGBO(255, 0, 0, 0.6),
    this.bufferedColor = const Color.fromRGBO(200, 200, 200, 0.7),
    this.cursorColor = const Color.fromRGBO(255, 0, 0, 0.8),
    this.baselineColor = const Color.fromRGBO(200, 200, 200, 0.5),
  });

  final Color playedColor;
  final Color bufferedColor;
  final Color cursorColor;
  final Color baselineColor;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NewFijkSliderColors &&
          runtimeType == other.runtimeType &&
          hashCode == other.hashCode;

  @override
  int get hashCode =>
      hashValues(playedColor, bufferedColor, cursorColor, baselineColor);
}

class _SliderPainter extends CustomPainter {
  final double v;
  final double cv;

  final bool dragging;
  final Paint pt = Paint();

  final NewFijkSliderColors colors;

  _SliderPainter(this.v, this.cv, this.dragging,
      {this.colors = const NewFijkSliderColors()});

  @override
  void paint(Canvas canvas, Size size) {
    final inset = min(12.0, size.width / 2);
    final track = max(0.0, size.width - inset * 2);
    final y = size.height / 2;
    void line(double from, double to, Color color) {
      pt
        ..color = color
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(from, y), Offset(to, y), pt);
    }

    final value = inset + v * track;
    final cached = inset + cv * track;
    line(inset, inset + track, colors.baselineColor);
    if (cv > 0) line(inset, cached, colors.bufferedColor);
    if (v > 0) line(inset, value, colors.playedColor);
    pt.color = colors.cursorColor;
    canvas.drawCircle(Offset(value, y), dragging ? 12 : 8, pt);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SliderPainter && hashCode == other.hashCode;

  @override
  int get hashCode => hashValues(v, cv, dragging, colors);

  @override
  bool shouldRepaint(_SliderPainter oldDelegate) {
    return hashCode != oldDelegate.hashCode;
  }
}
