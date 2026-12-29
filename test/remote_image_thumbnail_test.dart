import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/common/utils.dart';
import 'package:xlist/components/object_thumbnail.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/components/object_list/object_list_component.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/storages/index.dart';

// A real decodable JPEG, including quantization/Huffman tables and scan data.
final _jpeg = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AL+AD//Z');

Future<void> _flush(WidgetTester tester,
    {int rounds = 24, bool Function()? done}) async {
  for (var i = 0; i < rounds; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
    if (done != null && done()) break;
  }
}

void _testIosWidgets(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _flush(tester, rounds: 4);
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const native = MethodChannel('io.xlist/video_thumbnail');
  late Directory root, frames;
  late UserStorage user;
  late PreferencesStorage preferences;
  late List<MethodCall> calls;
  var androidCalls = 0;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('xlist-remote-image-');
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
    user.serverUrl.val = 'https://alist.example';
    user.token.val = 'private-token';
    user.serverId.val = 1;
    user.id.val = 'one';
    preferences = Get.put(PreferencesStorage());
    preferences.lanThumbnailStore.val = false;
    preferences.isShowPreview.val = true;
    Get.put(DeviceInfoService());
    frames = await Directory('${root.path}/frames').create(recursive: true);
    calls = [];
    androidCalls = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      if (call.method == 'cacheDirectory') return frames.path;
      if (call.method == 'clearCache') {
        for (final file in await frames.list().toList()) {
          await file.delete();
        }
      }
      if (call.method == 'generateImage' || call.method == 'generate') {
        final file = File('${frames.path}/${call.arguments['key']}.jpg');
        await file.writeAsBytes(_jpeg);
        return file.path;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(VideoThumbnailCache.storageChannel,
        (_) async {
      androidCalls++;
      return null;
    });
    await VideoThumbnailCache.instance.clearCache();
    calls.clear();
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await VideoThumbnailCache.instance.clearCache();
    messenger.setMockMethodCallHandler(native, null);
    messenger.setMockMethodCallHandler(
        VideoThumbnailCache.storageChannel, null);
    Get.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  tearDownAll(() async {
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), null);
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });
  ObjectModel image(int index, [int? size = 50 * 1024 * 1024]) =>
      ObjectModel.fromJson({
        'name': '${index.toString().padLeft(4, '0')}.jpg',
        'type': 2,
        'is_dir': false,
        'size': size,
        'provider': 'Local',
        'raw_url': 'https://alist.example/original-$index.jpg',
      });
  Widget app(Widget child) => ScreenUtilInit(
      designSize: const Size(1080, 1920),
      builder: (_, __) => GetMaterialApp(home: Scaffold(body: child)));

  test(
      'NAS off still generates all original sizes into image-v1, including unknown',
      () async {
    final sizes = <int?>[
      9636413,
      10359931,
      10726932,
      11093934,
      50 * 1024 * 1024,
      null
    ];
    final cache = VideoThumbnailCache();
    expect(cache.imageGenerationEnabled, isTrue);
    expect(cache.imageStoreEnabled, isFalse);
    for (var i = 0; i < sizes.length; i++) {
      final item = image(i, sizes[i]);
      final request = cache.requestObject('/photos', item);
      final file = await request.future;
      expect(file, isNotNull);
      expect(await File(file!).readAsBytes(), _jpeg);
      request.cancel();
    }
    final generated =
        calls.where((call) => call.method == 'generateImage').toList();
    expect(generated.length, sizes.length);
    expect(generated.every((call) => call.arguments['path'] == null), isTrue);
    expect(
        generated.every((call) =>
            call.arguments['headers']['Authorization'] == 'private-token'),
        isTrue);
    expect(
        await Directory('${root.path}/libCachedImageData').exists(), isFalse);
    expect(androidCalls, 0);
  });

  test(
      '120 visible requests wait and resume automatically with only two native jobs',
      () async {
    final gate = Completer<void>(), started = Completer<void>();
    var active = 0, peak = 0, generated = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return frames.path;
      if (call.method != 'generateImage') return null;
      active++;
      if (active > peak) peak = active;
      generated++;
      if (generated == 2) started.complete();
      await gate.future;
      final file = await File('${frames.path}/${call.arguments['key']}.jpg')
          .writeAsBytes(_jpeg);
      active--;
      return file.path;
    });
    final cache = VideoThumbnailCache();
    final requests =
        List.generate(120, (i) => cache.requestObject('/saturated', image(i)));
    await started.future.timeout(const Duration(seconds: 5));
    expect(generated, 2);
    gate.complete();
    final results =
        await Future.wait(requests.map((request) => request.future));
    expect(results, everyElement(isNotNull));
    expect(generated, 120);
    expect(peak, 2);
    for (final request in requests) {
      request.cancel();
    }
  });

  for (final rawUrl in [
    null,
    'https://alist.example/original-1.jpg?sign=raw'
  ]) {
    test(
        'signed explicit thumb is generated first with raw_url=$rawUrl and no image disk cache',
        () async {
      final item = image(1)
        ..rawUrl = rawUrl
        ..thumb = 'https://alist.example/original-1.jpg?sign=thumbnail';
      final cache = VideoThumbnailCache();
      final output = await cache.imageForObject('/signed-$rawUrl', item);
      expect(output, isNotNull);
      expect(await File(output!).readAsBytes(), _jpeg);
      final generated =
          calls.where((call) => call.method == 'generateImage').toList();
      expect(generated, hasLength(1));
      expect(generated.single.arguments['url'], item.thumb);
      expect(
          await Directory('${root.path}/libCachedImageData').exists(), isFalse);
    });
  }

  for (final invalidOutput in [false, true]) {
    test(
        'explicit thumb ${invalidOutput ? 'invalid JPEG' : 'native download failure'} falls back to the original through ImageIO',
        () async {
      final item = image(1)..thumb = '/original-1.jpg?sign=thumb';
      final urls = <String>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'cacheDirectory') return frames.path;
        if (call.method == 'generateImage') {
          urls.add(call.arguments['url'] as String);
          final file = File('${frames.path}/${call.arguments['key']}.jpg');
          if (urls.length == 1) {
            if (!invalidOutput) {
              throw PlatformException(code: 'DOWNLOAD_REJECTED');
            }
            return (await file.writeAsBytes([255, 216, 0, 0, 255, 217])).path;
          }
          return (await file.writeAsBytes(_jpeg)).path;
        }
        return null;
      });
      final output = await VideoThumbnailCache()
          .imageForObject('/thumb-fallback-$invalidOutput', item);
      expect(output, isNotNull);
      expect(await File(output!).readAsBytes(), _jpeg);
      expect(urls,
          ['https://alist.example/original-1.jpg?sign=thumb', item.rawUrl]);
      expect(
          await Directory('${root.path}/libCachedImageData').exists(), isFalse);
    });
  }

  test('cancel during debounce skips the download and permits a fresh consumer',
      () async {
    final cache = VideoThumbnailCache();
    final old = cache.requestObject('/cancel-before-start', image(1));
    old.cancel();
    expect(await old.future, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(calls.where((call) => call.method == 'generateImage'), isEmpty);
    final next = cache.requestObject('/cancel-before-start', image(1));
    expect(await next.future, isNotNull);
    next.cancel();
  });

  test('BUSY and CANCELLED never poison the 30-second failure cache', () async {
    for (final code in ['BUSY', 'CANCELLED']) {
      var attempts = 0;
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'cacheDirectory') return frames.path;
        if (call.method != 'generateImage') return null;
        if (attempts++ == 0) throw PlatformException(code: code);
        return (await File('${frames.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      });
      final request =
          VideoThumbnailCache().requestObject('/retry-$code', image(1));
      expect(await request.future, isNotNull);
      expect(attempts, 2);
      request.cancel();
    }
  });

  test(
      'clear cancels an active remote generation and removes an old publication',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return frames.path;
      if (call.method == 'generateImage') {
        started.complete();
        await release.future;
        return (await File('${frames.path}/${call.arguments['key']}.jpg')
                .writeAsBytes(_jpeg))
            .path;
      }
      if (call.method == 'cancel' && !release.isCompleted) release.complete();
      if (call.method == 'clearCache') {
        for (final file in await frames.list().toList()) {
          await file.delete();
        }
      }
      return null;
    });
    final cache = VideoThumbnailCache();
    final request = cache.requestObject('/clear', image(1));
    await started.future;
    await cache.clearCache();
    expect(await request.future, isNull);
    expect(await frames.list().toList(), isEmpty);
    request.cancel();
  });

  _testIosWidgets('local image-v1 wins before a server thumb is constructed',
      (tester) async {
    final item = image(1);
    await tester.runAsync(() =>
        VideoThumbnailCache.instance.imageForObject('/local-first', item));
    calls.clear();
    item.thumb = '/small-explicit-thumb.jpg';
    await tester.pumpWidget(app(
        ObjectThumbnail(object: item, size: 64, parentPath: '/local-first')));
    await _flush(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(calls.where((call) => call.method == 'generateImage'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  });

  _testIosWidgets(
      'explicit thumbs use native ImageIO and never construct CachedNetworkImage',
      (tester) async {
    final item = image(1)..thumb = '/small-explicit-thumb.jpg';
    await tester.pumpWidget(app(ObjectThumbnail(
        object: item,
        size: 64,
        parentPath: '/server-thumb',
        fallbackUrl: item.rawUrl)));
    await _flush(tester);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(
        calls
            .where((call) => call.method == 'generateImage')
            .single
            .arguments['url'],
        'https://alist.example/small-explicit-thumb.jpg');
    expect(
        await tester.runAsync(
            () => Directory('${root.path}/libCachedImageData').exists()),
        isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  });

  _testIosWidgets(
      'a thumb equal to the original never enters CachedNetworkImage',
      (tester) async {
    final item = image(1);
    item.thumb = item.rawUrl;
    await tester.pumpWidget(app(ObjectThumbnail(
        object: item,
        size: 64,
        parentPath: '/same-url',
        fallbackUrl: item.rawUrl)));
    await _flush(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(
        await tester.runAsync(
            () => Directory('${root.path}/libCachedImageData').exists()),
        isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  });

  for (final grid in [false, true]) {
    _testIosWidgets(
        '${grid ? 'grid' : 'list'} renders 0001-0010 large and unknown images',
        (tester) async {
      final sizes = <int?>[
        9636413,
        10359931,
        10726932,
        11093934,
        50 * 1024 * 1024,
        null,
        80 * 1024 * 1024,
        10,
        20,
        30
      ];
      final objects =
          List.generate(sizes.length, (i) => image(i + 1, sizes[i]));
      final scroll = ScrollController();
      await tester.pumpWidget(
          app(CustomScrollView(controller: scroll, cacheExtent: 0, slivers: [
        grid
            ? ObjectGridComponent(
                path: '/screenshot',
                tag: '',
                source: 'detail',
                userInfo: UserModel.fromJson({'role': 2, 'permission': 0}),
                objects: objects,
                isShowPreview: true)
            : ObjectListComponent(
                path: '/screenshot',
                tag: '',
                source: 'detail',
                userInfo: UserModel.fromJson({'role': 2, 'permission': 0}),
                objects: objects,
                isShowPreview: true)
      ])));
      for (double offset = 0;; offset += 200) {
        scroll.jumpTo(offset.clamp(0, scroll.position.maxScrollExtent));
        await _flush(tester, rounds: 48);
        for (final element in find.byType(ObjectThumbnail).evaluate()) {
          final box = element.findRenderObject() as RenderBox;
          if ((box.localToGlobal(Offset.zero) & box.size)
              .overlaps(const Rect.fromLTWH(0, 0, 800, 600))) {
            expect(
                find.descendant(
                    of: find.byWidget(element.widget),
                    matching: find.byType(Image)),
                findsOneWidget,
                reason:
                    'Visible ${(element.widget as ObjectThumbnail).object.name} at $offset; '
                    'native requests: ${calls.where((call) => call.method == 'generateImage').map((call) => call.arguments['url']).toList()}');
          }
        }
        expect(find.byType(CachedNetworkImage), findsNothing);
        expect(tester.takeException(), isNull);
        if (offset >= scroll.position.maxScrollExtent) break;
      }
      expect(
          calls
              .where((call) => call.method == 'generateImage')
              .map((call) => call.arguments['url'])
              .toSet(),
          hasLength(10));
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
    });
  }

  for (final grid in [false, true]) {
    _testIosWidgets(
        '${grid ? 'grid' : 'list'} revisits recover every visible image in a 100-item directory',
        (tester) async {
      final objects = List.generate(100, (i) => image(i));
      final scroll = ScrollController();
      await tester.pumpWidget(
          app(CustomScrollView(controller: scroll, cacheExtent: 600, slivers: [
        grid
            ? ObjectGridComponent(
                path: '/large-directory',
                tag: '',
                source: 'detail',
                userInfo: UserModel.fromJson({'role': 2, 'permission': 0}),
                objects: objects,
                isShowPreview: true)
            : ObjectListComponent(
                path: '/large-directory',
                tag: '',
                source: 'detail',
                userInfo: UserModel.fromJson({'role': 2, 'permission': 0}),
                objects: objects,
                isShowPreview: true)
      ])));
      Future<void> checkVisible() async {
        await _flush(tester, rounds: 48, done: () {
          var seen = 0;
          for (final element in find.byType(ObjectThumbnail).evaluate()) {
            final box = element.findRenderObject() as RenderBox;
            if ((box.localToGlobal(Offset.zero) & box.size)
                .overlaps(const Rect.fromLTWH(0, 0, 800, 600))) {
              seen++;
              if (find
                  .descendant(
                      of: find.byWidget(element.widget),
                      matching: find.byType(Image))
                  .evaluate()
                  .isEmpty) {
                return false;
              }
            }
          }
          return seen > 0;
        });
        var visible = 0;
        for (final element in find.byType(ObjectThumbnail).evaluate()) {
          final box = element.findRenderObject() as RenderBox;
          if ((box.localToGlobal(Offset.zero) & box.size)
              .overlaps(const Rect.fromLTWH(0, 0, 800, 600))) {
            visible++;
            expect(
                find.descendant(
                    of: find.byWidget(element.widget),
                    matching: find.byType(Image)),
                findsOneWidget);
          }
        }
        expect(visible, greaterThan(0));
        expect(find.byType(CachedNetworkImage), findsNothing);
        expect(tester.takeException(), isNull);
      }

      for (double offset = 0;; offset += 400) {
        scroll.jumpTo(offset.clamp(0, scroll.position.maxScrollExtent));
        await checkVisible();
        if (offset >= scroll.position.maxScrollExtent) break;
      }
      scroll.jumpTo(0);
      await checkVisible();
      expect(
          calls
              .where((call) => call.method == 'generateImage')
              .map((call) => call.arguments['url'])
              .toSet(),
          hasLength(100));
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
    });
  }

  _testIosWidgets(
      'preview off and account replacement retire native requests immediately',
      (tester) async {
    final gates = <Completer<String?>>[];
    var cancels = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return frames.path;
      if (call.method == 'generateImage') {
        final gate = Completer<String?>();
        gates.add(gate);
        return gate.future;
      }
      if (call.method == 'cancel') {
        cancels++;
        for (final gate in gates) {
          if (!gate.isCompleted) gate.complete(null);
        }
      }
      return null;
    });
    await tester.pumpWidget(app(
        ObjectThumbnail(object: image(1), size: 64, parentPath: '/account')));
    await _flush(tester);
    expect(gates, hasLength(1));
    user.token.val = 'replacement-token';
    await _flush(tester);
    expect(cancels, 1);
    expect(gates, hasLength(2));
    preferences.isShowPreview.val = false;
    await _flush(tester, rounds: 4);
    expect(cancels, 2);
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  });

  _testIosWidgets('scrolling out of view cancels an active remote consumer',
      (tester) async {
    final generated = Completer<String?>();
    var cancels = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'cacheDirectory') return frames.path;
      if (call.method == 'generateImage') return generated.future;
      if (call.method == 'cancel') {
        cancels++;
        if (!generated.isCompleted) generated.complete(null);
      }
      return null;
    });
    final scroll = ScrollController();
    await tester.pumpWidget(
        app(CustomScrollView(controller: scroll, cacheExtent: 600, slivers: [
      SliverList(
          delegate: SliverChildListDelegate([
        SizedBox(
            height: 100,
            child: ObjectThumbnail(
                object: image(1), size: 64, parentPath: '/viewport')),
        const SizedBox(height: 3000),
      ]))
    ])));
    await _flush(tester);
    scroll.jumpTo(700);
    await tester.pump();
    await _flush(tester, rounds: 4);
    expect(cancels, 1);
    expect(await tester.runAsync(() async => generated.isCompleted), isTrue);
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
  });

  test('Android retains small original fallbacks and never generates images',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final small = image(1, 1), big = image(2), unknown = image(3, null);
    expect(
        CommonUtils.imageThumbnailFallback(
            '/', small, UserModel.fromJson({'role': 2, 'permission': 0})),
        isNotNull);
    expect(
        CommonUtils.imageThumbnailFallback(
            '/', big, UserModel.fromJson({'role': 2, 'permission': 0})),
        isNull);
    expect(
        CommonUtils.imageThumbnailFallback(
            '/', unknown, UserModel.fromJson({'role': 2, 'permission': 0})),
        isNull);
    final cache = VideoThumbnailCache();
    expect(cache.imageGenerationEnabled, isFalse);
    expect(await cache.imageForObject('/', big), isNull);
    expect(calls.where((call) => call.method == 'generateImage'), isEmpty);
  });
}
