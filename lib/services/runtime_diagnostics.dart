import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'diagnostic_schema.dart';
export 'diagnostic_schema.dart';

class PlaybackAttempt {
  PlaybackAttempt(this.epoch);
  final int epoch;
  final seen = <RuntimeEvent>{};
  bool closed = false;
  bool softwareRequested = false;
}

/// Contains only fixed vocabulary and counts. No dependency on DiagnosticLog.
enum PersistenceState { unknown, success, failed, timeout, unavailable }

class RuntimeDiagnostics {
  RuntimeDiagnostics({Future<void> Function(File, String)? write})
      : _write = write ??
            ((file, content) async {
              await file.writeAsString(content, flush: true);
            });
  final Future<void> Function(File, String) _write;
  PersistenceState persistenceState = PersistenceState.unknown;
  void persistenceTimedOut() {
    persistenceState = PersistenceState.timeout;
  }

  ProbeResult storageProbe() => ProbeResult(
      ProbeId.diagnostics_storage,
      persistenceState == PersistenceState.success
          ? ProbeStatus.passed
          : persistenceState == PersistenceState.failed
              ? ProbeStatus.failed
              : ProbeStatus.degraded,
      {'available': storageReady, 'persistence': persistenceState.name});
  static final instance = RuntimeDiagnostics();
  final _counters = <String, int>{};
  final _errors = <String, Map<String, Object?>>{};
  final _events = <Map<String, Object?>>[];
  final _http = <String, Map<String, Object?>>{};
  final _thumbnailKeys = <Object, Set<RuntimeEvent>>{};
  final _attempts = <PlaybackAttempt>[];
  Map<String, Object?> _previous = {};
  Directory? _directory;
  Future<void> _writes = Future.value();
  Timer? _saveTimer;
  int _epoch = 0;
  int _pendingWrites = 0;
  int get epoch => _epoch;
  bool get storageReady => _directory != null;
  Map<String, Object?> get previous => DiagnosticWhitelist.map(_previous);

  Future<void> init(Directory directory) async {
    final generation = _epoch;
    try {
      await directory.create(recursive: true);
      final file = File('${directory.path}/session-summary.json');
      Map<String, Object?> previous = {};
      // Malformed history must not disable the new session's directory.
      _directory = generation == _epoch ? directory : _directory;
      try {
        if (await file.exists() && await file.length() <= 131072) {
          final loaded = jsonDecode(await file.readAsString());
          if (loaded is Map && loaded['current'] is Map) {
            previous = DiagnosticWhitelist.value('previous', loaded['current'])
                as Map<String, Object?>;
          }
        }
      } catch (_) {
        previous = {};
      }
      if (generation != _epoch) return;
      _directory = directory;
      _previous = previous;
      await persist();
    } catch (_) {
      if (generation == _epoch) {
        _directory = null;
        persistenceState = PersistenceState.failed;
      }
    }
  }

  void record(RuntimeEvent event, [Map<String, Object?> data = const {}]) {
    if (event == RuntimeEvent.http_complete) {
      final safe = DiagnosticWhitelist.map(data);
      final status = safe['httpStatus'];
      safe['httpStatus'] =
          status is int && status >= 100 && status <= 599 ? status : 0;
      final key =
          '${safe['api']}:${safe['httpStatus']}:${safe['status']}:${safe['elapsed']}';
      final groupKey =
          _http.containsKey(key) || _http.length < 31 ? key : 'other';
      final group = _http.putIfAbsent(
          groupKey,
          () => groupKey == 'other'
              ? {'api': 'other', 'count': 0}
              : {...safe, 'count': 0});
      group['count'] = (group['count'] as int) + 1;
    }
    _counters.update(event.name, (n) => n + 1, ifAbsent: () => 1);
    _events.add({
      'event': event.name,
      'data': DiagnosticWhitelist.eventData(event, data),
    });
    const pipEvents = {
      'pip_started',
      'pip_failed',
      'pip_display_ready',
      'pip_health',
      'pip_recovery',
      'pip_end',
    };
    bool pipResult(Map row) => pipEvents.contains(row['event']);
    // Cap protected diagnostics independently, then evict other events first.
    if (_events.where(pipResult).length > 16) {
      _events.removeAt(_events.indexWhere(pipResult));
    }
    if (_events.length > 64) {
      _events.removeAt(_events.indexWhere((row) => !pipResult(row)));
    }
    if (_directory != null) {
      _saveTimer ??= Timer(const Duration(milliseconds: 500), () {
        _saveTimer = null;
        unawaited(persist());
      });
    }
  }

  void failure(RuntimeEvent event, Object error,
      {PlaybackStage stage = PlaybackStage.source}) {
    final kind = classifyFailure(error);
    final key = '${stage.name}:${kind.name}';
    final group =
        _errors.containsKey(key) || _errors.length < 31 ? key : 'other';
    final row = _errors.putIfAbsent(
        group,
        () => {
              'stage': group == 'other' ? 'other' : stage.name,
              'failure': group == 'other' ? 'other' : kind.name,
              'count': 0,
            });
    row['count'] = (row['count'] as int) + 1;
    record(event, {'stage': stage.name, 'failure': kind.name});
  }

  PlaybackAttempt beginPlayback([PlaybackAttempt? previous]) {
    if (previous != null && !previous.closed) {
      playback(previous, RuntimeEvent.playback_superseded);
    }
    final attempt = PlaybackAttempt(_epoch);
    _attempts.add(attempt);
    if (_attempts.length > 32) _attempts.removeAt(0).closed = true;
    record(RuntimeEvent.playback_attempt);
    return attempt;
  }

  void playback(PlaybackAttempt? attempt, RuntimeEvent event,
      {PlaybackStage stage = PlaybackStage.render, Object? error}) {
    if (attempt == null ||
        attempt.epoch != _epoch ||
        attempt.closed ||
        !attempt.seen.add(event)) return;
    if ((event == RuntimeEvent.playback_first_frame ||
            event == RuntimeEvent.playback_failed) &&
        attempt.seen.add(RuntimeEvent.playback_sample)) {
      record(RuntimeEvent.playback_sample);
    }
    if (event == RuntimeEvent.playback_failed ||
        event == RuntimeEvent.playback_cancelled ||
        event == RuntimeEvent.playback_superseded) attempt.closed = true;
    if (error == null) {
      record(event, {'stage': stage.name});
    } else {
      failure(event, error, stage: stage);
    }
    if (event == RuntimeEvent.playback_first_frame &&
        attempt.softwareRequested) {
      record(RuntimeEvent.decoder_software_recovery);
    }
  }

  void thumbnail(Object memoryKey, RuntimeEvent event) {
    final seen = _thumbnailKeys.putIfAbsent(memoryKey, () => <RuntimeEvent>{});
    if (seen.add(event)) record(event);
    if (_thumbnailKeys.length > 512)
      _thumbnailKeys.remove(_thumbnailKeys.keys.first);
  }

  Map<String, Object?> snapshot() => DiagnosticWhitelist.map({
        'counters': Map<String, int>.from(_counters),
        'errors':
            _errors.values.map((e) => Map<String, Object?>.from(e)).toList(),
        'events': List<Map<String, Object?>>.from(_events),
        'http':
            _http.values.map((row) => Map<String, Object?>.from(row)).toList(),
      });

  Future<void> persist() {
    if (_pendingWrites >= 2) return _writes;
    final generation = _epoch;
    final directory = _directory;
    if (directory == null) {
      persistenceState = PersistenceState.unavailable;
      return Future.value();
    }
    _pendingWrites++;
    _writes = _writes.then((_) async {
      if (generation != _epoch) return;
      // Coalesce state updates into the bounded queued writer.
      final content = jsonEncode({'current': snapshot(), 'previous': previous});
      final temp = File('${directory.path}/session-summary.json.tmp');
      await _write(temp, content);
      if (generation != _epoch) {
        if (await temp.exists()) await temp.delete();
        return;
      }
      await temp.rename('${directory.path}/session-summary.json');
      if (generation == _epoch) persistenceState = PersistenceState.success;
    }).catchError((Object _) {
      if (generation == _epoch) persistenceState = PersistenceState.failed;
    }).whenComplete(() => _pendingWrites--);
    return _writes;
  }

  /// Invalidate running probes and queued writes before awaiting any I/O.
  Future<void> clear() async {
    _epoch++;
    _saveTimer?.cancel();
    _saveTimer = null;
    _counters.clear();
    _errors.clear();
    _events.clear();
    _http.clear();
    _previous = {};
    _thumbnailKeys.clear();
    _attempts.clear();
    final directory = _directory;
    if (directory == null) {
      final pending = _writes;
      if (_pendingWrites > 0) await pending;
      if (identical(_writes, pending) && _pendingWrites == 0) {
        _writes = Future<void>.value();
      }
      return;
    }
    final clearing = _writes.then((_) async {
      for (final name in ['session-summary.json', 'session-summary.json.tmp']) {
        final file = File('${directory.path}/$name');
        if (await file.exists()) await file.delete();
      }
    }).catchError((Object _) {});
    _writes = clearing;
    await clearing;
    if (identical(_writes, clearing) && _pendingWrites == 0) {
      _writes = Future<void>.value();
    }
  }
}
