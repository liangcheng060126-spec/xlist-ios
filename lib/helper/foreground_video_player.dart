import 'package:fijkplayer/fijkplayer.dart';

/// All play entry points, including notification controls, share this gate.
class ForegroundVideoPlayer extends FijkPlayer {
  ForegroundVideoPlayer({
    required this.beforeStart,
    this.canStart,
    this.onPause,
    this.onSeek,
    this.onStartError,
  });

  final Future<bool> Function() beforeStart;
  final bool Function()? canStart;

  /// Returns true when the controller handled a pause during reconstruction.
  final bool Function()? onPause;
  final void Function()? onSeek;
  final bool Function(Object error)? onStartError;
  Future<void>? _starting;
  bool _playRequested = false;
  int _generation = 0;

  @override
  Future<void> start() {
    // A background notification must never re-arm an earlier, paused request.
    if (canStart?.call() == false) return Future<void>.value();
    _playRequested = true;
    final generation = _generation;
    return _starting ??= _start(generation).whenComplete(() {
      if (generation == _generation) _starting = null;
    });
  }

  /// A different source or lifecycle must not join an obsolete restore.
  void cancelPendingStart() {
    ++_generation;
    _playRequested = false;
    _starting = null;
  }

  @override
  Future<void> pause() {
    _playRequested = false;
    final preparing = _starting != null && !isPlayable();
    if (onPause?.call() == true || preparing) return Future<void>.value();
    return super.pause();
  }

  Future<void> pauseForBackground() => super.pause();

  @override
  Future<void> seekTo(int msec) {
    onSeek?.call();
    return super.seekTo(msec);
  }

  @override
  Future<void> stop() {
    cancelPendingStart();
    onPause?.call();
    return super.stop();
  }

  @override
  Future<void> release() {
    cancelPendingStart();
    return super.release();
  }

  Future<void> _start(int generation) async {
    if (!await beforeStart() ||
        generation != _generation ||
        !_playRequested ||
        canStart?.call() == false) return;
    try {
      await super.start();
    } catch (error) {
      if (generation != _generation || !_playRequested) return;
      if (onStartError?.call(error) != true) rethrow;
    }
  }
}
