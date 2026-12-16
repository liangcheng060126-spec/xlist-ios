import 'dart:convert';
import 'dart:math' as math;

enum PlaybackGestureAction { none, brightness, volume, playlist }

extension PlaybackGestureLabel on PlaybackGestureAction {
  String get label => const ['关闭', '亮度', '音量', '切换视频'][index];
}

class PlaybackGestures {
  final bool enabled, horizontalSeek, reverse;
  final PlaybackGestureAction left, center, right;
  final double sensitivity;
  const PlaybackGestures({
    this.enabled = true,
    this.horizontalSeek = true,
    this.reverse = false,
    this.left = PlaybackGestureAction.brightness,
    this.center = PlaybackGestureAction.playlist,
    this.right = PlaybackGestureAction.volume,
    this.sensitivity = 1,
  });

  factory PlaybackGestures.decode(String value) {
    try {
      final data = jsonDecode(value);
      if (data is! Map) return const PlaybackGestures();
      PlaybackGestureAction action(
              String key, PlaybackGestureAction fallback) =>
          PlaybackGestureAction.values
              .firstWhere((a) => a.name == data[key], orElse: () => fallback);
      final gain = data['sensitivity'];
      return PlaybackGestures(
        enabled: data['enabled'] is bool ? data['enabled'] : true,
        horizontalSeek:
            data['horizontalSeek'] is bool ? data['horizontalSeek'] : true,
        reverse: data['reverse'] == true,
        left: action('left', PlaybackGestureAction.brightness),
        center: action('center', PlaybackGestureAction.playlist),
        right: action('right', PlaybackGestureAction.volume),
        sensitivity:
            gain is num && gain.isFinite ? gain.toDouble().clamp(.5, 2) : 1,
      );
    } catch (_) {
      return const PlaybackGestures();
    }
  }

  String encode() => jsonEncode({
        'enabled': enabled,
        'horizontalSeek': horizontalSeek,
        'reverse': reverse,
        'left': left.name,
        'center': center.name,
        'right': right.name,
        'sensitivity': sensitivity,
      });

  PlaybackGestures copyWith(
          {bool? enabled,
          bool? horizontalSeek,
          bool? reverse,
          PlaybackGestureAction? left,
          PlaybackGestureAction? center,
          PlaybackGestureAction? right,
          double? sensitivity}) =>
      PlaybackGestures(
          enabled: enabled ?? this.enabled,
          horizontalSeek: horizontalSeek ?? this.horizontalSeek,
          reverse: reverse ?? this.reverse,
          left: left ?? this.left,
          center: center ?? this.center,
          right: right ?? this.right,
          sensitivity: sensitivity ?? this.sensitivity);

  PlaybackGestureAction actionAt(double localX, double width) {
    if (!enabled || width <= 0) return PlaybackGestureAction.none;
    final fraction = (localX / width).clamp(0, 1);
    return fraction < 1 / 3
        ? left
        : fraction < 2 / 3
            ? center
            : right;
  }

  double level(double initial, double deltaY, double height) =>
      (initial - deltaY / math.max(80, height * .7) * sensitivity).clamp(0, 1);

  int switchDirection(double deltaY, double height) {
    if (deltaY.abs() < math.max(48, math.min(100, height * .18)) / sensitivity)
      return 0;
    return (deltaY < 0 ? 1 : -1) * (reverse ? -1 : 1);
  }
}
