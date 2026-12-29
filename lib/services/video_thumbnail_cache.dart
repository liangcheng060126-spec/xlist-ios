import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'runtime_diagnostics.dart';
import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/storages/user_storage.dart';
import 'package:xlist/common/platform_features.dart';

/// Coalesce duplicate frames and bound decoder/network work while scrolling.
class LocalThumbnailRequest {
  LocalThumbnailRequest(this.future, this._cancel);
  final Future<String?> future;
  final void Function() _cancel;
  bool _released = false;
  void cancel() {
    if (!_released) {
      _released = true;
      _cancel();
    }
  }
}

typedef OriginalImageLease = Future<String?> Function(
    Future<String?> Function(String path) generate);

enum _ThumbnailPhase { queued, networkRead, localLease, nativeGenerating }

class _ThumbnailJob {
  _ThumbnailJob(this.key, this.readTask);
  final String key;
  LanThumbnailReadTask readTask;
  final completer = Completer<String?>();
  late Future<void> Function() run;
  bool cancelled = false;
  _ThumbnailPhase phase = _ThumbnailPhase.queued;
  OriginalImageLease? withOriginal;
}

class _ThumbnailLoad {
  _ThumbnailLoad(this.task);
  final LanThumbnailReadTask task;
  bool cancelled = false;
  Timer? _timer;
  Completer<void>? _pause;

  Future<void> pause() {
    final ready = Completer<void>();
    _pause = ready;
    _timer = Timer(const Duration(milliseconds: 120), () {
      _timer = null;
      _pause = null;
      ready.complete();
    });
    return ready.future;
  }

  void cancel() {
    cancelled = true;
    task.cancel();
    _timer?.cancel();
    _timer = null;
    final paused = _pause;
    _pause = null;
    if (paused != null && !paused.isCompleted) paused.complete();
  }
}

class VideoThumbnailCache {
  static const storageChannel =
      CapabilityMethodChannel('io.xlist/cache_storage');
  static final instance = VideoThumbnailCache();
  final MethodChannel channel;
  final int concurrency;
  final int maxPending;
  int get _pendingLimit => maxPending.clamp(1, 24);
  final _pending = <String, _ThumbnailJob>{};
  final _consumers = <String, Set<Object>>{};
  final _loads = <String, Set<_ThumbnailLoad>>{};
  final _cancelling = <String, Future<void>>{};
  final _failures = <String, DateTime>{};
  final _queue = Queue<_ThumbnailJob>();
  Completer<void> _capacity = Completer<void>();

  void _wakeCapacity() {
    final waiting = _capacity;
    _capacity = Completer<void>();
    if (!waiting.isCompleted) waiting.complete();
  }

  Future<String>? _directory;
  int _active = 0;
  int _generation = 0;
  final _running = <Future<void>>{};
  Future<void>? _clearing;

  VideoThumbnailCache(
      {this.channel = const CapabilityMethodChannel('io.xlist/video_thumbnail'),
      this.concurrency = 2,
      this.maxPending = 24});

  Future<String?> load(
          String identity, Future<MediaRequest?> Function() resolve,
          {Future<String?> Function(
                  String directory, String key, LanThumbnailReadTask task)?
              sharedRead,
          String? format}) =>
      _load(identity, (_) async {
        final request = await resolve();
        return request == null
            ? null
            : {
                'url': request.url,
                'headers':
                    supportsIosChannel(PlatformCapability.videoThumbnails)
                        ? request.nativeHeaders
                        : request.headers,
                'format': format
              };
      }, sharedRead: sharedRead);

  Future<bool> _validCache(File file) async {
    if (!await file.exists() || await file.length() == 0) return false;
    if (!supportsIosChannel(PlatformCapability.videoThumbnails)) return true;
    try {
      if (await file.length() > 4 * 1024 * 1024) return false;
      final codec = await ui.instantiateImageCodec(await file.readAsBytes(),
          targetWidth: 16, targetHeight: 16);
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
      return true;
    } catch (_) {
      await file.delete();
      return false;
    }
  }

  static String _localIdentity(
          String uri, String name, int size, int modified) =>
      'local-frame-v1|$uri|$name|$size|$modified';
  static String _key(String identity) =>
      sha256.convert(utf8.encode(identity)).toString();

  LocalThumbnailRequest requestLocal(
      {required String uri,
      required String name,
      required int size,
      required int modified}) {
    return _consumer(
        _localIdentity(uri, name, size, modified),
        () => _forLocal(
            uri: uri,
            name: name,
            size: size,
            modified: modified,
            waitForCapacity: true));
  }

  LocalThumbnailRequest _consumer(
      String identity, Future<String?> Function() start) {
    final key = _key(identity);
    final consumer = Object();
    (_consumers[key] ??= <Object>{}).add(consumer);
    final cancelled = Completer<String?>();
    return LocalThumbnailRequest(Future.any([start(), cancelled.future]), () {
      if (!cancelled.isCompleted) cancelled.complete(null);
      final consumers = _consumers[key];
      consumers?.remove(consumer);
      if (consumers?.isEmpty == true) {
        _consumers.remove(key);
        unawaited(_cancelKey(key));
      }
    });
  }

  /// Visible consumers wait for capacity rather than becoming permanent icons.
  LocalThumbnailRequest requestObject(String path, ObjectModel object) {
    final image = imageThumbnailEnabled &&
        object.name != null &&
        _imageName(object.name!);
    final identity = '${image ? 'image-v1|' : ''}${identityFor(path, object)}';
    return _consumer(
        identity,
        () => image
            ? imageForObject(path, object)
            : _forObject(path, object, waitForCapacity: true));
  }

  static bool _imageName(String name) => PreviewHelper.isImage(name);

  Future<void> cancelLocal(String uri, String name, int size, int modified) =>
      _consumers.containsKey(_key(_localIdentity(uri, name, size, modified)))
          ? Future<void>.value()
          : _cancelKey(_key(_localIdentity(uri, name, size, modified)));

  Future<void> _cancelKey(String key) async {
    final running = _pending[key];
    // Android has no per-key cancellation. Keep the decoder and its shared
    // result registered until it finishes, so a returning row joins it.
    if (running?.phase == _ThumbnailPhase.nativeGenerating &&
        !supportsIosChannel(PlatformCapability.videoThumbnails)) return;
    for (final load in _loads[key] ?? <_ThumbnailLoad>{}) {
      load.cancel();
    }
    _failures.remove(key);
    _wakeCapacity();
    final job = _pending.remove(key);
    if (job == null) return;
    job.cancelled = true;
    job.readTask.cancel();
    _queue.remove(job);
    _wakeCapacity();
    _drain();
    if (!job.completer.isCompleted) job.completer.complete(null);
    RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_cancelled);
    if (job.phase != _ThumbnailPhase.nativeGenerating ||
        !supportsIosChannel(PlatformCapability.videoThumbnails)) return;
    final cancellation =
        channel.invokeMethod<void>('cancel', {'key': key}).catchError((_) {});
    _cancelling[key] = cancellation;
    await cancellation;
    if (identical(_cancelling[key], cancellation)) _cancelling.remove(key);
  }

  Future<String?> _load(String identity,
      Future<Map<String, dynamic>?> Function(LanThumbnailReadTask) resolve,
      {Future<String?> Function(
              String directory, String key, LanThumbnailReadTask task)?
          sharedRead,
      OriginalImageLease? withOriginal,
      Future<Map<String, dynamic>?> Function(LanThumbnailReadTask)? fallback,
      bool Function()? isCurrent,
      bool waitForCapacity = false,
      bool debounce = false,
      void Function(String)? onGenerated}) async {
    final key = _key(identity);
    final generation = _generation;
    final ticket = _ThumbnailLoad(LanThumbnailReadTask(
        generation: generation, isCurrent: () => generation == _generation));
    (_loads[key] ??= <_ThumbnailLoad>{}).add(ticket);
    bool obsolete() =>
        ticket.cancelled || !ticket.task.valid || !(isCurrent?.call() ?? true);
    final stopAccountListener = isCurrent == null
        ? null
        : GetStorage('UserStorage').listen(() {
            if (!isCurrent()) unawaited(_cancelKey(key));
          });
    try {
      final clearing = _clearing;
      if (clearing != null) {
        await clearing;
        if (obsolete()) return null;
      }
      _directory ??= channel.invokeMethod<String>('cacheDirectory').then((v) {
        if (v == null) throw StateError('No thumbnail cache');
        return v;
      });
      final directory = await _directory!;
      if (obsolete()) return null;
      final cached = File('$directory/$key.jpg');
      if (await _validCache(cached)) {
        if (obsolete()) return null;
        RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_cache_hit);
        if (supportsIosChannel(PlatformCapability.videoThumbnails)) {
          unawaited(channel
              .invokeMethod<void>('touch', {'key': key}).catchError((_) {}));
        }
        return cached.path;
      }
      if (obsolete()) return null;
      if (debounce) {
        // A cancelled row never starts a network request during a fast fling.
        await ticket.pause();
        if (obsolete()) return null;
      }
      while (waitForCapacity &&
          _pending.length >= _pendingLimit &&
          !_pending.containsKey(key)) {
        await _capacity.future;
        if (obsolete()) return null;
      }
      final existing = _pending[key];
      if (existing != null) {
        if (withOriginal != null &&
            existing.withOriginal == null &&
            {_ThumbnailPhase.queued, _ThumbnailPhase.networkRead}
                .contains(existing.phase)) {
          // Preserve the result channel for every waiting list consumer. Only
          // retire the transport; this job will continue using the reader lease.
          existing.withOriginal = withOriginal;
          existing.readTask.cancel();
        }
        return await existing.completer.future;
      }
      final failed = _failures[key];
      if (failed != null && DateTime.now().difference(failed).inSeconds < 30) {
        return null;
      }
      if (_pending.length >= _pendingLimit) return null;
      final job = _ThumbnailJob(
          key,
          LanThumbnailReadTask(
              generation: generation, isCurrent: () => !obsolete()))
        ..withOriginal = withOriginal;
      _pending[key] = job;
      var retry = false;
      job.run = () async {
        if (job.cancelled || obsolete()) {
          if (identical(_pending[key], job)) _pending.remove(key);
          if (!job.completer.isCompleted) job.completer.complete(null);
          _wakeCapacity();
          return;
        }
        String? output;
        bool retryable = false;
        bool generated = false;
        bool published = false;
        try {
          job.phase = _ThumbnailPhase.networkRead;
          try {
            if (supportsAndroidChannel(PlatformCapability.cacheStorage)) {
              output = await storageChannel
                  .invokeMethod<String>('restore', {'key': key});
            }
          } catch (_) {}
          if (output == null && job.withOriginal == null) {
            try {
              output = await sharedRead?.call(directory, key, job.readTask);
              published = output != null;
            } catch (_) {
              if (job.withOriginal == null) rethrow;
            }
          }
          Map<String, dynamic>? request;
          if (output == null &&
              !job.cancelled &&
              !obsolete() &&
              job.withOriginal == null) {
            try {
              request = await resolve(job.readTask);
            } catch (_) {
              if (job.withOriginal == null) rethrow;
            }
          }
          if (job.cancelled || obsolete()) {
            request = null;
            output = null;
            retryable = true;
            RuntimeDiagnostics.instance
                .record(RuntimeEvent.thumbnail_cancelled);
          }
          await _cancelling[key];
          Future<String?> generate(Map<String, dynamic> request) async {
            if (job.cancelled || obsolete()) return null;
            job.phase = _ThumbnailPhase.nativeGenerating;
            generated = true;
            RuntimeDiagnostics.instance
                .record(RuntimeEvent.thumbnail_generate_attempt);
            final native = channel.invokeMethod<String>(
                request['_image'] == true ? 'generateImage' : 'generate', {
              'key': key,
              ...request,
            });
            final result = await (supportsIosChannel(
                    PlatformCapability.videoThumbnails)
                ? native.timeout(const Duration(seconds: 35),
                    onTimeout: () async {
                    await channel.invokeMethod<void>('cancel', {'key': key});
                    throw TimeoutException('Thumbnail generation timed out');
                  })
                : native);
            if (request['_image'] == true &&
                result != null &&
                !await LanThumbnailStore.decodableJpeg(
                    await File(result).readAsBytes())) {
              await File(result).delete();
              return null;
            }
            return result;
          }

          if (output == null && !job.cancelled && !obsolete()) {
            final lease = job.withOriginal;
            if (lease != null) {
              job.phase = _ThumbnailPhase.localLease;
              output = await lease(
                  (path) => generate({'path': path, '_image': true}));
              // The reader may close while acquiring its lease. A still-visible
              // list consumer can resume the remote path with a fresh transport.
              if (output == null && !job.cancelled && !obsolete()) {
                job.withOriginal = null;
                job.readTask = LanThumbnailReadTask(
                    generation: generation, isCurrent: () => !obsolete());
                job.phase = _ThumbnailPhase.networkRead;
                final next = await resolve(job.readTask);
                if (next != null) output = await generate(next);
              }
            } else if (request != null) {
              try {
                output = await generate(request);
              } catch (error) {
                if (fallback == null ||
                    error is PlatformException &&
                        {'CANCELLED', 'BUSY'}.contains(error.code)) rethrow;
              }
              if (output == null &&
                  fallback != null &&
                  !obsolete() &&
                  !job.cancelled) {
                job.phase = _ThumbnailPhase.networkRead;
                Map<String, dynamic>? next;
                try {
                  next = await fallback(job.readTask);
                } catch (_) {
                  if (job.withOriginal == null) rethrow;
                }
                if (job.withOriginal != null) {
                  job.phase = _ThumbnailPhase.localLease;
                  output = await job.withOriginal!(
                      (path) => generate({'path': path, '_image': true}));
                } else if (next != null) {
                  output = await generate(next);
                }
              }
            }
          }
          if (output != null && !await File(output).exists()) output = null;
        } catch (error) {
          final code = error is PlatformException ? error.code : '';
          retryable = {'CANCELLED', 'BUSY'}.contains(code);
          retry = retryable && !job.cancelled && !obsolete();
          RuntimeDiagnostics.instance.record(code == 'CANCELLED'
              ? RuntimeEvent.thumbnail_cancelled
              : {'UNSUPPORTED_FORMAT', 'AUTH_HLS_UNSUPPORTED'}.contains(code)
                  ? RuntimeEvent.thumbnail_unsupported
                  : RuntimeEvent.thumbnail_failed);
          output = null;
        }
        if (job.cancelled || obsolete()) {
          output = null;
          retryable = true;
        }
        if (output != null &&
            supportsIosChannel(PlatformCapability.videoThumbnails)) {
          try {
            await channel.invokeMethod<void>('touch', {
              'key': key,
              if (published) 'published': true,
            });
          } catch (_) {}
        }
        if (output != null && generated) {
          RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_generated);
          if (!job.cancelled && !obsolete()) onGenerated?.call(output);
        }
        if (output == null && !retryable) _failures[key] = DateTime.now();
        if (_failures.length > 128) _failures.remove(_failures.keys.first);
        if (identical(_pending[key], job)) _pending.remove(key);
        _wakeCapacity();
        if (!job.completer.isCompleted) job.completer.complete(output);
      };
      _queue.add(job);
      _drain();
      final result = await job.completer.future;
      if (retry && waitForCapacity && !obsolete()) {
        await ticket.pause();
        if (obsolete()) return null;
        return await _load(identity, resolve,
            sharedRead: sharedRead,
            withOriginal: withOriginal,
            fallback: fallback,
            isCurrent: isCurrent,
            waitForCapacity: true,
            onGenerated: onGenerated);
      }
      return result;
    } catch (_) {
      _directory = null;
      return null;
    } finally {
      stopAccountListener?.call();
      final loads = _loads[key];
      loads?.remove(ticket);
      if (loads?.isEmpty == true) _loads.remove(key);
    }
  }

  void _drain() {
    while (_active < concurrency.clamp(1, 2) && _queue.isNotEmpty) {
      _active++;
      final task = _queue.removeFirst();
      late Future<void> running;
      running = task.run().whenComplete(() {
        _running.remove(running);
        _active--;
        _wakeCapacity();
        _drain();
      });
      _running.add(running);
      unawaited(running);
    }
  }

  static String identityFor(String path, ObjectModel object) {
    final user = Get.find<UserStorage>();
    return sha256
        .convert(utf8.encode(
            '${user.serverId.val}|${user.serverUrl.val}|${user.id.val}|${user.token.val}|'
            '$path|${object.name}|${object.size}|${object.modified?.toIso8601String()}'))
        .toString();
  }

  Future<String?> forObject(String path, ObjectModel object) =>
      _forObject(path, object);

  Future<String?> _forObject(String path, ObjectModel object,
      {bool waitForCapacity = false}) async {
    if (!supportsPlatformChannel(PlatformCapability.videoThumbnails)) {
      return null;
    }
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val;
    final serverId = user.serverId.val;
    final token = user.token.val;
    final account = '${user.serverId.val}:${user.id.val}';
    final generation = _generation;
    bool accountChanged() =>
        server != user.serverUrl.val ||
        token != user.token.val ||
        account != '${user.serverId.val}:${user.id.val}';
    Future<ObjectModel>? metadata;
    late LanThumbnailReadTask readTask;
    Future<ObjectModel> detail() => metadata ??= _objectDetail(path, object,
                server: server,
                serverId: serverId,
                token: token,
                account: account,
                task: readTask)
            .catchError((Object error, StackTrace stack) {
          metadata = null;
          Error.throwWithStackTrace(error, stack);
        });
    final shared = LanThumbnailStore(
        server: server,
        token: token,
        account: account,
        serverId: serverId,
        parent: path,
        detail: detail,
        isCurrent: () => generation == _generation);
    final file = await _load(identityFor(path, object), (task) async {
      readTask = task;
      if (accountChanged()) return null;
      final item = await detail();
      if (accountChanged()) return null;
      final request = MediaRequest.resolve(item.rawUrl,
          serverUrl: server,
          token: token,
          account: account,
          provider: item.provider);
      return request == null
          ? null
          : {
              'url': request.url,
              'headers': supportsIosChannel(PlatformCapability.videoThumbnails)
                  ? request.nativeHeaders
                  : request.headers,
              'format': _format(object.name ?? ''),
            };
    },
        sharedRead: supportsPlatformChannel(PlatformCapability.videoThumbnails)
            ? (directory, key, task) {
                readTask = task;
                return shared.read(directory, key, task);
              }
            : null,
        isCurrent: () => !accountChanged(),
        waitForCapacity: waitForCapacity,
        debounce: waitForCapacity);
    if (accountChanged()) return null;
    if (file != null &&
        supportsPlatformChannel(PlatformCapability.videoThumbnails)) {
      unawaited(shared.save(file));
    }
    if (file != null &&
        supportsAndroidChannel(PlatformCapability.cacheStorage)) {
      unawaited(storageChannel.invokeMethod('save',
          {'name': File(file).uri.pathSegments.last}).catchError((_) => null));
    }
    return file;
  }

  LanThumbnailStore _imageStore(String path, ObjectModel object) {
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val;
    final serverId = user.serverId.val;
    final generation = _generation;
    return LanThumbnailStore(
        server: server,
        token: user.token.val,
        account: '${user.serverId.val}:${user.id.val}',
        serverId: serverId,
        parent: path,
        isCurrent: () => generation == _generation,
        detail: () => LanThumbnailStore.localDetail(
            server: server, serverId: serverId, parent: path, object: object));
  }

  Future<ObjectModel> _objectDetail(String path, ObjectModel object,
      {required String server,
      required int serverId,
      required String token,
      required String account,
      required LanThumbnailReadTask task}) async {
    final user = Get.find<UserStorage>();
    void check() {
      if (!task.valid ||
          user.serverUrl.val != server ||
          user.serverId.val != serverId ||
          user.token.val != token ||
          '${user.serverId.val}:${user.id.val}' != account) {
        throw StateError('Thumbnail request retired');
      }
    }

    check();
    final lan = imageStoreEnabled;
    if (object.rawUrl?.isNotEmpty == true &&
        (!lan || object.provider != null)) {
      return object;
    }
    final password = await DownloadHelper.directoryPassword(serverId, path);
    check();
    // Isolate this bounded request from global account interceptors/retries.
    final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10)))
      ..httpClientAdapter = DioService.to.dio.httpClientAdapter;
    final response = await dio
        .post('$server/api/fs/get',
            data: {
              'path':
                  '${path.endsWith('/') ? path : '$path/'}${object.name ?? ''}',
              'password': password
            },
            options: Options(
                headers: {'Authorization': token}, followRedirects: false),
            cancelToken: task.cancelToken)
        .timeout(const Duration(seconds: 10), onTimeout: () {
      task.cancel();
      throw TimeoutException('Thumbnail metadata timed out');
    });
    check();
    final body = response.data;
    if (body is! Map || body['code'] != 200 || body['data'] is! Map) {
      throw StateError('No thumbnail metadata');
    }
    return ObjectModel.fromJson(Map<String, dynamic>.from(body['data']));
  }

  /// Local ImageIO is independent from the opt-in NAS store.
  bool get imageGenerationEnabled =>
      supportsIosChannel(PlatformCapability.videoThumbnails);
  bool get imageThumbnailEnabled => imageGenerationEnabled || imageStoreEnabled;
  bool get imageStoreEnabled =>
      supportsPlatformChannel(PlatformCapability.videoThumbnails) &&
      Get.isRegistered<PreferencesStorage>() &&
      Get.find<PreferencesStorage>().lanThumbnailStore.val;

  Future<String?> cachedImageForObject(String path, ObjectModel object) async {
    if (!imageGenerationEnabled) return null;
    final generation = _generation;
    try {
      if (_clearing != null) await _clearing;
      _directory ??=
          channel.invokeMethod<String>('cacheDirectory').then((value) {
        if (value == null) throw StateError('No thumbnail cache');
        return value;
      });
      final directory = await _directory!;
      final key = _key('image-v1|${identityFor(path, object)}');
      final file = File('$directory/$key.jpg');
      if (!await _validCache(file) || generation != _generation) return null;
      RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_cache_hit);
      unawaited(
          channel.invokeMethod<void>('touch', {'key': key}).catchError((_) {}));
      return file.path;
    } catch (_) {
      return null;
    }
  }

  Future<String?> imageForObject(String path, ObjectModel object) async {
    if (!imageGenerationEnabled) {
      // Preserve Android's opt-in NAS image read without invoking ImageIO.
      if (!imageStoreEnabled) return null;
      final store = _imageStore(path, object);
      final identity = 'image-v1|${identityFor(path, object)}';
      final result = await _load(identity, (_) async => null,
          sharedRead: store.readImage, waitForCapacity: true);
      _failures.remove(_key(identity));
      return store.enabled ? result : null;
    }
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val, token = user.token.val;
    final serverId = user.serverId.val;
    final account = '$serverId:${user.id.val}';
    final generation = _generation;
    bool current() =>
        user.serverUrl.val == server &&
        user.token.val == token &&
        '${user.serverId.val}:${user.id.val}' == account;
    Future<ObjectModel>? metadata;
    late LanThumbnailReadTask readTask;
    Future<ObjectModel> detail() => metadata ??= _objectDetail(path, object,
                server: server,
                serverId: serverId,
                token: token,
                account: account,
                task: readTask)
            .catchError((Object error, StackTrace stack) {
          metadata = null;
          Error.throwWithStackTrace(error, stack);
        });
    final store = LanThumbnailStore(
        server: server,
        token: token,
        account: account,
        serverId: serverId,
        parent: path,
        detail: detail,
        isCurrent: () => generation == _generation);
    Future<Map<String, dynamic>?> original(LanThumbnailReadTask task) async {
      readTask = task;
      if (!current()) return null;
      final item = await detail();
      if (!current()) return null;
      final request = MediaRequest.resolve(item.rawUrl,
          serverUrl: server,
          token: token,
          account: account,
          provider: item.provider);
      return request == null
          ? null
          : {
              '_image': true,
              'url': request.url,
              'headers': request.nativeHeaders,
            };
    }

    final thumb = MediaRequest.resolve(object.thumb,
        serverUrl: server,
        token: token,
        account: account,
        provider: object.provider);
    final result = await _load(
        'image-v1|${identityFor(path, object)}',
        (task) async => thumb == null
            ? await original(task)
            : {
                '_image': true,
                'url': thumb.url,
                'headers': thumb.nativeHeaders,
              },
        fallback: thumb == null ? null : original,
        sharedRead: (directory, key, task) {
          readTask = task;
          return store.readImage(directory, key, task);
        },
        isCurrent: current,
        waitForCapacity: true,
        debounce: true,
        onGenerated: (file) {
          if (current() && generation == _generation && store.enabled) {
            unawaited(store.saveImage(file));
          }
        });
    if (!current() || generation != _generation) return null;
    return result;
  }

  /// Only the local ImageIO phase holds a lease on the original image.
  Future<String?> generateViewedImage(
      String path, ObjectModel object, String original) async {
    final request =
        requestViewedImage(path, object, (generate) => generate(original));
    try {
      return await request.future;
    } finally {
      request.cancel();
    }
  }

  LocalThumbnailRequest requestViewedImage(
      String path, ObjectModel object, OriginalImageLease withOriginal) {
    if (!imageGenerationEnabled) {
      return LocalThumbnailRequest(Future.value(), () {});
    }
    final identity = 'image-v1|${identityFor(path, object)}';
    final key = _key(identity);
    _failures.remove(key);
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val, token = user.token.val;
    final serverId = user.serverId.val;
    final account = '${user.serverId.val}:${user.id.val}';
    var released = false;
    Future<String?> lease(Future<String?> Function(String) generate) =>
        released ? Future.value(null) : withOriginal(generate);
    final request = _consumer(
        identity,
        () => _load(identity, (task) async {
              final item = await _objectDetail(path, object,
                  server: server,
                  serverId: serverId,
                  token: token,
                  account: account,
                  task: task);
              final source = MediaRequest.resolve(item.rawUrl,
                  serverUrl: server,
                  token: token,
                  account: account,
                  provider: item.provider);
              return source == null
                  ? null
                  : {
                      '_image': true,
                      'url': source.url,
                      'headers': source.nativeHeaders,
                    };
            },
                withOriginal: lease,
                isCurrent: () =>
                    server == user.serverUrl.val &&
                    token == user.token.val &&
                    account == '${user.serverId.val}:${user.id.val}',
                waitForCapacity: true));
    return LocalThumbnailRequest(request.future, () {
      released = true;
      final job = _pending[key];
      if (job != null &&
          identical(job.withOriginal, lease) &&
          {_ThumbnailPhase.queued, _ThumbnailPhase.networkRead}
              .contains(job.phase)) {
        job.withOriginal = null;
        job.readTask = LanThumbnailReadTask(
            generation: job.readTask.generation,
            isCurrent: job.readTask.isCurrent);
      }
      request.cancel();
    });
  }

  Future<void> saveViewedImage(
          String path, ObjectModel object, String thumbnail) =>
      _imageStore(path, object).saveImage(thumbnail);

  Future<Map<String, int>> cacheStats() async {
    if (!supportsIosChannel(PlatformCapability.videoThumbnails))
      return {'bytes': 0, 'count': 0};
    final stats =
        await channel.invokeMapMethod<String, dynamic>('cacheStats') ?? {};
    var bytes = (stats['bytes'] as num?)?.toInt() ?? 0;
    var count = (stats['count'] as num?)?.toInt() ?? 0;
    for (final directory in await _imageDirectories()) {
      if (!await directory.exists()) continue;
      await for (final file
          in directory.list(recursive: true, followLinks: false)) {
        if (file is File) {
          bytes += await file.length();
          count++;
        }
      }
    }
    return {'bytes': bytes, 'count': count};
  }

  Future<List<Directory>> _imageDirectories() async {
    final temporary = await getTemporaryDirectory();
    return [
      Directory('${temporary.path}/xlist_image_previews'),
      Directory('${temporary.path}/libCachedImageData')
    ];
  }

  Future<void> clearCache() {
    final existing = _clearing;
    if (existing != null) return existing;
    late Future<void> clearing;
    clearing = _clearCache().whenComplete(() {
      if (identical(_clearing, clearing)) _clearing = null;
    });
    _clearing = clearing;
    return clearing;
  }

  Future<void> _clearCache() async {
    if (!supportsIosChannel(PlatformCapability.videoThumbnails)) return;
    _generation++;
    _wakeCapacity();
    await Future.wait({..._loads.keys, ..._pending.keys}.map(_cancelKey));
    // Cancellation completes consumer futures early. Wait for old NAS writes
    // and renames themselves before removing any cache directory.
    await Future.wait(_running.toList());
    _directory = null;
    _failures.clear();
    await channel.invokeMethod<void>('clearCache');
    for (final directory in await _imageDirectories()) {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  static String _format(String name) => name.split('.').last.toLowerCase();
  Future<String?> forLocal(
          {required String uri,
          required String name,
          required int size,
          required int modified}) =>
      _forLocal(uri: uri, name: name, size: size, modified: modified);

  Future<String?> _forLocal(
      {required String uri,
      required String name,
      required int size,
      required int modified,
      bool waitForCapacity = false}) async {
    if (!supportsPlatformChannel(PlatformCapability.videoThumbnails)) {
      return null;
    }
    final value = Uri.tryParse(uri);
    if (value == null ||
        !['file', 'content', 'xlist-local'].contains(value.scheme)) return null;
    return _load(
        _localIdentity(uri, name, size, modified),
        (_) async => {
              'url': uri,
              'headers': <String, String>{},
              'format': _format(name),
            },
        waitForCapacity: waitForCapacity);
  }
}
