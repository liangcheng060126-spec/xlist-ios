import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'dart:convert';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'diagnostic_log.dart';
import 'runtime_diagnostics.dart';

/// One route owns the native handoff; callbacks must match both route and source.
class PictureInPictureSession {
  static const channel = CapabilityMethodChannel('io.xlist/picture_in_picture');
  static PictureInPictureSession? _owner;
  static int _serial = 0;
  final String id = '${DateTime.now().microsecondsSinceEpoch}:${_serial++}';
  final Future<void> Function() play, pause;
  final int Function()? generation;
  final Future<void> Function(int positionMs, bool playing, String reason)?
      restore;
  final void Function(String reason)? failureNotice;
  final presenting = false.obs;
  final supported = false.obs;
  bool _disposed = false, _entering = false, _returning = false;
  bool _handoff = false, _settled = true, _nativeStarted = false;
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
      this.failureNotice});
  bool get ios => supportsIosChannel(PlatformCapability.pictureInPicture);
  bool get nativeOwnsPlayback => ios && _handoff;
  bool get keepPlaying => presenting.value || _entering || _handoff;

  Future<void> attach() async {
    if (!supportsPlatformChannel(PlatformCapability.pictureInPicture)) return;
    _owner = this;
    channel.setMethodCallHandler(_receive);
    try {
      supported.value =
          await channel.invokeMethod<bool>('supported') == true && !_disposed;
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
        (data['sourceGeneration'] != _sourceGeneration ||
            generation != null && generation!() != _sourceGeneration)) return;
    if (call.method == 'state') {
      final active = data['active'] == true;
      if (active) {
        _entering = false;
        _returning = true;
        _nativeStarted = true;
        RuntimeDiagnostics.instance.record(RuntimeEvent.pip_started);
      }
      presenting.value = active;
      DiagnosticLog.instance.record('video.pip_state', {'active': active});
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
    final failed = reason != 'closed' && reason != 'restore';
    if (failed) _failureHandled = true;
    final position = failed && !_nativeStarted
        ? _positionMs
        : (data['positionMs'] as num?)?.toInt() ?? _positionMs;
    final playing = reason == 'closed'
        ? false
        : failed && !_nativeStarted
            ? _wasPlaying
            : data['playing'] == true;
    RuntimeDiagnostics.instance.record(reason == 'closed'
        ? RuntimeEvent.pip_closed
        : reason == 'restore'
            ? RuntimeEvent.pip_restored
            : _unsupported(reason)
                ? RuntimeEvent.pip_unsupported
                : RuntimeEvent.pip_failed);
    try {
      if (!_disposed &&
          (generation == null || generation!() == _sourceGeneration))
        await restore?.call(position, playing, reason);
    } catch (error, stack) {
      DiagnosticLog.instance.error('video.pip_restore_error', error, stack);
      _notifyFailure('PIP_RESTORE_FAILED');
    } finally {
      _handoff = false;
      _entering = false;
      _returning = true;
      presenting.value = false;
    }
    if (failed && !_disposed) _notifyFailure(reason);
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
    } catch (error, stack) {
      DiagnosticLog.instance.error('video.pip_control_error', error, stack);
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
      int positionMs = 0,
      bool playing = false,
      String? localAccessId}) async {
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
    _handoff = ios;
    _settled = !ios;
    _nativeStarted = false;
    if (!ios) presenting.value = true;
    RuntimeDiagnostics.instance.record(RuntimeEvent.pip_attempt);
    try {
      if (ios) await pause();
      await WidgetsBinding.instance.endOfFrame;
      if (_disposed) return;
      final entered = await channel.invokeMethod<bool>('enter', {
        'id': id,
        if (ios) ...{
          'sourceGeneration': _sourceGeneration,
          'url': url,
          'headers': headers,
          'positionMs': positionMs,
          'playing': playing,
          if (localAccessId != null) 'localAccessId': localAccessId
        },
        if (source != null)
          'rect': [source.left, source.top, source.right, source.bottom]
              .map((value) => ios ? value : (value * pixelRatio).round())
              .toList(),
      }).timeout(const Duration(seconds: 14));
      if (entered != true) throw StateError('无法进入小窗，请检查系统画中画权限');
      _returning = true;
      DiagnosticLog.instance.record('video.pip_enter');
    } catch (error) {
      if (ios) {
        _failureHandled = true;
        try {
          await channel.invokeMethod<void>(
              'detach', {'id': id, 'sourceGeneration': _sourceGeneration});
        } catch (_) {}
        await _settle(
            {},
            error is PlatformException
                ? error.code
                : error is TimeoutException
                    ? 'TIMEOUT'
                    : 'PIP_START_FAILED');
      }
      if (!_disposed) presenting.value = false;
      rethrow;
    } finally {
      _entering = false;
    }
  }

  bool consumeReturn() {
    final value = _returning || keepPlaying;
    _returning = false;
    return value;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _handoff = false;
    if (_owner != this) return;
    _owner = null;
    channel.setMethodCallHandler(null);
    try {
      await channel.invokeMethod<void>(
          'detach', {'id': id, if (ios) 'sourceGeneration': _sourceGeneration});
    } on PlatformException {
      /* The native route may already be gone. */
    } on MissingPluginException {
      /* Tests without a registered native adapter. */
    }
  }
}
