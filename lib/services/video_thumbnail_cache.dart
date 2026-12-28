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
class VideoThumbnailCache {
  static const storageChannel = CapabilityMethodChannel('io.xlist/cache_storage');
  static final instance = VideoThumbnailCache();
  final MethodChannel channel;
  final int concurrency;
  final int maxPending;
  final _pending = <String, Future<String?>>{};
  final _failures = <String, DateTime>{};
  final _queue = Queue<Future<void> Function()>();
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
                'headers': request.headers,
                'format': format
              };
      }, sharedRead: sharedRead);

  Future<String?> _load(
      String identity, Future<Map<String, dynamic>?> Function() resolve,
      {Future<String?> Function(String directory, String key)?
          sharedRead}) async {
    final key = sha256.convert(utf8.encode(identity)).toString();
    try {
      _directory ??= channel.invokeMethod<String>('cacheDirectory').then((v) {
        if (v == null) throw StateError('No thumbnail cache');
        return v;
      });
      final directory = await _directory!;
      final cached = File('$directory/$key.jpg');
      if (await cached.exists() && await cached.length() > 0)
        return cached.path;
      final existing = _pending[key];
      if (existing != null) return existing;
      final failed = _failures[key];
      if (failed != null && DateTime.now().difference(failed).inSeconds < 30)
        return null;
      if (_pending.length >= maxPending) return null;
      final completer = Completer<String?>();
      _pending[key] = completer.future;
      _queue.add(() async {
        String? output;
        try {
          try {
            output = await storageChannel
                .invokeMethod<String>('restore', {'key': key});
          } catch (_) {}
          output ??= await sharedRead?.call(directory, key);
          final request = output == null ? await resolve() : null;
          if (request != null) {
            output = await channel.invokeMethod<String>('generate', {
              'key': key,
              ...request,
            }).timeout(const Duration(seconds: 20));
          }
          if (output != null && !await File(output).exists()) output = null;
        } catch (_) {
          output = null;
        }
        if (output == null) _failures[key] = DateTime.now();
        if (_failures.length > 128) _failures.remove(_failures.keys.first);
        _pending.remove(key);
        completer.complete(output);
      });
      _drain();
      return completer.future;
    } catch (_) {
      _directory = null;
      return null;
    }
  }

  void _drain() {
    while (_active < concurrency && _queue.isNotEmpty) {
      _active++;
      final task = _queue.removeFirst();
      unawaited(task().whenComplete(() {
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
    if (!supportsAndroidChannel(PlatformCapability.videoThumbnails)) return null;
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val;
    final token = user.token.val;
    final account = '${user.serverId.val}:${user.id.val}';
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
      if (server != user.serverUrl.val || token != user.token.val) return null;
      final item = await detail();
      if (server != user.serverUrl.val || token != user.token.val) return null;
      return MediaRequest.resolve(item.rawUrl,
          serverUrl: server,
          token: token,
          account: account,
          provider: item.provider);
    }, sharedRead: shared.read, format: _format(object.name ?? ''));
    if (file != null) {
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
    if (!supportsAndroidChannel(PlatformCapability.videoThumbnails)) return null;
    final value = Uri.tryParse(uri);
    if (value == null || !['file', 'content'].contains(value.scheme))
      return null;
    return _load(
        'local-frame-v1|$uri|$name|$size|$modified',
        () async => {
              'url': uri,
              'headers': <String, String>{},
              'format': _format(name),
            });
  }
}
