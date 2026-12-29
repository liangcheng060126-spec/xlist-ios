import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'dart:convert';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'diagnostic_log.dart';
import 'runtime_diagnostics.dart';

enum _Engine { sampleBuffer, avPlayer }

/// One route owns the native handoff; callbacks must match both route and source.
class PictureInPictureSession {
  static const channel = CapabilityMethodChannel('io.xlist/picture_in_picture');
  static PictureInPictureSession? _owner;
  static int _serial = 0;
  final String id = '${DateTime.now().microsecondsSinceEpoch}:${_serial++}';
  final Future<void> Function() play, pause;
  final int Function()? generation;
  final Future<void> Function(int positionMs, bool playing, String reason)?
      restore, sampleEnded;
  final int Function()? currentPositionMs;
  final bool Function()? isPlaying;
  final void Function(String reason)? failureNotice;
  final presenting = false.obs;
  final supported = false.obs;
  bool _disposed = false, _entering = false, _returning = false;
  _Engine? _engine;
  int _attempt = 0;
  bool _canSample = false, _settled = true, _nativeStarted = false;
  bool _ready = false, _wasPlaying = false;
  bool _failureHandled = false, _noticeSent = false;
  bool get failureReported => _failureHandled;
  void _notifyFailure(String reason) {
    _failureHandled = true;
    if (_disposed || _noticeSent) return;
    _noticeSent = true;
    failureNotice?.call(reason);
  }

  int _sourceGeneration = 0, _positionMs = 0;
  String _lastUpdate = '';
  PictureInPictureSession(
      {required this.play,
      required this.pause,
      this.generation,
      this.restore,
      this.sampleEnded,
      this.currentPositionMs,
      this.isPlaying,
      this.failureNotice});
  bool get ios => supportsIosChannel(PlatformCapability.pictureInPicture);
  bool get nativeOwnsPlayback => ios && _engine == _Engine.avPlayer;
  bool get busy => ios && (_entering || _engine != null);
  bool get keepPlaying => presenting.value || _entering || _engine != null;
  bool get _current =>
      !_disposed &&
      _owner == this &&
      (generation == null || generation!() == _sourceGeneration);

  Map<String, Object> get _identity => {
        'id': id,
        if (ios) ...{'sourceGeneration': _sourceGeneration, 'attempt': _attempt}
      };

  Future<void> attach() async {
    if (!supportsPlatformChannel(PlatformCapability.pictureInPicture)) return;
    _owner = this;
    channel.setMethodCallHandler(_receive);
    try {
      final result = await channel.invokeMethod<Object>(
          'supported', ios ? {'includeEngines': true} : null);
      if (ios && result is Map) {
        _canSample = result['sampleBuffer'] == true;
        supported.value = result['supported'] == true && !_disposed;
      } else {
        _canSample = false;
        supported.value = result == true && !_disposed;
      }
    } on MissingPluginException {
      supported.value = false;
    } on PlatformException {
      supported.value = false;
    }
  }

  Future<void> _receive(MethodCall call) async {
    final data = call.arguments;
    if (_disposed || _owner != this || data is! Map || data['id'] != id) return;
    if (ios &&
        (_settled ||
            !_current ||
            data['sourceGeneration'] != _sourceGeneration ||
            (_canSample || data['attempt'] != null) &&
                data['attempt'] != _attempt ||
            data['engine'] != null && data['engine'] != _engine?.name)) return;
    if (call.method == 'state') {
      final active = data['active'] == true;
      if (active) {
        if (ios && _nativeStarted) return;
        if (!ios) _entering = false;
        _returning = true;
        _nativeStarted = true;
        RuntimeDiagnostics.instance.record(RuntimeEvent.pip_started);
      }
      presenting.value = active;
      DiagnosticLog.instance.record('video.pip_state', {'active': active});
    } else if (ios &&
        call.method == 'completed' &&
        _engine == _Engine.sampleBuffer) {
      await _settle(data, 'completed');
    } else if (ios && {'closed', 'restore', 'error'}.contains(call.method)) {
      final reason = call.method == 'error'
          ? data['reason'] as String? ?? 'PIP_START_FAILED'
          : call.method;
      await _settle(data, reason);
    } else if (call.method == 'closed') {
      _entering = false;
      _returning = true;
      presenting.value = false;
      await _control(pause);
      RuntimeDiagnostics.instance.record(RuntimeEvent.pip_closed);
    } else if (call.method == 'control' && !ios) {
      if (data['command'] == 'play') await _control(play);
      if (data['command'] == 'pause') await _control(pause);
    }
  }

  Future<void> _settle(Map data, String reason) async {
    if (_settled) return;
    _settled = true;
    final completed = reason == 'completed' && _engine == _Engine.sampleBuffer;
    final failed = !completed && reason != 'closed' && reason != 'restore';
    if (failed) _failureHandled = true;
    final position = failed && !_nativeStarted
        ? _positionMs
        : (data['positionMs'] as num?)?.toInt() ?? _positionMs;
    final playing = reason == 'closed'
        ? false
        : failed && !_nativeStarted
            ? _wasPlaying
            : data['playing'] == true;
    if (completed) {
      // Playlist changes require the sample handoff to be fully released.
      _releaseHandoff();
      DiagnosticLog.instance.record('video.pip_completed');
    } else {
      RuntimeDiagnostics.instance.record(reason == 'closed'
          ? RuntimeEvent.pip_closed
          : reason == 'restore'
              ? RuntimeEvent.pip_restored
              : _unsupported(reason)
                  ? RuntimeEvent.pip_unsupported
                  : RuntimeEvent.pip_failed);
    }
    try {
      if (!_current) return;
      if (completed) {
        await sampleEnded?.call(position, false, reason);
      } else if (_engine == _Engine.sampleBuffer) {
        // The controller handles active failures with the live playback intent.
        if (reason == 'closed') {
          try {
            await pause();
          } finally {
            if (_current) await sampleEnded?.call(position, false, reason);
          }
        } else if (!failed || _nativeStarted || reason == 'PIP_DECODE_FAILED') {
          await sampleEnded?.call(position, playing, reason);
        }
      } else {
        await restore?.call(position, playing, reason);
      }
    } catch (error) {
      DiagnosticLog.instance.record(
          'video.pip_restore_error', {'failure': classifyFailure(error).name});
      _notifyFailure('PIP_RESTORE_FAILED');
    } finally {
      if (!completed) _releaseHandoff();
    }
    if (failed && !_disposed) _notifyFailure(reason);
  }

  void _releaseHandoff() {
    _engine = null;
    _returning = true;
    presenting.value = false;
  }

  static bool _unsupported(String reason) => const {
        'UNSUPPORTED_FORMAT',
        'AUTH_HLS_UNSUPPORTED',
        'PIP_UNSUPPORTED',
        'NO_VIDEO_TRACK'
      }.contains(reason);
  static String reasonText(String reason) =>
      const {
        'AUTH_HLS_UNSUPPORTED': '此 HLS 视频需要鉴权，暂不支持系统小窗',
        'UNSUPPORTED_FORMAT': '此视频格式暂不支持系统小窗',
        'NO_VIDEO_TRACK': '纯音频文件无法使用视频小窗',
        'PIP_UNSUPPORTED': '当前设备不支持系统小窗',
        'TIMEOUT': '小窗准备超时，已恢复应用内播放',
        'PIP_RESTORE_FAILED': '无法恢复应用内播放，请重试',
      }[reason] ??
      '无法进入系统小窗，已恢复应用内播放';
  Future<void> _control(Future<void> Function() action) async {
    try {
      if (!_disposed) await action();
    } catch (error) {
      DiagnosticLog.instance.record(
          'video.pip_control_error', {'failure': classifyFailure(error).name});
    }
  }

  Future<void> update(
      {required bool ready, required bool playing, Size? size}) async {
    _ready = ready;
    if (_disposed || _owner != this || !supported.value) return;
    final data = {
      'id': id,
      if (ios) 'sourceGeneration': generation?.call() ?? 0,
      'ready': ready,
      'playing': playing,
      'width': size?.width.round() ?? 16,
      'height': size?.height.round() ?? 9
    };
    final encoded = jsonEncode(data);
    if (encoded == _lastUpdate) return;
    _lastUpdate = encoded;
    try {
      await channel.invokeMethod<void>('update', data);
    } on PlatformException {
      _lastUpdate = '';
    } on MissingPluginException {
      supported.value = false;
    }
  }

  Future<void> enter(
      {Rect? source,
      double pixelRatio = 1,
      String? url,
      Map<String, String> headers = const {},
      int? playerId,
      bool hasFirstFrame = false,
      int durationMs = 0,
      double speed = 1,
      int positionMs = 0,
      bool playing = false,
      String? localAccessId}) async {
    if (busy) return;
    _failureHandled = false;
    _noticeSent = false;
    if (_disposed || _owner != this || !supported.value) {
      RuntimeDiagnostics.instance.record(RuntimeEvent.pip_unsupported);
      throw StateError('当前设备不支持系统小窗播放');
    }
    if (!_ready) throw StateError('请等待视频加载完成后重试');
    if (keepPlaying) return;
    _sourceGeneration = generation?.call() ?? 0;
    _positionMs = positionMs;
    _wasPlaying = playing;
    _entering = true;
    if (ios) {
      // A paused, prepared player may already have a native snapshot before
      // Dart receives rendering_start. The subscriber verifies actual frames.
      _engine = _canSample && playerId != null
          ? _Engine.sampleBuffer
          : _Engine.avPlayer;
      ++_attempt;
    }
    _settled = !ios;
    _nativeStarted = false;
    if (!ios) presenting.value = true;
    RuntimeDiagnostics.instance.record(RuntimeEvent.pip_attempt);
    Future<Object?> request() => channel.invokeMethod<Object>('enter', {
          ..._identity,
          if (ios) ...{
            'engine': _engine!.name,
            'playerId': playerId,
            'hasFirstFrame': hasFirstFrame,
            'durationMs': durationMs,
            'speed': speed,
            'url': url,
            'headers': headers,
            'positionMs': _positionMs,
            'playing': _wasPlaying,
            if (localAccessId != null) 'localAccessId': localAccessId
          },
          if (source != null)
            'rect': [source.left, source.top, source.right, source.bottom]
                .map((value) => ios ? value : (value * pixelRatio).round())
                .toList(),
        }).timeout(const Duration(seconds: 14));

    try {
      final frame = WidgetsBinding.instance.endOfFrame;
      if (nativeOwnsPlayback) await pause();
      await (ios ? frame.timeout(const Duration(seconds: 2)) : frame);
      if (_disposed || ios && (!_current || _settled)) return;
      Object? entered;
      try {
        entered = await request();
      } on PlatformException catch (error) {
        if (_engine != _Engine.sampleBuffer ||
            error.code != 'PIP_USE_AVPLAYER' ||
            _nativeStarted ||
            _settled ||
            !_current) rethrow;
        // Native has already torn down the sample attempt. Snapshot the live
        // position immediately before the only permitted AVPlayer handoff.
        _positionMs = currentPositionMs?.call() ?? _positionMs;
        _wasPlaying = isPlaying?.call() ?? _wasPlaying;
        _engine = _Engine.avPlayer;
        ++_attempt;
        await pause();
        if (!_current || _settled) return;
        entered = await request();
      }
      if (_disposed || ios && _settled) return;
      if (ios && !_current) {
        await channel.invokeMethod<void>('detach', _identity);
        return;
      }
      if (entered != true && (!ios || entered != _engine?.name)) {
        throw StateError('无法进入小窗，请检查系统画中画权限');
      }
      if (ios && entered is String && !_nativeStarted) {
        _nativeStarted = true;
        presenting.value = true;
        RuntimeDiagnostics.instance.record(RuntimeEvent.pip_started);
      }
      _returning = true;
      DiagnosticLog.instance.record('video.pip_enter');
    } catch (error) {
      if (ios && !_disposed) {
        _failureHandled = true;
        if (!_settled) {
          try {
            await channel.invokeMethod<void>('detach', _identity);
          } catch (_) {}
          await _settle(
              {},
              error is PlatformException
                  ? error.code
                  : error is TimeoutException
                      ? 'TIMEOUT'
                      : 'PIP_START_FAILED');
        }
      }
      if (!_disposed) presenting.value = false;
      rethrow;
    } finally {
      _entering = false;
      if (ios && !_current) {
        _settled = true;
        _engine = null;
        presenting.value = false;
      }
    }
  }

  bool consumeReturn() {
    final value = _returning || keepPlaying;
    _returning = false;
    return value;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    final detachAttempt = busy;
    _disposed = true;
    _settled = true;
    _engine = null;
    _entering = false;
    presenting.value = false;
    if (_owner == this) {
      _owner = null;
      channel.setMethodCallHandler(null);
    } else if (!detachAttempt) {
      return;
    }
    try {
      await channel.invokeMethod<void>('detach', _identity);
    } on PlatformException {
      /* The native route may already be gone. */
    } on MissingPluginException {
      /* Tests without a registered native adapter. */
    }
  }
}
