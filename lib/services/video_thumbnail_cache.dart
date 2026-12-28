import 'dart:ui' as ui;
import 'runtime_diagnostics.dart';
import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/helper/media_request.dart';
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

class _ThumbnailJob {
  _ThumbnailJob(this.key);
  final String key;
  final completer = Completer<String?>();
  late Future<void> Function() run;
  bool cancelled = false, generating = false;
}

class _ThumbnailLoad {
  bool cancelled = false;
}

class VideoThumbnailCache {
  static const storageChannel =
      CapabilityMethodChannel('io.xlist/cache_storage');
  static final instance = VideoThumbnailCache();
  final MethodChannel channel;
  final int concurrency;
  final int maxPending;
  final _pending = <String, _ThumbnailJob>{};
  final _consumers = <String, Set<Object>>{};
  final _loads = <String, Set<_ThumbnailLoad>>{};
  final _cancelling = <String, Future<void>>{};
  final _failures = <String, DateTime>{};
  final _queue = Queue<_ThumbnailJob>();
  Future<String>? _directory;
  int _active = 0;

  VideoThumbnailCache(
      {this.channel = const CapabilityMethodChannel('io.xlist/video_thumbnail'),
      this.concurrency = 2,
      this.maxPending = 24});

  Future<String?> load(
          String identity, Future<MediaRequest?> Function() resolve,
          {Future<String?> Function(String directory, String key)? sharedRead,
          String? format}) =>
      _load(identity, () async {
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
    final key = _key(_localIdentity(uri, name, size, modified));
    final consumer = Object();
    (_consumers[key] ??= <Object>{}).add(consumer);
    return LocalThumbnailRequest(
        forLocal(uri: uri, name: name, size: size, modified: modified), () {
      final consumers = _consumers[key];
      consumers?.remove(consumer);
      if (consumers?.isEmpty == true) {
        _consumers.remove(key);
        unawaited(_cancelKey(key));
      }
    });
  }

  Future<void> cancelLocal(String uri, String name, int size, int modified) =>
      _consumers.containsKey(_key(_localIdentity(uri, name, size, modified)))
          ? Future<void>.value()
          : _cancelKey(_key(_localIdentity(uri, name, size, modified)));

  Future<void> _cancelKey(String key) async {
    for (final load in _loads[key] ?? <_ThumbnailLoad>{}) {
      load.cancelled = true;
    }
    _failures.remove(key);
    final job = _pending.remove(key);
    if (job == null) return;
    job.cancelled = true;
    _queue.remove(job);
    if (!job.completer.isCompleted) job.completer.complete(null);
    RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_cancelled);
    if (!job.generating ||
        !supportsPlatformChannel(PlatformCapability.videoThumbnails)) return;
    final cancellation =
        channel.invokeMethod<void>('cancel', {'key': key}).catchError((_) {});
    _cancelling[key] = cancellation;
    await cancellation;
    if (identical(_cancelling[key], cancellation)) _cancelling.remove(key);
  }

  Future<String?> _load(
      String identity, Future<Map<String, dynamic>?> Function() resolve,
      {Future<String?> Function(String directory, String key)?
          sharedRead}) async {
    final key = _key(identity);
    final ticket = _ThumbnailLoad();
    (_loads[key] ??= <_ThumbnailLoad>{}).add(ticket);
    bool obsolete() => ticket.cancelled;
    try {
      _directory ??= channel.invokeMethod<String>('cacheDirectory').then((v) {
        if (v == null) throw StateError('No thumbnail cache');
        return v;
      });
      final directory = await _directory!;
      if (obsolete()) return null;
      final cached = File('$directory/$key.jpg');
      if (await _validCache(cached)) {
        RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_cache_hit);
        return cached.path;
      }
      if (obsolete()) return null;
      final existing = _pending[key];
      if (existing != null) return await existing.completer.future;
      final failed = _failures[key];
      if (failed != null && DateTime.now().difference(failed).inSeconds < 30) {
        return null;
      }
      if (_pending.length >= maxPending) return null;
      final job = _ThumbnailJob(key);
      _pending[key] = job;
      job.run = () async {
        if (job.cancelled || obsolete()) return;
        String? output;
        bool retryable = false;
        bool generated = false;
        try {
          try {
            if (supportsAndroidChannel(PlatformCapability.cacheStorage)) {
              output = await storageChannel
                  .invokeMethod<String>('restore', {'key': key});
            }
          } catch (_) {}
          output ??= await sharedRead?.call(directory, key);
          var request = output == null ? await resolve() : null;
          if (job.cancelled || obsolete()) {
            request = null;
            output = null;
            retryable = true;
            RuntimeDiagnostics.instance
                .record(RuntimeEvent.thumbnail_cancelled);
          }
          await _cancelling[key];
          if (request != null && !job.cancelled && !obsolete()) {
            job.generating = true;
            generated = true;
            RuntimeDiagnostics.instance
                .record(RuntimeEvent.thumbnail_generate_attempt);
            output = await channel.invokeMethod<String>('generate', {
              'key': key,
              ...request,
            }).timeout(const Duration(seconds: 20));
          }
          if (output != null && !await File(output).exists()) output = null;
        } catch (error) {
          final code = error is PlatformException ? error.code : '';
          retryable = {'CANCELLED', 'BUSY'}.contains(code);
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
        if (output != null && generated) {
          RuntimeDiagnostics.instance.record(RuntimeEvent.thumbnail_generated);
        }
        if (output == null && !retryable) _failures[key] = DateTime.now();
        if (_failures.length > 128) _failures.remove(_failures.keys.first);
        if (identical(_pending[key], job)) _pending.remove(key);
        if (!job.completer.isCompleted) job.completer.complete(output);
      };
      _queue.add(job);
      _drain();
      return await job.completer.future;
    } catch (_) {
      _directory = null;
      return null;
    } finally {
      final loads = _loads[key];
      loads?.remove(ticket);
      if (loads?.isEmpty == true) _loads.remove(key);
    }
  }

  void _drain() {
    while (_active < concurrency && _queue.isNotEmpty) {
      _active++;
      final task = _queue.removeFirst();
      unawaited(task.run().whenComplete(() {
        _active--;
        _drain();
      }));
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

  Future<String?> forObject(String path, ObjectModel object) async {
    if (!supportsPlatformChannel(PlatformCapability.videoThumbnails)) {
      return null;
    }
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val;
    final token = user.token.val;
    final account = '${user.serverId.val}:${user.id.val}';
    bool accountChanged() =>
        server != user.serverUrl.val ||
        token != user.token.val ||
        account != '${user.serverId.val}:${user.id.val}';
    Future<ObjectModel>? metadata;
    Future<ObjectModel> detail() =>
        metadata ??= object.rawUrl?.isNotEmpty == true
            ? Future.value(object)
            : DownloadHelper.getDownloadUrl(path, object.name ?? '');
    final shared = LanThumbnailStore(
        server: server,
        token: token,
        account: account,
        serverId: user.serverId.val,
        parent: path,
        detail: detail);
    final file = await load(identityFor(path, object), () async {
      if (accountChanged()) return null;
      final item = await detail();
      if (accountChanged()) return null;
      return MediaRequest.resolve(item.rawUrl,
          serverUrl: server,
          token: token,
          account: account,
          provider: item.provider);
    },
        sharedRead: supportsAndroidChannel(PlatformCapability.videoThumbnails)
            ? shared.read
            : null,
        format: _format(object.name ?? ''));
    if (accountChanged()) return null;
    if (file != null &&
        supportsAndroidChannel(PlatformCapability.cacheStorage)) {
      shared.save(file);
      unawaited(storageChannel.invokeMethod('save',
          {'name': File(file).uri.pathSegments.last}).catchError((_) => null));
    }
    return file;
  }

  static String _format(String name) => name.split('.').last.toLowerCase();
  Future<String?> forLocal(
      {required String uri,
      required String name,
      required int size,
      required int modified}) async {
    if (!supportsPlatformChannel(PlatformCapability.videoThumbnails)) {
      return null;
    }
    final value = Uri.tryParse(uri);
    if (value == null ||
        !['file', 'content', 'xlist-local'].contains(value.scheme)) return null;
    return _load(
        _localIdentity(uri, name, size, modified),
        () async => {
              'url': uri,
              'headers': <String, String>{},
              'format': _format(name),
            });
  }
}
