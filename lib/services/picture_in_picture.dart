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
  bool _pausedForNative = false;
  bool _failureHandled = false, _noticeSent = false;
  final _elapsed = Stopwatch();
  Completer<String>? _startSignal;
  int? _lastSource;
  int _renderFailures = 0;
  bool _avPlayerRejected = false;
  String? _fallbackReason;
  _Engine? _initialEngine;
  String _routeReason = 'unknown', _containerHint = 'unknown';
  bool _hasNativeHeaders = false;

  Map<String, String> get _routeDiagnostics => {
        'initialEngine': _initialEngine?.name ?? 'unknown',
        'routeReason': _routeReason,
        'hasNativeHeaders': _hasNativeHeaders ? 'yes' : 'no',
        'containerHint': _containerHint,
      };

  void _rememberSampleResult(String? reason, {required bool compatible}) {
    const rendering = {
      'display_timeout',
      'display_stalled',
      'clock_stalled',
      'renderer_failed',
      'renderer_stalled',
      'conversion_failed'
    };
    _renderFailures =
        compatible && rendering.contains(reason) ? _renderFailures + 1 : 0;
  }

  void _recordResult(RuntimeEvent event, Map data, [String? code]) {
    if (!ios) {
      RuntimeDiagnostics.instance.record(event);
      return;
    }
    final raw = data['diagnostics'];
    final native = raw is Map ? raw : const {};
    final started = event == RuntimeEvent.pip_started;
    final elapsed = _elapsed.elapsedMilliseconds;
    const reasons = {
      'AUDIO_SESSION': 'audio_session',
      'TIMEOUT': 'timeout',
      'PIP_START_FAILED': 'start_failed',
      'PIP_LAYOUT_FAILED': 'start_failed',
      'INVALID_ARGS': 'start_failed',
      'BUSY': 'start_failed',
      'PIP_DISPLAY_TIMEOUT': 'display_timeout',
      'PIP_DISPLAY_STALLED': 'display_stalled',
      'PIP_CLOCK_STALLED': 'clock_stalled',
      'PIP_RENDER_FAILED': 'renderer_failed',
      'PIP_RENDERER_STALLED': 'renderer_stalled',
      'PIP_SOURCE_STALLED': 'source_stalled',
      'PIP_CONVERSION_FAILED': 'conversion_failed',
      'PIP_SUBSCRIPTION_LOST': 'subscription_lost',
      'PIP_DECODE_FAILED': 'decoder_failed',
      'DECODE_FAILED': 'decoder_failed',
    };
    final fields = DiagnosticWhitelist.eventData(event, {
      ...native,
      ..._routeDiagnostics,
      'engine': _engine?.name,
      'framePath': native['framePath'] ??
          (_engine == _Engine.avPlayer ? 'avPlayer' : 'unknown'),
      'reason':
          started ? 'started' : reasons[code] ?? native['reason'] ?? 'unknown',
      'phase':
          started || _nativeStarted ? 'active' : native['phase'] ?? 'unknown',
      'appState': native['appState'] ?? 'unknown',
      'elapsed': elapsed < 250
          ? 'lt250'
          : elapsed < 1000
              ? 'lt1000'
              : elapsed < 5000
                  ? 'lt5000'
                  : 'gte5000',
      'fallbackReason': _fallbackReason,
    });
    if (!started && _engine == _Engine.sampleBuffer) {
      _rememberSampleResult(fields['reason'] as String?,
          compatible: data['canFallback'] == true);
    }
    RuntimeDiagnostics.instance.record(event, fields);
  }

  static const _containers = {
    'mp4',
    'm4v',
    'mov',
    'm3u8',
    'mkv',
    'flv',
    'avi',
    'webm',
    'ts'
  };

  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    return dot > path.lastIndexOf('/')
        ? path.substring(dot + 1).toLowerCase()
        : '';
  }

  /// Only a fixed container enum crosses the native or diagnostics boundary.
  static String containerHintFor({String? url, String? fileName}) {
    final path = url == null ? '' : Uri.tryParse(url)?.path ?? '';
    final urlExtension = _extensionOf(path);
    final ext =
        urlExtension.isNotEmpty ? urlExtension : _extensionOf(fileName ?? '');
    return ext.isEmpty
        ? 'unknown'
        : _containers.contains(ext)
            ? ext
            : 'other';
  }

  static bool _preferAVPlayerFirst(String? url, Map<String, String> headers,
      {String? containerHint}) {
    if (url == null || url.isEmpty) return false;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !const {'http', 'https', 'file', 'xlist-local'}
            .contains(uri.scheme.toLowerCase())) return false;
    final urlExtension = _extensionOf(uri.path);
    final ext = urlExtension.isEmpty ? containerHint : urlExtension;
    if (ext == 'm3u8') return headers.isEmpty;
    return const {'mp4', 'm4v', 'mov'}.contains(ext);
  }

  void _recordPipDiagnostic(RuntimeEvent event, Map data,
      [String? reason, String? engine]) {
    final raw = data['diagnostics'];
    final fields = DiagnosticWhitelist.eventData(event, {
      if (raw is Map) ...raw,
      ..._routeDiagnostics,
      'engine': engine ?? _engine?.name,
      if (reason != null) 'reason': reason,
      if (_fallbackReason != null) 'fallbackReason': _fallbackReason,
    });
    RuntimeDiagnostics.instance.record(event, fields);
  }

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
        _recordResult(RuntimeEvent.pip_started, data);
        if (ios && _engine != null) _startSignal?.complete(_engine!.name);
      }
      presenting.value = active;
      DiagnosticLog.instance.record('video.pip_state', {'active': active});
    } else if (ios && call.method == 'diagnostic') {
      // New diagnostics require every identity field, including legacy hosts.
      if (data['sourceGeneration'] != _sourceGeneration ||
          data['attempt'] != _attempt ||
          data['engine'] != _engine?.name) return;
      final event = const {
        'pip_display_ready': RuntimeEvent.pip_display_ready,
        'pip_health': RuntimeEvent.pip_health,
        'pip_recovery': RuntimeEvent.pip_recovery,
      }[data['event']];
      if (event != null) _recordPipDiagnostic(event, data);
    } else if (ios &&
        call.method == 'completed' &&
        (_engine == _Engine.sampleBuffer || _engine == _Engine.avPlayer)) {
      await _settle(data, 'completed');
    } else if (ios && {'closed', 'restore', 'error'}.contains(call.method)) {
      final reason = call.method == 'error'
          ? (data['reason'] is String
              ? data['reason'] as String
              : 'PIP_START_FAILED')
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
    final completed = reason == 'completed' &&
        (_engine == _Engine.sampleBuffer || _engine == _Engine.avPlayer);
    final failed = !completed && reason != 'closed' && reason != 'restore';
    if (failed) _failureHandled = true;
    if (_engine == _Engine.sampleBuffer && (!failed || _unsupported(reason))) {
      _renderFailures = 0;
    }
    final position = failed && !_nativeStarted
        ? _positionMs
        : (data['positionMs'] as num?)?.toInt() ?? _positionMs;
    final playing = reason == 'closed'
        ? false
        : failed && !_nativeStarted
            ? _wasPlaying
            : data['playing'] == true;
    if (ios &&
        const {'closed', 'restore'}.contains(reason) &&
        data['diagnostics'] is Map) {
      _recordPipDiagnostic(RuntimeEvent.pip_end, data, reason);
    }
    if (completed) {
      // Both native engines must release ownership before playlist changes.
      final engine = _engine?.name;
      _pausedForNative = false;
      _releaseHandoff();
      DiagnosticLog.instance.record('video.pip_completed');
      if (ios && data['diagnostics'] is Map) {
        _recordPipDiagnostic(RuntimeEvent.pip_end, data, reason, engine);
      }
    } else if (failed && !_unsupported(reason)) {
      _recordResult(RuntimeEvent.pip_failed, data, reason);
    } else {
      RuntimeDiagnostics.instance.record(reason == 'closed'
          ? RuntimeEvent.pip_closed
          : reason == 'restore'
              ? RuntimeEvent.pip_restored
              : RuntimeEvent.pip_unsupported);
    }
    try {
      if (!_current) return;
      if (completed) {
        await (sampleEnded ?? restore)?.call(position, false, reason);
      } else if (_pausedForNative) {
        // A failed AVPlayer -> SampleBuffer resume still owes Fijk a restore,
        // even though the selected engine has already changed.
        await restore?.call(position, playing, reason);
        if (restore != null) _pausedForNative = false;
      } else if (_engine == _Engine.sampleBuffer) {
        // The controller handles active failures with the live playback intent.
        if (reason == 'closed') {
          try {
            await pause();
          } finally {
            if (_current) await sampleEnded?.call(position, false, reason);
          }
        } else if (!failed ||
            _nativeStarted ||
            reason == 'PIP_DECODE_FAILED' ||
            reason == 'PIP_SUBSCRIPTION_LOST') {
          await sampleEnded?.call(position, playing, reason);
        }
      } else if (reason != 'PIP_LAYOUT_FAILED') {
        await restore?.call(position, playing, reason);
        if (restore != null) _pausedForNative = false;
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
        'PIP_DISPLAY_TIMEOUT': '小窗画面准备超时，已恢复应用内播放',
        'PIP_DISPLAY_STALLED': '小窗画面渲染异常，已恢复应用内播放',
        'PIP_CLOCK_STALLED': '小窗播放时钟异常，已恢复应用内播放',
        'TIMEOUT': '小窗准备超时，已恢复应用内播放',
        'AUDIO_SESSION': '小窗音频会话启动失败，请稍后重试',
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
    if (ios || _disposed || _owner != this || !supported.value) return;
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

  Future<void> enter(
      {Rect? source,
      Rect? Function()? resolveSource,
      double pixelRatio = 1,
      String? url,
      String? fileName,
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
      _elapsed
        ..reset()
        ..start();
      _fallbackReason = null;
      _containerHint = containerHintFor(url: url, fileName: fileName);
      _hasNativeHeaders = headers.isNotEmpty;
      final fingerprint = Object.hash(
          _sourceGeneration,
          playerId,
          url,
          localAccessId,
          _containerHint,
          Object.hashAllUnordered(
              headers.entries.map((e) => Object.hash(e.key, e.value))));
      if (_lastSource != fingerprint) {
        _renderFailures = 0;
        _avPlayerRejected = false;
      }
      _lastSource = fingerprint;
      // Render failures count only native-confirmed AVPlayer-compatible sources.
      final sampleFailures = _renderFailures >= 2;
      final nativeContainer =
          _preferAVPlayerFirst(url, headers, containerHint: _containerHint);
      final preferAVPlayer =
          sampleFailures || !_avPlayerRejected && nativeContainer;
      if (preferAVPlayer) _renderFailures = 0;
      final canSample = _canSample && playerId != null;
      _engine = canSample && !preferAVPlayer
          ? _Engine.sampleBuffer
          : _Engine.avPlayer;
      _initialEngine = _engine;
      _routeReason = !canSample
          ? 'no_sample_engine'
          : sampleFailures
              ? 'sample_failures'
              : _avPlayerRejected
                  ? 'av_rejected'
                  : nativeContainer
                      ? (_containerHint == 'm3u8' ? 'native_hls' : 'native_mp4')
                      : _containerHint == 'm3u8' && _hasNativeHeaders
                          ? 'auth_hls'
                          : 'non_native_container';
      ++_attempt;
    }
    _settled = !ios;
    _nativeStarted = false;
    if (!ios) presenting.value = true;
    RuntimeDiagnostics.instance.record(RuntimeEvent.pip_attempt);
    const budget = Duration(seconds: 10);
    final expired = Completer<void>();
    final timer = ios ? Timer(budget, () => expired.complete()) : null;
    if (ios) _startSignal = Completer<String>();
    Future<T> withinBudget<T>(Future<T> work) => Future.any([
          work,
          expired.future.then<T>((_) => throw TimeoutException('TIMEOUT')),
        ]);
    var switched = false;
    var rect = source;
    Future<Object?> request() {
      final remaining = budget - _elapsed.elapsed;
      if (ios && remaining.inMilliseconds <= 0)
        throw TimeoutException('TIMEOUT');
      final bounds = rect;
      final call = channel.invokeMethod<Object>('enter', {
        ..._identity,
        if (ios) ...{
          'engine': _engine!.name,
          'allowFallback': !switched,
          'canFallbackToSample': _engine == _Engine.avPlayer &&
              _canSample &&
              playerId != null &&
              !switched,
          'remainingMs': remaining.inMilliseconds,
          'playerId': playerId,
          'hasFirstFrame': hasFirstFrame,
          'durationMs': durationMs,
          'speed': speed,
          'url': url,
          'containerHint': _containerHint,
          'headers': headers,
          'positionMs': _positionMs,
          'playing': _wasPlaying,
          if (localAccessId != null) 'localAccessId': localAccessId
        },
        if (bounds != null)
          'rect': [bounds.left, bounds.top, bounds.right, bounds.bottom]
              .map((value) => ios ? value : (value * pixelRatio).round())
              .toList(),
      });
      if (!ios) return call.timeout(const Duration(seconds: 14));
      // A matching didStart is authoritative even if the method reply is late.
      return withinBudget(Future.any<Object?>([call, _startSignal!.future]));
    }

    try {
      if (!ios) {
        await WidgetsBinding.instance.endOfFrame;
      } else {
        bool valid(Rect? value) =>
            value != null &&
            value.isFinite &&
            value.width >= 2 &&
            value.height >= 2;
        if (!valid(rect)) rect = resolveSource?.call();
        if (!valid(rect)) {
          await WidgetsBinding.instance.endOfFrame
              .timeout(const Duration(milliseconds: 80), onTimeout: () {});
          if (!_current || _settled) return;
          rect = resolveSource?.call();
          if (resolveSource != null && !valid(rect)) {
            throw PlatformException(
                code: 'PIP_LAYOUT_FAILED', details: const {'phase': 'layout'});
          }
        }
        if (nativeOwnsPlayback) {
          _pausedForNative = true;
          await withinBudget(pause());
        }
      }
      if (_disposed || ios && (!_current || _settled)) return;
      Object? entered;
      try {
        entered = await request();
      } on PlatformException catch (error) {
        if (_nativeStarted || _settled || !_current || switched) rethrow;
        final toAVPlayer =
            _engine == _Engine.sampleBuffer && error.code == 'PIP_USE_AVPLAYER';
        final toSample = _engine == _Engine.avPlayer &&
            error.code == 'PIP_USE_SAMPLEBUFFER' &&
            _canSample &&
            playerId != null;
        if (!toAVPlayer && !toSample) rethrow;
        final details = error.details;
        if (details is Map) {
          _fallbackReason = DiagnosticWhitelist.eventData(
              RuntimeEvent.pip_failed,
              {'reason': details['reason']})['reason'] as String?;
        }
        switched = true;
        if (toAVPlayer) {
          // Native released SampleBuffer; snapshot Fijk before pausing its audio.
          _rememberSampleResult(_fallbackReason, compatible: true);
          _positionMs = currentPositionMs?.call() ?? _positionMs;
          _wasPlaying = isPlaying?.call() ?? _wasPlaying;
          _engine = _Engine.avPlayer;
          ++_attempt;
          _pausedForNative = true;
          await withinBudget(pause());
        } else {
          // PIP_USE_SAMPLEBUFFER guarantees native AVPlayer cleanup has finished.
          _avPlayerRejected = true;
          _engine = _Engine.sampleBuffer;
          ++_attempt;
          if (_wasPlaying) {
            try {
              await withinBudget(play());
              if (!_current || _settled) return;
              if (isPlaying != null && !isPlaying!()) {
                throw PlatformException(code: 'PIP_START_FAILED');
              }
            } catch (_) {
              // Invalidate ForegroundVideoPlayer's pending start before restore
              // takes ownership. A late beforeStart must not replay old intent.
              if (_current && !_settled) await _control(pause);
              rethrow;
            }
          }
          // Either playback resumed successfully, or it was already paused.
          _pausedForNative = false;
        }
        if (!_current || _settled) return;
        entered = await request();
      }
      if (_disposed || ios && _settled) return;
      if (ios && !_current) {
        await channel.invokeMethod<void>('detach', _identity);
        return;
      }
      final result = ios && entered is Map ? entered['engine'] : entered;
      if (result != true && (!ios || result != _engine?.name)) {
        throw StateError('无法进入小窗，请检查系统画中画权限');
      }
      if (ios && result is String && !_nativeStarted) {
        _nativeStarted = true;
        presenting.value = true;
        _recordResult(
            RuntimeEvent.pip_started, entered is Map ? entered : const {});
      }
      _returning = true;
      DiagnosticLog.instance.record('video.pip_enter');
    } catch (error) {
      if (ios && !_disposed) {
        _failureHandled = true;
        if (!_settled) {
          unawaited(channel
              .invokeMethod<void>('detach', _identity)
              .catchError((Object _) {}));
          await _settle(
              {if (error is PlatformException) 'diagnostics': error.details},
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
      timer?.cancel();
      _startSignal = null;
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
    final signal = _startSignal;
    if (signal != null && !signal.isCompleted) signal.complete('cancelled');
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
