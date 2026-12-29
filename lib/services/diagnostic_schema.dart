// Wire values intentionally use stable snake_case names.
// ignore_for_file: constant_identifier_names
import 'dart:async';
import 'package:flutter/services.dart';

enum InitializationState { notStarted, initializing, ready, failed }

enum FailureKind { missing_plugin, platform_exception, timeout, unexpected }

FailureKind classifyFailure(Object error) => error is MissingPluginException
    ? FailureKind.missing_plugin
    : error is PlatformException
        ? FailureKind.platform_exception
        : error is TimeoutException
            ? FailureKind.timeout
            : FailureKind.unexpected;

enum ProbeId {
  thumbnail_adapter,
  pip_support,
  local_files_adapter,
  app_build,
  platform_identity,
  capabilities_snapshot,
  storage_support,
  storage_documents,
  storage_temporary,
  diagnostics_storage,
  database_ready,
  device_info_ready,
  audio_service_mode,
  download_init,
  servers_summary,
  session_previous,
  session_current,
}

enum ProbeStatus { passed, degraded, failed, unknown, untested }

enum RuntimeEvent {
  thumbnail_cache_hit,
  thumbnail_generate_attempt,
  thumbnail_generated,
  thumbnail_unsupported,
  thumbnail_failed,
  thumbnail_cancelled,
  pip_attempt,
  pip_started,
  pip_display_ready,
  pip_health,
  pip_recovery,
  pip_end,
  pip_restored,
  pip_closed,
  pip_failed,
  pip_unsupported,
  local_root_added,
  local_root_removed,
  local_access_failed,
  local_list_loaded,
  local_mkdir,
  local_rename,
  local_copy,
  local_move,
  local_delete,
  local_share,
  inspector_text,
  inspector_hex,
  inspector_plist,
  inspector_sqlite,

  app_ready,
  app_core_failed,
  global_exception,
  notification_init_native,
  notification_init_fallback,
  download_init,
  download_enqueued,
  download_completed,
  download_failed,
  playback_attempt,
  playback_sample,
  playback_source_ready,
  playback_prepared,
  playback_started,
  playback_first_frame,
  playback_failed,
  playback_cancelled,
  playback_superseded,
  decoder_request,
  decoder_software_recovery,
  track_loaded,
  track_selected,
  subtitle_loaded,
  subtitle_selected,
  lifecycle_background,
  lifecycle_resumed,
  thumbnail_sample,
  thumbnail_resolvable,
  thumbnail_loaded,
  thumbnail_backup,
  thumbnail_icon,
  http_complete,
  image_save,
  share_result,
  capability_blocked_attempt,
  capability_fallback_used,
}

enum PlaybackStage {
  source,
  options,
  prepare,
  render,
  track,
  subtitle,
  lifecycle
}

/// Export boundary: unknown keys and arbitrary text are discarded, never redacted.
/// Extending a field requires an explicit schema and privacy test change.
class DiagnosticWhitelist {
  static const capabilityNames = <String>{
    'remoteBrowse',
    'authentication',
    'database',
    'preferences',
    'videoPlayback',
    'audioPlayback',
    'hardwareDecoder',
    'audioTracks',
    'subtitles',
    'backgroundAudio',
    'downloads',
    'imageSave',
    'systemShare',
    'filePicker',
    'serverBackup',
    'serverThumbnails',
    'videoThumbnails',
    'cacheStorage',
    'readerDisplay',
    'proxy',
    'discMedia',
    'pictureInPicture',
    'localFiles',
    'processDiagnostics',
    'lanShare',
    'storage',
    'deviceInfo',
    'runtimeDiagnostics'
  };
  static final _vocabulary = <String, Set<String>>{
    'hostPlatform': {
      'android',
      'iOS',
      'ios',
      'web',
      'linux',
      'windows',
      'macOS',
      'fuchsia',
      'unknown'
    },
    'capabilityProfile': {'android', 'ios', 'unknown'},
    'buildChannel': {'codemagic', 'github-actions', 'local', 'unknown'},
    'deviceClass': {'iPhone', 'iPad', 'simulator', 'unknown'},
    'state': {...InitializationState.values.map((e) => e.name)},
    'portState': {...InitializationState.values.map((e) => e.name)},
    'callback': {...InitializationState.values.map((e) => e.name)},
    'plugin': {...InitializationState.values.map((e) => e.name)},
    'failure': {...FailureKind.values.map((e) => e.name), 'other', 'unknown'},
    'mode': {'nativeAudioService', 'dartFallback', 'uninitialized', 'unknown'},
    'scheme': {'http', 'https', 'invalid', 'other'},
    'address': {
      'private',
      'public',
      'loopback',
      'linkLocal',
      'hostname',
      'invalid',
      'other'
    },
    'status': {
      ...ProbeStatus.values.map((e) => e.name),
      'success',
      'error',
      'timeout',
      'dismissed',
      'unavailable',
      'completed',
      'cancelled',
      'superseded',
      'disabled',
      'available',
      'unknown'
    },
    'stage': {...PlaybackStage.values.map((e) => e.name), 'other'},
    'api': {'auth_login', 'me', 'fs_list', 'fs_get', 'fs_dirs', 'other'},
    'elapsed': {'lt250', 'lt1000', 'lt5000', 'gte5000'},
    'decoder': {'hardware', 'software'},
    'persistence': {'success', 'failed', 'timeout', 'unavailable', 'unknown'},
  };
  static const _bools = {
    'release',
    'simulated',
    'isPhysicalDevice',
    'hasBasePath',
    'available',
    'writable',
    'readable',
    'deleted'
  };
  static final _counts = {
    'schema_version',
    'revision',
    'count',
    'passed',
    'degraded',
    'failed',
    'unknown',
    'untested'
  };
  static const _summaryKeys = {'counters', 'errors', 'events', 'http'};
  static final _dataKeys = {
    ..._vocabulary.keys,
    ..._bools,
    ..._counts,
    'version',
    'systemVersion',
    'build',
    'gitRevision',
    'machine',
    'checkedAt',
    'port',
    'httpStatus',
    'capabilities',
    'servers',
    'current',
    'previous',
  };
  static const _pipReasons = {
    'display_timeout',
    'display_stalled',
    'clock_stalled',
    'renderer_failed',
    'renderer_stalled',
    'source_stalled',
    'conversion_failed',
    'decoder_failed',
    'subscription_lost',
    'audio_session',
    'timeout',
    'start_failed',
    'no_video',
    'unsupported',
    'access_failed',
    'unknown',
  };
  static const _pipFields = {
    'engine': {'sampleBuffer', 'avPlayer'},
    'renderer': {'layer', 'videoRenderer', 'avPlayerLayer', 'unknown'},
    'framePath': {
      'direct',
      'copy',
      'rotate',
      'nv12',
      'ciFallback',
      'avPlayer',
      'unknown'
    },
    'displayedBuffer': {'yes', 'no', 'rateNonZero', 'unavailable', 'unknown'},
    'displayedLuma': {'nearBlack', 'nonBlack', 'unavailable', 'unknown'},
    'displayedFormat': {
      'bgra',
      '420v',
      '420f',
      'x420',
      'xf20',
      'other',
      'unavailable',
      'unknown'
    },
    'preventsCapture': {'yes', 'no', 'unknown'},
    'outputObscured': {'yes', 'no', 'unavailable', 'unknown'},
    'pipRenderSize': {'zero', 'small', 'medium', 'large', 'unknown'},
    'initialEngine': {'sampleBuffer', 'avPlayer', 'unknown'},
    'routeReason': {
      'native_mp4',
      'native_hls',
      'auth_hls',
      'non_native_container',
      'av_rejected',
      'sample_failures',
      'no_sample_engine',
      'unknown'
    },
    'hasNativeHeaders': {'yes', 'no', 'unknown'},
    'containerHint': {
      'mp4',
      'm4v',
      'mov',
      'm3u8',
      'mkv',
      'flv',
      'avi',
      'webm',
      'ts',
      'other',
      'unknown'
    },
    'pixelFormat': {'bgra', '420v', '420f', 'x420', 'xf20', 'other', 'unknown'},
    'surface': {'iosurface', 'copied', 'missing', 'unknown'},
    'firstFrameKind': {'snapshot', 'live', 'none', 'unknown'},
    'clockAnchored': {'yes', 'no', 'unknown'},
    'firstPts': {'zero', 'positive', 'invalid', 'unknown'},
    'positionState': {'zero', 'positive', 'advancing', 'stalled', 'unknown'},
    'clockState': {'zero', 'advancing', 'stalled', 'invalid', 'unknown'},
    'effectiveRate': {'zero', 'normal', 'slow', 'fast', 'invalid', 'unknown'},
    'clockDrift': {'lt100ms', 'lt350ms', 'lt1s', 'gte1s', 'unknown'},
    'clockSetResult': {'ok', 'failed', 'unknown'},
    'displayReady': {'yes', 'no', 'unavailable', 'unknown'},
    'rendererStatus': {'unknown', 'rendering', 'failed'},
    'requiresFlush': {'yes', 'no', 'unknown'},
    'sourceDelta': {'zero', 'low', 'medium', 'high', 'unknown'},
    'enqueueDelta': {'zero', 'low', 'medium', 'high', 'unknown'},
    'snapshotDelta': {'zero', 'low', 'medium', 'high', 'unknown'},
    'perfDisplayed': {
      'zero',
      'low',
      'medium',
      'high',
      'unavailable',
      'unknown'
    },
    'perfDropped': {'zero', 'low', 'medium', 'high', 'unavailable', 'unknown'},
    'dropReason': {
      'none',
      'backpressure',
      'stale',
      'seeking',
      'poolBusy',
      'conversion',
      'gated',
      'unknown'
    },
    'playbackState': {'playing', 'paused', 'buffering', 'seeking', 'unknown'},
    'appState': {'active', 'inactive', 'background', 'unknown'},
    'textureSuppressed': {'yes', 'no', 'unknown'},
    'hostReady': {'ready', 'detached', 'zeroBounds', 'unknown'},
    'alphaState': {'opaque', 'zero', 'mixed', 'unavailable', 'unknown'},
    'lumaState': {'nearBlack', 'nonBlack', 'unavailable', 'unknown'},
    'recoveryCount': {'0', '1', '2', '3plus', 'unknown'},
    'phase': {
      'layout',
      'audio_session',
      'first_frame',
      'display_ready',
      'loading',
      'seeking',
      'possible',
      'starting',
      'active',
      'restoring',
      'unknown'
    },
    'elapsed': {'lt250', 'lt1000', 'lt5000', 'gte5000'},
    'checkpoint': {
      'start',
      'display_ready',
      'bg_1s',
      'bg_3s',
      'bg_8s',
      'recovery',
      'end',
      'unknown'
    },
    'fallbackReason': _pipReasons,
  };
  static const _pipEventReasons = {
    RuntimeEvent.pip_started: {'started'},
    RuntimeEvent.pip_display_ready: {'display_ready'},
    RuntimeEvent.pip_health: {'healthy', 'degraded'},
    RuntimeEvent.pip_recovery: {
      'requires_flush',
      'decode_failed',
      'display_stalled',
      'renderer_stalled',
      'clock_stalled',
      'unknown'
    },
    RuntimeEvent.pip_end: {'closed', 'restore', 'completed', 'unknown'},
    RuntimeEvent.pip_failed: _pipReasons,
  };
  static final _eventsByName = {
    for (final event in RuntimeEvent.values) event.name: event
  };
  static final _eventFields = {..._dataKeys}
    ..removeAll({'current', 'previous', 'elapsed'});

  static Map<String, Object?> eventData(RuntimeEvent event, Map input) {
    final reasons = _pipEventReasons[event];
    if (reasons != null) {
      final result = <String, Object?>{};
      for (final field in _pipFields.entries) {
        final candidate = input[field.key];
        if (candidate is! String || !field.value.contains(candidate)) continue;
        result[field.key] = candidate;
      }
      final reason = input['reason'];
      if (reason is String && reasons.contains(reason)) {
        result['reason'] = reason;
      }
      return result;
    }
    if (event.name.startsWith('pip_') ||
        event.name.startsWith('local_') ||
        event.name.startsWith('inspector_') ||
        event.name.startsWith('thumbnail_')) {
      return {};
    }
    final keys = event == RuntimeEvent.http_complete
        ? {..._eventFields, 'elapsed'}
        : _eventFields;
    return _object(input, keys, 0);
  }

  static Map<String, Object?> _object(Map input, Set<String> keys, int depth) {
    final result = <String, Object?>{};
    for (final entry in input.entries) {
      if (entry.key is! String || !keys.contains(entry.key)) continue;
      final safe = value(entry.key as String, entry.value, depth + 1);
      if (safe != null) result[entry.key as String] = safe;
    }
    return result;
  }

  static Object? value(String key, Object? input, [int depth = 0]) {
    if (depth > 8) return null;
    if (key == 'data' && input is Map) return _object(input, _dataKeys, depth);
    if ((key == 'current' || key == 'previous') && input is Map)
      return _object(input, _summaryKeys, depth);
    if (key == 'probes' && input is Map) {
      return <String, Object?>{
        for (final id in ProbeId.values)
          if (input[id.name] is Map)
            id.name:
                _object(input[id.name] as Map, {'status', 'data'}, depth + 1),
      };
    }
    if (key == 'counters' && input is Map) {
      return <String, int>{
        for (final event in RuntimeEvent.values)
          if (input[event.name] is int &&
              (input[event.name] as int) >= 0 &&
              (input[event.name] as int) <= 1000000000)
            event.name: input[event.name] as int,
      };
    }
    if (key == 'capabilities' && input is Map) {
      return <String, String>{
        for (final name in capabilityNames)
          if ({'shared', 'native', 'fallback', 'disabled'}
              .contains(input[name]))
            name: input[name] as String,
      };
    }
    if (key == 'events' && input is List) {
      final events = <Map<String, Object?>>[];
      for (final row in input.whereType<Map>().take(64)) {
        final event = _eventsByName[row['event']];
        if (event == null) continue;
        final data = row['data'];
        events.add({
          'event': event.name,
          'data': eventData(event, data is Map ? data : const {}),
        });
      }
      return events;
    }
    final rowKeys = <String, Set<String>>{
      'errors': {'stage', 'failure', 'count'},
      'http': {'api', 'httpStatus', 'status', 'elapsed', 'count'},
      'servers': {'scheme', 'address', 'port', 'hasBasePath', 'count'},
    };
    if (rowKeys.containsKey(key) && input is List) {
      return input
          .whereType<Map>()
          .take(32)
          .map((row) => _object(row, rowKeys[key]!, depth + 1))
          .toList();
    }
    if (_bools.contains(key) && input is bool) return input;
    if (input is int) {
      if (key == 'port') return input >= 1 && input <= 65535 ? input : null;
      if (key == 'httpStatus')
        return input >= 100 && input <= 599 ? input : null;
      if (_counts.contains(key))
        return input >= 0 && input <= 1000000000 ? input : null;
      return null;
    }
    if (input is! String) return null;
    if (key == 'event') return _eventsByName[input]?.name;
    if (_vocabulary.containsKey(key))
      return _vocabulary[key]!.contains(input) ? input : null;
    final patterns = <String, String>{
      'gitRevision': r'^[a-f0-9]{7,40}$',
      'version': r'^\d{1,3}(\.\d{1,3}){1,2}$',
      'systemVersion': r'^\d{1,3}(\.\d{1,3}){1,2}$',
      'build': r'^\d{1,8}$',
      'machine': r'^(iPhone|iPad)\d{1,3},\d{1,3}$|^(arm64|x86_64|i386)$',
      'checkedAt': r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3,6}Z$',
    };
    return patterns.containsKey(key) &&
            (input == 'unknown' || RegExp(patterns[key]!).hasMatch(input))
        ? input
        : null;
  }

  static Map<String, Object?> map(Map input) => _object(
      input,
      {..._dataKeys, ..._summaryKeys, 'probes', 'schema_version', 'checkedAt'},
      0);
}

class ProbeResult {
  ProbeResult(this.id, this.status, [Map<String, Object?> data = const {}])
      : data = Map.unmodifiable(DiagnosticWhitelist.map(data));
  final ProbeId id;
  final ProbeStatus status;
  final Map<String, Object?> data;
  Map<String, Object?> toJson() => {'status': status.name, 'data': data};
}
