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
}
