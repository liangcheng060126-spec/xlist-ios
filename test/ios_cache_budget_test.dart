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
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/storages/index.dart';

class _Passwords extends Fake implements PasswordManagerDao {
  @override
  Future<List<PasswordManagerEntity>?> findPasswordManagerByPath(
          int serverId, String path) async =>
      [];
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
  void Function(RequestOptions)? afterRequest;
  Completer<void>? putGate, putStarted;
  Completer<void>? readGate, readStarted;
  int activePuts = 0, maxPuts = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    calls.add(options);
    afterRequest?.call(options);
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
          corrupt ? [255, 216, 0, 0, 255, 217] : _jpeg, 200,
          headers: {
            'content-type': ['image/jpeg']
          });
    }
    var code = 200;
    Map<String, dynamic>? data;
    if (options.uri.path.endsWith('/get')) {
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
      expect(await reading, isNull);
      expect(adapter.calls.any((call) => call.method == 'PUT'), isFalse);
    } finally {
      adapter.readGate!.complete();
    }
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
