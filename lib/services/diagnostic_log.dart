import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'package:xlist/common/platform_capabilities.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Local, bounded diagnostics. Never log request bodies, headers or file names.
class DiagnosticLog {
  DiagnosticLog({this.maxBytes = 512 * 1024});
  static final instance = DiagnosticLog();
  final int maxBytes;
  Directory? _directory;
  Future<void> _writes = Future.value();
  int _pending = 0, _bytes = 0;
  DateTime? _lastSlowFrame;
  bool _observing = false;
  String get directoryPath => _directory?.path ?? '';
  File get _current => File('${_directory!.path}/current.jsonl');
  File get _previous => File('${_directory!.path}/previous.jsonl');

  Future<void> init({Directory? directory}) async {
    try {
      _directory = directory ??
          Directory(
              '${(await getApplicationSupportDirectory()).path}/diagnostics');
      await _directory!.create(recursive: true);
      _bytes = await _current.exists() ? await _current.length() : 0;
      String version = 'test';
      if (directory == null) {
        try {
          final info = await PackageInfo.fromPlatform();
          version = '${info.version}+${info.buildNumber}';
        } catch (_) {
          version = 'unknown';
        }
      }
      record('session.start', {
        'os': Platform.operatingSystem,
        'release': kReleaseMode,
        'pid': pid,
        'version': version
      });
      if (directory == null && supportsAndroidChannel(PlatformCapability.processDiagnostics)) {
        try {
          final state = await const CapabilityMethodChannel('io.xlist/diagnostics')
              .invokeMapMethod<String, dynamic>('processState')
              .timeout(const Duration(seconds: 2));
          if (state != null) {
            record('process.state', {
              'pid': state['pid'],
              'uptime_ms': state['uptime_ms'],
              'exit_history_available': state['exit_history_available'] ?? true,
            });
            final exits = state['exits'];
            if (exits is List) {
              for (final exit in exits.take(5)) {
                if (exit is Map) {
                  record('process.previous_exit', {
                    for (final key in [
                      'timestamp_ms',
                      'pid',
                      'reason',
                      'status',
                      'importance',
                      'rss_kb'
                    ])
                      if (exit[key] is num) key: exit[key],
                  });
                }
              }
            }
          }
        } catch (_) {
          record('process.state_unavailable');
        }
      }
      await flush();
    } catch (_) {
      _directory = null;
    }
  }

  static String redact(String value) {
    var text = value.replaceAll(
        RegExp(r'Bearer\s+\S+', caseSensitive: false), '[credential]');
    text = text.replaceAll(
        RegExp(r'''(?:https?|content|file)://[^\s"'<>]+''',
            caseSensitive: false),
        '[url]');
    text = text.replaceAll(
        RegExp(
            r'''["']?(?:password|passwd|pwd|token|authorization|cookie|secret|username|otp)["']?\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s,;}]+)''',
            caseSensitive: false),
        '[credential]');
    text = text.replaceAll(
        RegExp(r'Bearer\s+\S+', caseSensitive: false), '[credential]');
    text = text.replaceAll(
        RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'),
        '[token]');
    return text.length > 3000 ? '${text.substring(0, 3000)}…' : text;
  }

  void record(String event, [Map<String, Object?> fields = const {}]) {
    if (_directory == null || _pending >= 128) return;
    final safe = <String, Object?>{};
    for (final field in fields.entries) {
      if (RegExp(r'password|token|authorization|cookie|secret|username|otp',
              caseSensitive: false)
          .hasMatch(field.key)) continue;
      final value = field.value;
      safe[field.key] = value is num || value is bool || value == null
          ? value
          : redact(value.toString());
    }
    final line = '${jsonEncode({
          'time': DateTime.now().toUtc().toIso8601String(),
          'event': redact(event),
          ...safe
        })}\n';
    final bytes = utf8.encode(line);
    if (bytes.length > maxBytes) return;
    _pending++;
    _writes = _writes.then((_) async {
      if (_bytes + bytes.length > maxBytes) {
        if (await _previous.exists()) await _previous.delete();
        if (await _current.exists()) await _current.rename(_previous.path);
        _bytes = 0;
      }
      await _current.writeAsBytes(bytes, mode: FileMode.append, flush: true);
      _bytes += bytes.length;
    }).catchError((Object _) {
      // Logging must never break the app or recursively log its own failure.
    }).whenComplete(() => _pending--);
  }

  void error(String event, Object error, StackTrace? stack) => record(event, {
        'type': error.runtimeType.toString(),
        'message': error.toString(),
        if (stack != null) 'stack': stack.toString(),
      });

  void observeFrames() {
    if (_observing) return;
    _observing = true;
    SchedulerBinding.instance.addTimingsCallback(_frames);
  }

  void _frames(List<FrameTiming> timings) {
    final slow =
        timings.where((frame) => frame.totalSpan.inMilliseconds > 32).toList();
    if (slow.isEmpty) return;
    final now = DateTime.now();
    if (_lastSlowFrame != null &&
        now.difference(_lastSlowFrame!).inSeconds < 10) return;
    _lastSlowFrame = now;
    record('render.slow_frames', {
      'count': slow.length,
      'build_ms': slow
          .map((f) => f.buildDuration.inMilliseconds)
          .reduce((a, b) => a > b ? a : b),
      'raster_ms': slow
          .map((f) => f.rasterDuration.inMilliseconds)
          .reduce((a, b) => a > b ? a : b)
    });
  }

  Future<void> flush() => _writes;

  Future<String> read() async {
    await flush();
    if (_directory == null) return '日志目录暂不可用';
    final content = StringBuffer();
    for (final file in [_previous, _current]) {
      if (await file.exists()) content.write(await file.readAsString());
    }
    return content.toString();
  }

  Future<File> export() async {
    final content = await read();
    final file =
        File('${(await getTemporaryDirectory()).path}/xlist-diagnostics.txt');
    return file.writeAsString(content, flush: true);
  }

  Future<void> clear() async {
    // Serialize deletion with writes that may arrive while clearing.
    _writes = _writes.then((_) async {
      if (_directory == null) return;
      for (final file in [_previous, _current]) {
        if (await file.exists()) await file.delete();
      }
      _bytes = 0;
    }).catchError((Object _) {});
    await _writes;
  }
}
