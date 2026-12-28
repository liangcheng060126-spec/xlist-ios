import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xlist/common/platform_capabilities.dart';
import 'database_service.dart';
import 'device_info_service.dart';
import 'download_service.dart';
import 'player_notification_service.dart';
import 'runtime_diagnostics.dart';

typedef LocalProbe = Future<ProbeResult> Function();

/// No network, DNS, permissions or plugin initialization. Probes only observe.
class RuntimeSelfCheck {
  RuntimeSelfCheck(
      {RuntimeDiagnostics? diagnostics,
      Map<ProbeId, LocalProbe>? probes,
      bool Function()? foreground,
      this.probeTimeout = const Duration(milliseconds: 1200),
      this.totalBudget = const Duration(seconds: 5)})
      : diagnostics = diagnostics ?? RuntimeDiagnostics.instance,
        _customProbes = probes,
        _foreground = foreground ??
            (() =>
                WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed);
  static final instance = RuntimeSelfCheck();
  final RuntimeDiagnostics diagnostics;
  final Map<ProbeId, LocalProbe>? _customProbes;
  final bool Function() _foreground;
  final Duration probeTimeout, totalBudget;
  Future<List<ProbeResult>>? _active;
  List<ProbeResult> lastResults = const [];
  DateTime? checkedAt;
  Timer? _automatic;
  bool _scheduled = false;

  void scheduleAfterFirstFrame() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _automatic = Timer(const Duration(seconds: 2), () {
        if (_foreground()) unawaited(run());
      });
    });
  }

  Future<List<ProbeResult>> run() {
    if (_active != null) return _active!;
    final future = _run();
    _active = future;
    unawaited(future.whenComplete(() {
      if (identical(_active, future)) _active = null;
    }));
    return future;
  }

  Future<List<ProbeResult>> _run() async {
    final generation = diagnostics.epoch;
    final probes = _customProbes ?? _probes();
    if (!_foreground()) return lastResults;
    final clock = Stopwatch()..start();
    // Concurrent local I/O keeps the overall check within budget even on failure.
    final results = await Future.wait(probes.entries.map((entry) async {
      if (!_foreground() || clock.elapsed >= totalBudget) {
        return ProbeResult(entry.key, ProbeStatus.unknown);
      }
      try {
        final remaining = totalBudget - clock.elapsed;
        return await entry
            .value()
            .timeout(remaining < probeTimeout ? remaining : probeTimeout);
      } catch (error) {
        return ProbeResult(entry.key, ProbeStatus.failed,
            {'failure': classifyFailure(error).name});
      }
    }));
    if (generation != diagnostics.epoch) return const [];
    if (!_foreground()) return lastResults;
    try {
      final remaining = totalBudget - clock.elapsed;
      if (remaining <= Duration.zero) {
        diagnostics.persistenceTimedOut();
      } else {
        await diagnostics.persist().timeout(remaining);
      }
    } on TimeoutException {
      diagnostics.persistenceTimedOut();
    } catch (_) {
      diagnostics.persistenceState = PersistenceState.failed;
    }
    if (generation != diagnostics.epoch) return const [];
    if (!_foreground()) return lastResults;
    final storage =
        results.indexWhere((r) => r.id == ProbeId.diagnostics_storage);
    if (storage >= 0) results[storage] = diagnostics.storageProbe();
    lastResults = List.unmodifiable(results);
    checkedAt = DateTime.now().toUtc();
    return lastResults;
  }

  Future<void> clear() async {
    _automatic?.cancel();
    lastResults = const [];
    checkedAt = null;
    await diagnostics.clear();
    // Old work observes the diagnostics epoch and cannot republish its results.
    final active = _active;
    if (active != null) await active;
  }

  static Future<ProbeResult> _adapter(
      ProbeId id, PlatformCapability cap, String name) async {
    if (simulated || !supportsPlatformChannel(cap)) {
      return ProbeResult(id, ProbeStatus.unknown);
    }
    if (!supportsIosChannel(cap)) return ProbeResult(id, ProbeStatus.unknown);
    final available =
        await CapabilityMethodChannel(name).invokeMethod<bool>('supported');
    return ProbeResult(
        id,
        available == true ? ProbeStatus.passed : ProbeStatus.degraded,
        {'available': available == true});
  }

  Map<ProbeId, LocalProbe> _probes() => {
        ProbeId.thumbnail_adapter: () => _adapter(ProbeId.thumbnail_adapter,
            PlatformCapability.videoThumbnails, 'io.xlist/video_thumbnail'),
        ProbeId.pip_support: () => _adapter(ProbeId.pip_support,
            PlatformCapability.pictureInPicture, 'io.xlist/picture_in_picture'),
        ProbeId.local_files_adapter: () => _adapter(ProbeId.local_files_adapter,
            PlatformCapability.localFiles, 'io.xlist/local_files'),
        ProbeId.app_build: () async {
          final info = await PackageInfo.fromPlatform();
          return ProbeResult(ProbeId.app_build, ProbeStatus.passed, {
            'version': info.version,
            'build': info.buildNumber,
            'gitRevision': const String.fromEnvironment('APP_GIT_REVISION',
                defaultValue: 'unknown'),
            'buildChannel': const String.fromEnvironment('APP_BUILD_CHANNEL',
                defaultValue: 'local'),
            'release': kReleaseMode,
          });
        },
        ProbeId.platform_identity: () async =>
            ProbeResult(ProbeId.platform_identity, ProbeStatus.passed, {
              'hostPlatform': hostPlatform.name,
              'capabilityProfile': capabilityProfile.name,
              'simulated': simulated,
            }),
        ProbeId.capabilities_snapshot: () async =>
            ProbeResult(ProbeId.capabilities_snapshot, ProbeStatus.passed, {
              'revision': capabilityRevision,
              'capabilities': {
                for (final cap in PlatformCapability.values)
                  cap.name: capabilityPolicy(cap).name
              },
            }),
        ProbeId.storage_support: () =>
            _storage(ProbeId.storage_support, getApplicationSupportDirectory),
        ProbeId.storage_documents: () => _storage(
            ProbeId.storage_documents, getApplicationDocumentsDirectory),
        ProbeId.storage_temporary: () =>
            _storage(ProbeId.storage_temporary, getTemporaryDirectory),
        ProbeId.diagnostics_storage: () async => diagnostics.storageProbe(),
        ProbeId.database_ready: () async {
          if (!Get.isRegistered<DatabaseService>()) {
            return ProbeResult(ProbeId.database_ready, ProbeStatus.unknown);
          }
          await DatabaseService.to.database.database.rawQuery('SELECT 1');
          return ProbeResult(ProbeId.database_ready, ProbeStatus.passed);
        },
        ProbeId.device_info_ready: () async =>
            !Get.isRegistered<DeviceInfoService>()
                ? ProbeResult(ProbeId.device_info_ready, ProbeStatus.unknown)
                : ProbeResult(
                    ProbeId.device_info_ready,
                    DeviceInfoService.to.initializationState ==
                            InitializationState.ready
                        ? ProbeStatus.passed
                        : ProbeStatus.degraded,
                    DeviceInfoService.to.safeSummary),
        ProbeId.audio_service_mode: () async {
          if (!Get.isRegistered<PlayerNotificationService>()) {
            return ProbeResult(ProbeId.audio_service_mode, ProbeStatus.unknown);
          }
          final service = PlayerNotificationService.to;
          return ProbeResult(
              ProbeId.audio_service_mode,
              service.runtimeMode == NotificationRuntimeMode.nativeAudioService
                  ? ProbeStatus.passed
                  : ProbeStatus.degraded,
              {
                'mode': service.runtimeMode.name,
                if (service.failure != null) 'failure': service.failure!.name
              });
        },
        ProbeId.download_init: () async => !Get.isRegistered<DownloadService>()
            ? ProbeResult(ProbeId.download_init, ProbeStatus.unknown)
            : ProbeResult(
                ProbeId.download_init,
                DownloadService.to.available
                    ? ProbeStatus.passed
                    : ProbeStatus.degraded,
                DownloadService.to.safeSummary),
        ProbeId.servers_summary: () async {
          if (!Get.isRegistered<DatabaseService>()) {
            return ProbeResult(ProbeId.servers_summary, ProbeStatus.unknown);
          }
          final rows = await DatabaseService.to.database.database
              .rawQuery('SELECT url FROM server');
          return ProbeResult(ProbeId.servers_summary, ProbeStatus.passed, {
            'count': rows.length,
            'servers': summarizeServers(rows.map((r) => r['url']))
          });
        },
        ProbeId.session_previous: () async => ProbeResult(
            ProbeId.session_previous,
            diagnostics.previous.isEmpty
                ? ProbeStatus.untested
                : ProbeStatus.passed,
            {'previous': diagnostics.previous}),
        ProbeId.session_current: () async => ProbeResult(
            ProbeId.session_current,
            ProbeStatus.passed,
            {'current': diagnostics.snapshot()}),
      };

  static Future<ProbeResult> _storage(
      ProbeId id, Future<Directory> Function() directory) async {
    final dir = await directory();
    final random = Random.secure();
    final suffix = List.generate(
            12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    final file = File('${dir.path}/.selfcheck-$suffix');
    bool readable = false, deleted = false;
    try {
      await file.writeAsBytes([27, 81, 3, 144], flush: true);
      final bytes = await file.readAsBytes();
      readable = listEquals(bytes, [27, 81, 3, 144]);
    } finally {
      if (await file.exists()) await file.delete();
      deleted = !await file.exists();
    }
    return ProbeResult(
        id,
        readable && deleted ? ProbeStatus.passed : ProbeStatus.failed,
        {'writable': true, 'readable': readable, 'deleted': deleted});
  }

  static Map<String, Object?> classifyServer(Object? raw) {
    try {
      final uri = raw is String ? Uri.tryParse(raw) : null;
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.port < 1 ||
          uri.port > 65535) {
        return {
          'scheme': 'invalid',
          'address': 'invalid',
          'port': 0,
          'hasBasePath': false
        };
      }
      var host = uri.host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
      final zone = host.indexOf('%');
      if (zone >= 0) host = host.substring(0, zone);
      final ip = InternetAddress.tryParse(host);
      String address;
      if (host == 'localhost' || (ip?.isLoopback ?? false)) {
        address = 'loopback';
      } else if (ip == null) {
        address = 'hostname';
      } else {
        var bytes = ip.rawAddress;
        // IPv4-mapped IPv6 must use the embedded IPv4 classification.
        if (bytes.length == 16 &&
            bytes.take(10).every((v) => v == 0) &&
            bytes[10] == 255 &&
            bytes[11] == 255) bytes = bytes.sublist(12);
        final v4 = bytes.length == 4;
        if (v4 && bytes[0] == 127) {
          address = 'loopback';
        } else if ((v4 && bytes[0] == 169 && bytes[1] == 254) ||
            (!v4 && bytes[0] == 254 && (bytes[1] & 192) == 128)) {
          address = 'linkLocal';
        } else if ((v4 &&
                (bytes[0] == 10 ||
                    (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
                    (bytes[0] == 192 && bytes[1] == 168))) ||
            (!v4 && (bytes[0] & 254) == 252)) {
          address = 'private';
        } else {
          address = 'public';
        }
      }
      return {
        'scheme': uri.scheme,
        'port': uri.port,
        'address': address,
        'hasBasePath': uri.path.isNotEmpty && uri.path != '/'
      };
    } catch (_) {
      return {
        'scheme': 'invalid',
        'address': 'invalid',
        'port': 0,
        'hasBasePath': false
      };
    }
  }

  static List<Map<String, Object?>> summarizeServers(Iterable<Object?> urls) {
    final groups = <String, Map<String, Object?>>{};
    for (final url in urls) {
      final row = classifyServer(url);
      final key =
          '${row['scheme']}:${row['port']}:${row['address']}:${row['hasBasePath']}';
      // Bound cardinality; an overflow group carries no identifying information.
      final group = groups.putIfAbsent(
          groups.containsKey(key) || groups.length < 31 ? key : 'other',
          () => groups.length < 31 || groups.containsKey(key)
              ? {...row, 'count': 0}
              : {'scheme': 'other', 'address': 'other', 'count': 0});
      group['count'] = (group['count'] as int) + 1;
    }
    return groups.values.toList();
  }
}
