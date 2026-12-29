import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/pages/setting/controller.dart';
import 'package:xlist/pages/image_preview/controller.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/storages/index.dart';

class _Passwords extends Fake implements PasswordManagerDao {
  @override
  Future<List<PasswordManagerEntity>?> findPasswordManagerByPath(
          int serverId, String path) async =>
      path == '/private-directory'
          ? [
              PasswordManagerEntity(
                  serverId: serverId,
                  path: path,
                  password: 'directory-secret-$serverId')
            ]
          : [];
}

class _Db extends Fake implements XlistDatabase {
  @override
  final PasswordManagerDao passwordManagerDao = _Passwords();
}

class _Database extends DatabaseService {
  @override
  final XlistDatabase database = _Db();
}

class _Dio extends DioService {
  @override
  final Dio dio = Dio();
}

class _Settings extends SettingController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _Adapter implements HttpClientAdapter {
  final calls = <RequestOptions>[];
  bool existing = false, redirect = false, deny = false;
  String? directoryProvider = 'Local', thumbnailProvider = 'Local';
  bool corrupt = false, readCancelled = false;
  bool oversized = false, metadataCancelled = false, readerMetadata = false;
  Completer<void>? metadataStarted, metadataGate;
  void Function(RequestOptions)? afterRequest;
  Completer<void>? putGate, putStarted;
  Completer<void>? readGate, readStarted;
  int activePuts = 0, maxPuts = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    calls.add(options);
    afterRequest?.call(options);
    if (options.uri.path == '/api/fs/get' &&
        !(options.data as Map)['path']
            .toString()
            .contains('/.xlist-thumbnails') &&
        metadataGate != null) {
      if (metadataStarted?.isCompleted == false) metadataStarted!.complete();
      await Future.any<void>([
        metadataGate!.future,
        if (cancelFuture != null)
          cancelFuture.then((_) {
            metadataCancelled = true;
          }),
      ]);
      return ResponseBody.fromString(
          jsonEncode({'code': 503, 'data': null}), 200,
          headers: {
            'content-type': ['application/json']
          });
    }
    if (options.method == 'PUT') {
      activePuts++;
      if (activePuts > maxPuts) maxPuts = activePuts;
      if (putStarted?.isCompleted == false) putStarted!.complete();
      await putGate?.future;
      activePuts--;
    }
    if (redirect)
      return ResponseBody.fromString('', 302, headers: {
        'location': ['https://public.invalid/image.jpg']
      });
    if (options.uri.path == '/thumb.jpg') {
      if (readStarted?.isCompleted == false) readStarted!.complete();
      await (readGate == null
          ? Future<void>.value()
          : Future.any<void>([
              readGate!.future,
              if (cancelFuture != null)
                cancelFuture.then((_) {
                  readCancelled = true;
                })
            ]));
      return ResponseBody.fromBytes(
          oversized
              ? List.filled(512 * 1024 + 1, 0)
              : corrupt
                  ? [255, 216, 0, 0, 255, 217]
                  : _jpeg,
          200,
          headers: {
            'content-type': ['image/jpeg'],
            if (oversized) 'content-length': ['${512 * 1024 + 1}'],
          });
    }
    var code = 200;
    Map<String, dynamic>? data;
    if (readerMetadata && options.uri.path == '/api/me') {
      data = {'role': 2, 'permission': 0};
    } else if (readerMetadata &&
        options.uri.path == '/api/fs/get' &&
        !(options.data as Map)['path']
            .toString()
            .contains('/.xlist-thumbnails')) {
      data = {
        'name': 'large.jpg',
        'size': 1234,
        'type': 2,
        'provider': 'Local',
        'raw_url': 'http://192.168.1.2/original.jpg'
      };
    } else if (options.uri.path.endsWith('/get')) {
      final directory = (options.data as Map)['path']
          .toString()
          .endsWith('/.xlist-thumbnails');
      code = directory || existing ? 200 : 404;
      data = {
        'raw_url': 'http://192.168.1.2/thumb.jpg',
        'provider': directory ? directoryProvider : thumbnailProvider
      };
    } else if (deny && options.uri.path.endsWith('/mkdir')) {
      code = 403;
    }
    return ResponseBody.fromString(
        jsonEncode({'code': code, 'message': '', 'data': data}), 200,
        headers: {
          'content-type': ['application/json']
        });
  }

  @override
  void close({bool force = false}) {}
}

// A real 1x1 JPEG, encoded by Pillow (including valid tables and scan data).
final _jpeg = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AL+AD//Z');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const native = MethodChannel('io.xlist/video_thumbnail');
  late Directory root;
  late _Adapter adapter;
  late UserStorage user;
  late File jpeg;
  var androidCalls = 0;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('xlist-budget-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path);
    for (final name in ['GetStorage', 'PreferencesStorage', 'UserStorage']) {
      await GetStorage(name, root.path).initStorage;
    }
  });
  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    Get.testMode = true;
    user = Get.put(UserStorage());
    user.serverUrl.val = 'http://192.168.1.2';
    user.token.val = 'token';
    user.id.val = 'one';
    user.serverId.val = 4;
    Get.put(PreferencesStorage()).lanThumbnailStore.val = true;
    Get.put<DatabaseService>(_Database());
    final dio = Get.put<DioService>(_Dio());
    adapter = _Adapter();
    dio.dio.httpClientAdapter = adapter;
    jpeg = await File('${root.path}/source.jpg').writeAsBytes(_jpeg);
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory')
        return (await Directory('${root.path}/thumbnails').create()).path;
      if (call.method == 'cacheStats') return {'bytes': 7, 'count': 1};
      return null;
    });
    androidCalls = 0;
    messenger.setMockMethodCallHandler(VideoThumbnailCache.storageChannel,
        (_) async {
      androidCalls++;
      return null;
    });
  });
  tearDown(() async {
    Get.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  ObjectModel object() => ObjectModel()
    ..name = 'large.jpg'
    ..size = 50 * 1024 * 1024
    ..provider = 'Local'
    ..rawUrl = 'http://192.168.1.2/original.jpg';
  LanThumbnailStore store(String parent) => LanThumbnailStore(
      server: user.serverUrl.val,
      token: user.token.val,
      account: '4:one',
      serverId: 4,
      parent: parent,
      detail: () async => object());
  test(
      'iOS reads NAS image before generating and never calls Android cache storage',
      () async {
    adapter.existing = true;
    final cache = VideoThumbnailCache();
    final file = await cache.imageForObject('/read', object());
    expect(file, isNotNull);
    expect(await File(file!).readAsBytes(), _jpeg);
    expect(adapter.calls.any((call) => call.uri.path == '/api/fs/get'), isTrue);
    expect(
        adapter.calls.every((call) => call.followRedirects == false), isTrue);
    expect(androidCalls, 0);
  });
  test(
      'NAS disabled still generates a phone image thumbnail from a remote original',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    final folder = await Directory('${root.path}/nas-disabled').create();
    var generations = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        expect(call.arguments['url'], object().rawUrl);
        expect(call.arguments['path'], isNull);
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final cache = VideoThumbnailCache();
    expect(cache.imageStoreEnabled, isFalse);
    expect(await cache.imageForObject('/no-nas', object()), isNotNull);
    expect(generations, 1);
    expect(adapter.calls, isEmpty);
  });
  test('a NAS miss generates locally and asynchronously publishes image-v1',
      () async {
    final folder = await Directory('${root.path}/nas-miss').create();
    var generations = 0;
    final published = Completer<void>();
    adapter.afterRequest = (request) {
      if (request.uri.path.endsWith('/rename') && !published.isCompleted)
        published.complete();
    };
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final cache = VideoThumbnailCache();
    final output = await cache.imageForObject('/nas-miss', object());
    expect(output, isNotNull);
    await published.future.timeout(const Duration(seconds: 5));
    expect(generations, 1);
    expect(adapter.calls.any((call) => call.method == 'PUT'), isTrue);
    expect((adapter.calls.last.data as Map)['name'],
        '${LanThumbnailPolicy.imageKey(object())}.jpg');
    adapter.calls.clear();
    expect(await cache.imageForObject('/nas-miss', object()), output);
    expect(generations, 1);
  });
  test('NAS policy checks, reads and writes share one metadata detail future',
      () async {
    adapter.existing = true;
    var resolutions = 0;
    final shared = LanThumbnailStore(
        server: user.serverUrl.val,
        token: user.token.val,
        account: '4:one',
        serverId: 4,
        parent: '/metadata-once',
        detail: () async {
          resolutions++;
          return object();
        });
    expect(await shared.allowed(), isTrue);
    expect(await shared.readImage(root.path, 'c' * 64), isNotNull);
    await shared.saveImage(jpeg.path);
    expect(resolutions, 1);
  });
  test(
      'a retired cache epoch cannot rename an old NAS upload and removes staging',
      () async {
    var current = true;
    final shared = LanThumbnailStore(
        server: user.serverUrl.val,
        token: user.token.val,
        account: '4:one',
        serverId: 4,
        parent: '/retired-upload',
        detail: () async => object(),
        isCurrent: () => current);
    adapter.putGate = Completer<void>();
    adapter.putStarted = Completer<void>();
    final saving = shared.saveImage(jpeg.path);
    await adapter.putStarted!.future;
    current = false;
    adapter.putGate!.complete();
    await saving;
    expect(adapter.calls.any((call) => call.uri.path.endsWith('/rename')),
        isFalse);
    expect(
        adapter.calls.any((call) => call.uri.path.endsWith('/remove')), isTrue);
  });
  test('iOS video NAS reads are enabled without Android restore or save',
      () async {
    adapter.existing = true;
    final video = object()..name = 'movie.mp4';
    final cache = VideoThumbnailCache();
    expect(await cache.forObject('/video-read', video), isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(adapter.calls.any((call) => call.uri.path == '/api/fs/get'), isTrue);
    expect(androidCalls, 0);
  });
  test(
      'image writes stage and rename only after missing checks; every request blocks redirects',
      () async {
    await store('/write').saveImage(jpeg.path);
    final paths = adapter.calls.map((call) => call.uri.path).toList();
    expect(paths, [
      '/api/fs/get',
      '/api/fs/mkdir',
      '/api/fs/get',
      '/api/fs/put',
      '/api/fs/get',
      '/api/fs/rename'
    ]);
    expect(adapter.calls.every((call) => !call.followRedirects), isTrue);
    final put =
        adapter.calls.firstWhere((call) => call.uri.path.endsWith('/put'));
    expect(Uri.decodeComponent(put.headers['File-Path'] as String),
        contains('.tmp'));
    expect((adapter.calls.last.data as Map)['name'],
        '${LanThumbnailPolicy.imageKey(object())}.jpg');
  });
  for (final provider in <String?>['Aliyundrive', null]) {
    test('Local original refuses a thumbnail directory mounted as $provider',
        () async {
      adapter.directoryProvider = provider;
      await store('/foreign-mount-$provider').saveImage(jpeg.path);
      expect(adapter.calls.any((call) => call.uri.path.endsWith('/mkdir')),
          isTrue);
      expect(
          adapter.calls.where((call) => call.uri.path.endsWith('/get')).any(
              (call) => (call.data as Map)['path']
                  .toString()
                  .endsWith('/.xlist-thumbnails')),
          isTrue);
      expect(
          adapter.calls.any((call) =>
              call.method == 'PUT' || call.uri.path.endsWith('/rename')),
          isFalse);
    });
    test('NAS read refuses the actual thumbnail provider $provider', () async {
      adapter.existing = true;
      adapter.thumbnailProvider = provider;
      expect(await store('/foreign-read-$provider').read(root.path, 'a' * 64),
          isNull);
      expect(
          adapter.calls.any((call) => call.uri.path == '/thumb.jpg'), isFalse);
    });
  }
  test(
      'clearing while a NAS download is in flight cancels it and leaves disk empty',
      () async {
    adapter.existing = true;
    adapter.readGate = Completer<void>();
    adapter.readStarted = Completer<void>();
    final cache = VideoThumbnailCache();
    final loading = cache.imageForObject('/clear-nas', object());
    await adapter.readStarted!.future;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'clearCache') {
        final directory = Directory('${root.path}/thumbnails');
        if (await directory.exists()) await directory.delete(recursive: true);
      }
      return null;
    });
    await cache.clearCache();
    adapter.readGate!.complete();
    expect(await loading, isNull);
    expect(adapter.readCancelled, isTrue);
    final directory = Directory('${root.path}/thumbnails');
    expect(await directory.exists() ? await directory.list().toList() : [],
        isEmpty);
  });
  test(
      'viewed-image generation retires a NAS read without waiting on its download',
      () async {
    adapter.existing = true;
    adapter.readGate = Completer<void>();
    adapter.readStarted = Completer<void>();
    final folder = await Directory('${root.path}/viewed-frames').create();
    var generations = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        expect(call.arguments['path'], jpeg.path);
        final file = await File('${folder.path}/${call.arguments['key']}.jpg')
            .writeAsBytes(_jpeg);
        return file.path;
      }
      return null;
    });
    final cache = VideoThumbnailCache();
    final reading = cache.imageForObject('/viewed-lease', object());
    await adapter.readStarted!.future;
    try {
      final file =
          await cache.generateViewedImage('/viewed-lease', object(), jpeg.path);
      expect(file, isNotNull);
      expect(generations, 1);
      expect(adapter.readGate!.isCompleted, isFalse);
      expect(adapter.readCancelled, isTrue);
      expect(await reading, file);
      expect(await File((await reading)!).readAsBytes(), _jpeg);
      expect(adapter.calls.any((call) => call.method == 'PUT'), isFalse);
    } finally {
      adapter.readGate!.complete();
    }
  });
  for (final image in [true, false]) {
    for (final switchServer in [true, false]) {
      test(
          '${image ? 'image' : 'video'} metadata ${switchServer ? 'account switch' : 'scroll cancel'} releases its execution slot without retrying a new server',
          () async {
        Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
        adapter.metadataStarted = Completer<void>();
        adapter.metadataGate = Completer<void>();
        final folder =
            await Directory('${root.path}/metadata-$image-$switchServer')
                .create();
        messenger.setMockMethodCallHandler(native, (call) async {
          if (call.method == 'cacheDirectory') return folder.path;
          if (call.method == 'generateImage' || call.method == 'generate') {
            return (await File('${folder.path}/${call.arguments['key']}.jpg')
                    .writeAsBytes(_jpeg))
                .path;
          }
          return null;
        });
        final cache = VideoThumbnailCache(concurrency: 1);
        final missing = object()..rawUrl = null;
        if (!image) missing.name = 'movie.mp4';
        final old = cache.requestObject('/private-directory', missing);
        await adapter.metadataStarted!.future
            .timeout(const Duration(seconds: 2));
        final sent = adapter.calls.single;
        expect(sent.uri.toString(), 'http://192.168.1.2/api/fs/get');
        expect(sent.headers['Authorization'], 'token');
        expect(sent.data['path'], '/private-directory/${missing.name}');
        expect(sent.data['password'], 'directory-secret-4');
        expect(sent.followRedirects, isFalse);
        expect(sent.receiveTimeout, const Duration(seconds: 10));
        if (switchServer) {
          user.serverUrl.val = 'http://192.168.1.99';
          user.token.val = 'replacement';
          user.serverId.val = 99;
          user.id.val = 'two';
        } else {
          old.cancel();
        }
        expect(await old.future.timeout(const Duration(seconds: 1)), isNull);
        final next = cache.requestObject('/next', object()..name = 'next.jpg');
        expect(
            await next.future.timeout(const Duration(seconds: 2)), isNotNull);
        expect(adapter.metadataCancelled, isTrue);
        expect(adapter.metadataGate!.isCompleted, isFalse);
        expect(adapter.calls, hasLength(1));
        adapter.metadataGate!.complete();
        old.cancel();
        next.cancel();
      });
    }
  }

  test(
      'oversized NAS download cancels only its child token and falls back to ImageIO',
      () async {
    adapter.existing = true;
    adapter.oversized = true;
    final folder = await Directory('${root.path}/oversized-nas').create();
    var generated = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generated++;
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final task = LanThumbnailReadTask(generation: 1, isCurrent: () => true);
    expect(
        await store('/oversize-parent').readImage(folder.path, 'e' * 64, task),
        isNull);
    expect(task.valid, isTrue);
    expect(task.cancelToken.isCancelled, isFalse);
    final nas = adapter.calls.last;
    expect(nas.cancelToken!.isCancelled, isTrue);
    expect(identical(nas.cancelToken, task.cancelToken), isFalse);
    final output = await VideoThumbnailCache()
        .imageForObject('/oversize-fallback', object());
    expect(output, isNotNull);
    expect(await File(output!).readAsBytes(), _jpeg);
    expect(generated, 1);
  });

  test(
      'a new NAS publication requests immediate native maintenance; cache hits do not',
      () async {
    adapter.existing = true;
    final folder =
        await Directory('${root.path}/published-maintenance').create();
    final touches = <Map>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'touch') touches.add(call.arguments as Map);
      return null;
    });
    final cache = VideoThumbnailCache();
    final first = await cache.imageForObject('/published', object());
    expect(first, isNotNull);
    expect(touches.single['published'], isTrue);
    expect(await cache.imageForObject('/published', object()), first);
    await Future<void>.delayed(Duration.zero);
    expect(touches, hasLength(2));
    expect(touches.last['published'], isNull);
  });

  test(
      'reader joins an active native generation without replacing it or acquiring an original lease',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    final folder = await Directory('${root.path}/native-join').create();
    final started = Completer<void>(), gate = Completer<void>();
    var generations = 0, leases = 0, cancels = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'cancel') cancels++;
      if (call.method == 'generateImage') {
        generations++;
        started.complete();
        await gate.future;
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final cache = VideoThumbnailCache();
    final list = cache.requestObject('/native-join', object());
    await started.future;
    final reader =
        cache.requestViewedImage('/native-join', object(), (generate) {
      leases++;
      return generate(jpeg.path);
    });
    gate.complete();
    expect(await reader.future, await list.future);
    expect(generations, 1);
    expect(leases, 0);
    expect(cancels, 0);
    reader.cancel();
    list.cancel();
  });

  test(
      'viewed originals acquire leases only after a slot and cancelled queued tasks never acquire',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    final folder = await Directory('${root.path}/queued-reader').create();
    final started = Completer<void>(), gate = Completer<void>();
    var leases = 0, activeLeases = 0, generations = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        if (generations == 1) {
          started.complete();
          await gate.future;
        }
        if (call.arguments['path'] != null) expect(activeLeases, 1);
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final cache = VideoThumbnailCache(concurrency: 1);
    final blocker = cache.requestObject('/occupied', object());
    await started.future;
    Future<String?> lease(Future<String?> Function(String) generate) async {
      leases++;
      activeLeases++;
      try {
        return await generate(jpeg.path);
      } finally {
        activeLeases--;
      }
    }

    final cancelled =
        cache.requestViewedImage('/cancelled-reader', object(), lease);
    final waiting =
        cache.requestViewedImage('/waiting-reader', object(), lease);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(leases, 0);
    cancelled.cancel();
    expect(await cancelled.future, isNull);
    gate.complete();
    expect(await blocker.future, isNotNull);
    expect(await waiting.future, isNotNull);
    expect(leases, 1);
    expect(activeLeases, 0);
    expect(generations, 2);
    blocker.cancel();
    waiting.cancel();
  });

  testWidgets(
      'closing the reader cancels queued viewed work before acquiring or downloading an original',
      (tester) async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    adapter.readerMetadata = true;
    final folder = (await tester
        .runAsync(() => Directory('${root.path}/controller-queue').create()))!;
    final gate = Completer<void>();
    var generations = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        await gate.future;
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    await tester.runAsync(() => VideoThumbnailCache.instance.clearCache());
    await tester
        .pumpWidget(const GetMaterialApp(home: Scaffold(body: Text('home'))));
    unawaited(
        Get.to<void>(() => const Scaffold(body: Text('reader')), arguments: {
      'path': '/controller-reader',
      'name': 'large.jpg',
      'objects': [object()],
    }));
    await tester.pumpAndSettle();
    final controller = ImagePreviewController();
    final blockers = <LocalThumbnailRequest>[];
    try {
      await tester.runAsync(controller.loadImages);
      expect(controller.ready.value, isTrue);
      expect(controller.pictures, hasLength(1));
      blockers.add(
          VideoThumbnailCache.instance.requestObject('/block-1', object()));
      blockers.add(
          VideoThumbnailCache.instance.requestObject('/block-2', object()));
      for (var i = 0; i < 40 && generations < 2; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(generations, 2);
      controller.pictures.single.onLoaded!();
      await tester.pump(const Duration(milliseconds: 20));
      expect(generations, 2);
      expect(adapter.calls.any((call) => call.uri.path == '/original.jpg'),
          isFalse);
      controller.onDelete();
      gate.complete();
      var completed = false;
      final results = Future.wait(blockers.map((request) => request.future))
          .then((_) => completed = true);
      for (var i = 0; i < 40 && !completed; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(completed, isTrue);
      await results;
      expect(generations, 2);
      expect(adapter.calls.any((call) => call.uri.path == '/original.jpg'),
          isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      if (!gate.isCompleted) gate.complete();
      if (!controller.isClosed) controller.onDelete();
      for (final request in blockers) {
        request.cancel();
      }
      await tester.runAsync(() => VideoThumbnailCache.instance.clearCache());
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('closing a queued reader preserves a list subscription for the same key',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    final folder = await Directory('${root.path}/cancel-reader-list').create();
    final started = Completer<void>(), gate = Completer<void>();
    var generations = 0, leases = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        generations++;
        if (generations == 1) {
          started.complete();
          await gate.future;
        }
        expect(call.arguments['path'], isNull);
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final cache = VideoThumbnailCache(concurrency: 1);
    final blocker = cache.requestObject('/block-reader-list', object());
    await started.future;
    final reader =
        cache.requestViewedImage('/reader-list', object(), (generate) {
      leases++;
      return generate(jpeg.path);
    });
    final list = cache.requestObject('/reader-list', object());
    await Future<void>.delayed(const Duration(milliseconds: 150));
    reader.cancel();
    expect(await reader.future, isNull);
    gate.complete();
    expect(await blocker.future, isNotNull);
    expect(await list.future, isNotNull);
    expect(leases, 0);
    expect(generations, 2);
    blocker.cancel();
    list.cancel();
  });

  test(
      'reader takeover during fallback metadata preserves all waiting list results',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    adapter.metadataStarted = Completer<void>();
    adapter.metadataGate = Completer<void>();
    final folder = await Directory('${root.path}/fallback-takeover').create();
    var nativeCancels = 0, localGenerations = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'cancel') nativeCancels++;
      if (call.method == 'generateImage') {
        if (call.arguments['url'] != null) {
          throw PlatformException(code: 'DOWNLOAD_REJECTED');
        }
        localGenerations++;
        expect(call.arguments['path'], jpeg.path);
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final item = object()
      ..rawUrl = null
      ..thumb = '/unavailable-thumb';
    final cache = VideoThumbnailCache(concurrency: 1);
    final first = cache.requestObject('/fallback-takeover', item);
    final second = cache.requestObject('/fallback-takeover', item);
    await adapter.metadataStarted!.future.timeout(const Duration(seconds: 2));
    final reader = cache.requestViewedImage(
        '/fallback-takeover', item, (generate) => generate(jpeg.path));
    final file = await reader.future.timeout(const Duration(seconds: 2));
    expect(file, isNotNull);
    expect(await first.future, file);
    expect(await second.future, file);
    expect(localGenerations, 1);
    expect(nativeCancels, 0);
    expect(adapter.metadataCancelled, isTrue);
    expect(adapter.metadataGate!.isCompleted, isFalse);
    adapter.metadataGate!.complete();
    first.cancel();
    second.cancel();
    reader.cancel();
  });

  test(
      'failed explicit thumb without raw_url resolves original metadata only for native fallback',
      () async {
    Get.find<PreferencesStorage>().lanThumbnailStore.val = false;
    adapter.readerMetadata = true;
    final folder = await Directory('${root.path}/missing-raw-thumb').create();
    final urls = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generateImage') {
        urls.add(call.arguments['url'] as String);
        if (urls.length == 1) {
          throw PlatformException(code: 'DOWNLOAD_REJECTED');
        }
        return (await File('${folder.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      return null;
    });
    final item = object()
      ..rawUrl = null
      ..thumb = '/thumb?sign=explicit';
    final output =
        await VideoThumbnailCache().imageForObject('/missing-raw', item);
    expect(output, isNotNull);
    expect(urls, [
      'http://192.168.1.2/thumb?sign=explicit',
      'http://192.168.1.2/original.jpg'
    ]);
    expect(adapter.calls, hasLength(1));
    expect(
        await Directory('${root.path}/libCachedImageData').exists(), isFalse);
  });

  test('damaged NAS JPEG falls back to local generation and briefly backs off',
      () async {
    adapter.existing = true;
    adapter.corrupt = true;
    var generations = 0;
    final folder = await Directory('${root.path}/damaged-frames').create();
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return folder.path;
      if (call.method == 'generate') {
        generations++;
        final file = File('${folder.path}/${call.arguments['key']}.jpg');
        await file.writeAsBytes(_jpeg);
        return file.path;
      }
      return null;
    });
    final result = await VideoThumbnailCache()
        .forObject('/damaged-nas', object()..name = 'movie.mp4');
    expect(result, isNotNull);
    expect(generations, 1);
    expect(await File(result!).readAsBytes(), _jpeg);
    final downloads =
        adapter.calls.where((call) => call.uri.path == '/thumb.jpg').length;
    expect(await store('/damaged-nas').read(folder.path, 'b' * 64), isNull);
    expect(adapter.calls.where((call) => call.uri.path == '/thumb.jpg'),
        hasLength(downloads));
    expect(
        await folder
            .list()
            .where((file) => file.path.endsWith('.tmp'))
            .toList(),
        isEmpty);
  });
  test(
      'NAS writes have one active upload and at most sixteen queued identities',
      () async {
    final sources = <File>[];
    for (var i = 0; i < 32; i++) {
      sources.add(await File('${root.path}/queue-$i.jpg').writeAsBytes(_jpeg));
    }
    adapter.putGate = Completer<void>();
    adapter.putStarted = Completer<void>();
    final queued = Future.wait(
        sources.map((file) => store('/queue').saveImage(file.path)));
    await adapter.putStarted!.future;
    expect(adapter.activePuts, 1);
    adapter.putGate!.complete();
    await queued;
    expect(adapter.maxPuts, 1);
    expect(adapter.calls.where((call) => call.method == 'PUT'),
        hasLength(LanThumbnailStore.maxPending));
  });
  test('existing NAS file, redirect and public origin never upload', () async {
    adapter.existing = true;
    await store('/existing').saveImage(jpeg.path);
    expect(adapter.calls, hasLength(1));
    adapter.calls.clear();
    adapter.existing = false;
    adapter.redirect = true;
    await store('/redirect').saveImage(jpeg.path);
    expect(adapter.calls, hasLength(1));
    expect(adapter.calls.single.followRedirects, isFalse);
    adapter.calls.clear();
    user.serverUrl.val = 'https://8.8.8.8';
    await store('/public').saveImage(jpeg.path);
    expect(adapter.calls, isEmpty);
  });
  test(
      'permission failures back off, and account changes before upload are rechecked',
      () async {
    adapter.deny = true;
    final denied = store('/read-only');
    await denied.saveImage(jpeg.path);
    final count = adapter.calls.length;
    await denied.saveImage(jpeg.path);
    expect(adapter.calls, hasLength(count));
    adapter.deny = false;
    adapter.calls.clear();
    adapter.afterRequest = (call) {
      if (call.uri.path.endsWith('/mkdir')) user.id.val = 'two';
    };
    await store('/changed').saveImage(jpeg.path);
    expect(adapter.calls.any((call) => call.method == 'PUT'), isFalse);
  });
  testWidgets(
      'settings clear needs confirmation and preserves user downloads and databases',
      (tester) async {
    final previews = Directory('${root.path}/xlist_image_previews');
    final userFile = File('${root.path}/downloads/user.jpg');
    final database = File('${root.path}/xlist_database.db');
    await tester.runAsync(() async {
      await previews.create();
      await File('${previews.path}/original.jpg').writeAsBytes(_jpeg);
      await userFile.parent.create();
      await userFile.writeAsBytes(_jpeg);
      await database.writeAsBytes([5]);
    });
    final controller = Get.put<SettingController>(_Settings());
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => TextButton(
                onPressed: () => controller.clearImageCache(context),
                child: const Text('clear')))));
    await tester.tap(find.text('clear'));
    await tester.pumpAndSettle();
    expect(File('${previews.path}/original.jpg').existsSync(), isTrue);
    await tester.tap(find.text('清理', skipOffstage: false));
    await tester.pumpAndSettle();
    for (var i = 0; controller.clearingImageCache.value && i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(controller.clearingImageCache.value, isFalse);
    expect(controller.imageCacheError.value, isFalse);
    expect(File('${previews.path}/original.jpg').existsSync(), isFalse);
    expect(userFile.existsSync(), isTrue);
    expect(database.existsSync(), isTrue);
    expect(controller.imageCacheBytes.value, 7);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });
}
