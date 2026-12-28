import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'dart:convert';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'diagnostic_log.dart';

/// A video route owns its PiP callbacks; stale routes cannot control a new player.
class PictureInPictureSession {
  static const channel = CapabilityMethodChannel('io.xlist/picture_in_picture');
  static PictureInPictureSession? _owner;
  static int _serial = 0;
  final String id = '${DateTime.now().microsecondsSinceEpoch}:${_serial++}';
  final Future<void> Function() play, pause;
  final presenting = false.obs;
  final supported = false.obs;
  bool _disposed = false, _entering = false, _returning = false;
  bool _ready = false;
  String _lastUpdate = '';

  PictureInPictureSession({required this.play, required this.pause});
  bool get keepPlaying => presenting.value || _entering;

  Future<void> attach() async {
    if (!supportsAndroidChannel(PlatformCapability.pictureInPicture)) return;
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
    if (_disposed || _owner != this || (call.arguments as Map?)?['id'] != id)
      return;
    final data = call.arguments as Map;
    if (call.method == 'state') {
      final active = data['active'] == true;
      if (active) {
        _entering = false;
        _returning = true;
      }
      presenting.value = active;
      DiagnosticLog.instance.record('video.pip_state', {'active': active});
    } else if (call.method == 'closed') {
      _entering = false;
      _returning = true;
      presenting.value = false;
      await _control(pause);
      DiagnosticLog.instance.record('video.pip_closed');
    } else if (call.method == 'control') {
      if (data['command'] == 'play') await _control(play);
      if (data['command'] == 'pause') await _control(pause);
    }
  }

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

  Future<void> enter({Rect? source, double pixelRatio = 1}) async {
    if (_disposed || _owner != this || !supported.value)
      throw StateError('当前设备不支持系统小窗播放');
    if (!_ready) throw StateError('请等待视频加载完成后重试');
    if (_entering || presenting.value) return;
    _entering = true;
    presenting.value = true;
    try {
      // Let Flutter remove controls and expand the existing texture first.
      await WidgetsBinding.instance.endOfFrame;
      if (_disposed) return;
      final entered = await channel.invokeMethod<bool>('enter', {
        'id': id,
        if (source != null)
          'rect': [source.left, source.top, source.right, source.bottom]
              .map((value) => (value * pixelRatio).round())
              .toList()
      });
      if (entered != true) throw StateError('无法进入小窗，请检查系统画中画权限');
      _returning = true;
      DiagnosticLog.instance.record('video.pip_enter');
    } catch (_) {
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
    if (_owner != this) return;
    _owner = null;
    channel.setMethodCallHandler(null);
    try {
      await channel.invokeMethod<void>('detach', {'id': id});
    } on PlatformException {
      /* Activity may already be gone. */
    } on MissingPluginException {/* Non-Android tests and previews. */}
  }
}
