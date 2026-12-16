import 'package:fijkplayer/fijkplayer.dart';

/// All play entry points, including notification controls, share this gate.
class ForegroundVideoPlayer extends FijkPlayer {
  ForegroundVideoPlayer({required this.beforeStart});
  final Future<bool> Function() beforeStart;
  Future<void>? _starting;
  bool _playRequested = false;

  @override
  Future<void> start() {
    // Play, pause and play again share a single foreground restore.
    _playRequested = true;
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  @override
  Future<void> pause() {
    _playRequested = false;
    // During reset the native player is idle and would reject pause().
    if (_starting != null && !isPlayable()) return Future<void>.value();
    return super.pause();
  }

  @override
  Future<void> release() {
    _playRequested = false;
    return super.release();
  }

  Future<void> _start() async {
    if (await beforeStart() && _playRequested) await super.start();
  }
}
