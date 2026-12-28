import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/video-thumbnails');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('xlist-thumbnail-test-');
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });
  MediaRequest request() => MediaRequest.resolve('/video.mp4?sign=a%2Bb',
      serverUrl: 'https://alist.example', token: 'secret')!;

  test(
      'local consumers share work; only the last release cancels native generation',
      () async {
    final started = Completer<void>(), frame = Completer<String?>();
    var cancels = 0, generates = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      if (call.method == 'cancel') {
        cancels++;
        if (!frame.isCompleted) frame.complete(null);
        return null;
      }
      generates++;
      started.complete();
      return frame.future;
    });
    final cache = VideoThumbnailCache(channel: channel);
    LocalThumbnailRequest consumer() => cache.requestLocal(
        uri: 'xlist-local://files/movie',
        name: 'movie.mp4',
        size: 1,
        modified: 1);
    final first = consumer(), second = consumer();
    await started.future;
    first.cancel();
    expect(cancels, 0);
    second.cancel();
    await Future.wait([first.future, second.future]);
    expect(cancels, 1);
    expect(generates, 1);
    second.cancel();
    expect(cancels, 1);
  });

  test(
      'cancel before cache lookup finishes does not cancel a replacement generation',
      () async {
    final directoryGate = Completer<String>();
    var generates = 0, cancels = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directoryGate.future;
      if (call.method == 'cancel') {
        cancels++;
        return null;
      }
      generates++;
      return null;
    });
    final cache = VideoThumbnailCache(channel: channel);
    LocalThumbnailRequest consumer() => cache.requestLocal(
        uri: 'xlist-local://files/movie',
        name: 'movie.mp4',
        size: 1,
        modified: 1);
    final old = consumer();
    old.cancel();
    final replacement = consumer();
    directoryGate.complete(directory.path);
    await Future.wait([old.future, replacement.future]);
    expect(generates, 1);
    expect(cancels, 0);
    replacement.cancel();
  });

  test('cancelled queued local work leaves capacity for the next request',
      () async {
    final started = Completer<void>(), frame = Completer<String?>();
    final sources = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      if (call.method == 'cancel') {
        if (!frame.isCompleted) frame.complete(null);
        return null;
      }
      sources.add(call.arguments['url'] as String);
      if (sources.length == 1) {
        started.complete();
        return frame.future;
      }
      return null;
    });
    final cache =
        VideoThumbnailCache(channel: channel, concurrency: 1, maxPending: 2);
    LocalThumbnailRequest consumer(String name) => cache.requestLocal(
        uri: 'xlist-local://files/$name',
        name: '$name.mp4',
        size: 1,
        modified: 1);
    final first = consumer('first');
    await started.future;
    final cancelled = consumer('cancelled');
    cancelled.cancel();
    await cancelled.future;
    final next = consumer('next');
    frame.complete(null);
    await Future.wait([first.future, next.future]);
    expect(sources, ['xlist-local://files/first', 'xlist-local://files/next']);
    first.cancel();
    next.cancel();
  });

  test('iOS thumbnails preserve Baidu UA while omitting exact defaults',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final headers = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      headers.add(call.arguments['headers'] as Map);
      return null;
    });
    try {
      final cache = VideoThumbnailCache(channel: channel);
      for (final host in ['cdn.example', 'a.baidupcs.com']) {
        await cache.load(
            host,
            () async => MediaRequest.resolve('https://$host/video',
                serverUrl: 'https://alist.example'));
      }
      expect(headers, [
        {},
        {'User-Agent': 'pan.baidu.com'}
      ]);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('shared directory cache is used before starting a video decoder',
      () async {
    var decodes = 0;
    var resolves = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      decodes++;
      return null;
    });
    final cache = VideoThumbnailCache(channel: channel);
    final result = await cache.load('shared-video', () async {
      resolves++;
      return request();
    }, sharedRead: (path, key) async {
      final file = File('$path/$key.jpg');
      await file.writeAsBytes([255, 216, 255, 217]);
      return file.path;
    });
    expect(result, isNotNull);
    expect(decodes, 0);
    expect(resolves, 0);
  });

  test('duplicate and cached covers resolve video metadata only once',
      () async {
    var generates = 0;
    var resolves = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      generates++;
      final args = Map<String, dynamic>.from(call.arguments);
      expect(args['key'], matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(args['key'], isNot(contains('secret')));
      expect(args['url'], 'https://alist.example/video.mp4?sign=a%2Bb');
      expect(args['headers']['Authorization'], 'secret');
      final path = '${directory.path}/${args['key']}.jpg';
      await File(path).writeAsBytes([1, 2, 3]);
      return path;
    });
    final cache = VideoThumbnailCache(channel: channel);
    Future<MediaRequest?> source() async {
      resolves++;
      return request();
    }

    final paths = await Future.wait([
      cache.load('account/path/video', source),
      cache.load('account/path/video', source)
    ]);
    expect(paths[0], isNotNull);
    expect(paths[0], paths[1]);
    expect(await cache.load('account/path/video', source), paths[0]);
    expect(generates, 1);
    expect(resolves, 1);
  });

  test('scrolling is limited to two concurrent decoders', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    var active = 0;
    var peak = 0;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      active++;
      calls++;
      if (active > peak) peak = active;
      if (calls == 2) started.complete();
      await gate.future;
      active--;
      return null;
    });
    final cache = VideoThumbnailCache(channel: channel);
    final tasks =
        List.generate(6, (i) => cache.load('file-$i', () async => request()));
    await started.future.timeout(const Duration(seconds: 5));
    expect(calls, 2);
    gate.complete();
    await Future.wait(tasks);
    expect(calls, 6);
    expect(peak, 2);
  });

  test('failed decodes are briefly cached instead of retried on every rebuild',
      () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      calls++;
      throw PlatformException(code: 'UNSUPPORTED_VIDEO');
    });
    final cache = VideoThumbnailCache(channel: channel);
    expect(await cache.load('bad-video', () async => request()), isNull);
    expect(await cache.load('bad-video', () async => request()), isNull);
    expect(calls, 1);
  });
  test('AVI hint survives signed URLs without a filename extension', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      expect(call.arguments['format'], 'avi');
      expect(call.arguments['headers']['Authorization'], 'secret');
      return null;
    });
    final cache = VideoThumbnailCache(channel: channel);
    await cache.load(
        'avi-source',
        () async => MediaRequest.resolve('/stream/opaque?sign=private',
            serverUrl: 'https://alist.example', token: 'secret'),
        format: 'avi');
  });
  test('local AVI frames coalesce and invalidate when metadata changes',
      () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      calls++;
      expect(call.arguments['format'], 'avi');
      expect(call.arguments['headers'], isEmpty);
      expect(call.arguments['url'], 'content://provider/document/opaque');
      final file = File('${directory.path}/${call.arguments['key']}.jpg');
      await file.writeAsBytes([1, 2, 3]);
      return file.path;
    });
    final cache = VideoThumbnailCache(channel: channel);
    Future<String?> frame(int modified) => cache.forLocal(
        uri: 'content://provider/document/opaque',
        name: 'Movie.AVI',
        size: 2048,
        modified: modified);
    final pair = await Future.wait([frame(1), frame(1)]);
    expect(pair[0], isNotNull);
    expect(pair[0], pair[1]);
    expect(calls, 1);
    expect(await frame(1), pair[0]);
    expect(calls, 1);
    expect(await frame(2), isNot(pair[0]));
    expect(calls, 2);
    expect(
        await cache.forLocal(
            uri: 'https://server/a.avi', name: 'a.avi', size: 1, modified: 0),
        isNull);
    expect(calls, 2);
  });
  test('iOS regenerates a damaged cache without Android storage channel calls',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var generations = 0, storage = 0;
    messenger.setMockMethodCallHandler(VideoThumbnailCache.storageChannel,
        (_) async {
      storage++;
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      generations++;
      final path = '${directory.path}/${call.arguments['key']}.jpg';
      await File(path).writeAsBytes(generations == 1
          ? [1, 2, 3]
          : base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aG1kAAAAASUVORK5CYII='));
      return path;
    });
    try {
      final cache = VideoThumbnailCache(channel: channel);
      final first = await cache.forLocal(
          uri: 'xlist-local://files/a.mp4',
          name: 'a.mp4',
          size: 1,
          modified: 1);
      expect(first, isNotNull);
      await cache.forLocal(
          uri: 'xlist-local://files/a.mp4',
          name: 'a.mp4',
          size: 1,
          modified: 1);
      expect(generations, 2);
      expect(storage, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(
          VideoThumbnailCache.storageChannel, null);
    }
  });
  test('queue saturation can be retried after an in-flight task completes',
      () async {
    final gate = Completer<void>(), started = Completer<void>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cacheDirectory') return directory.path;
      calls++;
      if (!started.isCompleted) started.complete();
      await gate.future;
      return null;
    });
    final cache =
        VideoThumbnailCache(channel: channel, maxPending: 1, concurrency: 1);
    final first = cache.load('first', () async => request());
    await started.future;
    expect(await cache.load('retry', () async => request()), isNull);
    gate.complete();
    await first;
    await cache.load('retry', () async => request());
    expect(calls, 2);
  });
}
