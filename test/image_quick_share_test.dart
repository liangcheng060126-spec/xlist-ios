import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:get/get.dart' hide Response;
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/pages/image_preview/controller.dart';
import 'package:xlist/services/dio_service.dart';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:xlist/pages/local_files/images.dart';
import 'package:xlist/services/local_files.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4//8/AAX+Av4zEpUUAAAAAElFTkSuQmCC');

class _Files extends LocalFilesApi {
  final shared = <String>[];
  int released = 0;
  @override
  bool get ios => true;
  @override
  Future<Uint8List> image(LocalEntry entry,
          {int? maxWidth, int? maxHeight}) async =>
      _png;
  @override
  Future<void> share(LocalEntry entry) async {
    shared.add(entry.uri);
  }

  @override
  Future<LocalMediaLease> acquireMedia(String uri) async =>
      LocalMediaLease('file:///managed/image.jpg', 'lease', (_) async {
        released++;
      });
}

class _Dio extends DioService {
  @override
  final Dio dio = Dio();
}

class _AndroidFiles extends _Files {
  final opened = <String>[];
  @override
  bool get ios => false;
  @override
  Future<void> open(LocalEntry entry) async => opened.add(entry.uri);
}

class _ImageAdapter implements HttpClientAdapter {
  int downloads = 0;
  Completer<void>? downloadGate, downloadStarted;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    downloads++;
    if (downloadStarted?.isCompleted == false) downloadStarted!.complete();
    await downloadGate?.future;
    expect(options.responseType, ResponseType.stream);
    return ResponseBody.fromBytes(_png, 200, headers: {
      'content-type': ['image/png']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _decode(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(
        const MethodChannel('wakelock'), (_) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('io.xlist/reader_display'), (_) async => null);
  });
  for (final continuous in [true, false]) {
    testWidgets('long press captures the actual image in mode $continuous',
        (tester) async {
      final presses = <String>[];
      final loaded = <String>[];
      final pictures = ['a', 'b', 'c']
          .map((id) => ComicPicture(
              id: id,
              name: '$id.png',
              load: (_) async => MemoryImage(_png),
              onLongPress: () => presses.add(id),
              onLoaded: () => loaded.add(id)))
          .toList();
      await tester.pumpWidget(MaterialApp(
          home: ComicReader(
              pictures: pictures,
              initialId: 'b',
              continuous: continuous,
              onModeChanged: (_) {},
              onBack: () {})));
      await _decode(tester);
      await tester.longPressAt(const Offset(400, 260));
      await tester.pump();
      expect(presses, ['b']);
      expect(loaded, ['b'],
          reason: 'Preloaded pages must not produce NAS writes');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets(
      'single-page long press works on upper half of tall portrait image',
      (tester) async {
    final tallPng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAACCAYAAACZgbYnAAAAEklEQVR42mP4////fyYGBgYGAB32A/9I84/QAAAAAElFTkSuQmCC');
    final presses = <String>[];
    final pictures = [
      ComicPicture(
          id: 'tall',
          name: 'tall.png',
          load: (_) async => MemoryImage(tallPng),
          onLongPress: () => presses.add('tall'))
    ];
    await tester.pumpWidget(MaterialApp(
        home: ComicReader(
            pictures: pictures,
            initialId: 'tall',
            continuous: false,
            onModeChanged: (_) {},
            onBack: () {})));
    await _decode(tester);
    // For a 1:2 portrait image in 800x600 viewport, y=120 is above the untransformed center bounds.
    await tester.longPressAt(const Offset(400, 120));
    await tester.pump();
    expect(presses, ['tall']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('local menu shares the captured entry and cancel submits nothing',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final files = _Files();
      const entry = LocalEntry(uri: 'xlist-local://root/b', name: 'b.png');
      await tester.pumpWidget(MaterialApp(
          home: LocalImagesPage(
              entry: entry, entries: const [entry], api: files)));
      await _decode(tester);
      await tester.longPressAt(const Offset(400, 260));
      await tester.pumpAndSettle();
      expect(find.text('快捷分享'), findsOneWidget);
      expect(find.text('保存到相册'), findsOneWidget);
      expect(find.text('使用其他应用打开'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(files.shared, isEmpty);
      await tester.longPressAt(const Offset(400, 260));
      await tester.pumpAndSettle();
      await tester.tap(find.text('快捷分享'));
      await tester.pumpAndSettle();
      expect(files.shared, [entry.uri]);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
  test(
      'local album save always releases its security scope on success and failure',
      () async {
    final files = _Files();
    const entry = LocalEntry(uri: 'xlist-local://root/b', name: 'b.png');
    await files.saveImage(entry, saveFile: (path) async {
      expect(path, '/managed/image.jpg');
      return {'isSuccess': true};
    });
    expect(files.released, 1);
    await expectLater(
        files.saveImage(entry,
            saveFile: (_) async => throw StateError('denied')),
        throwsStateError);
    expect(files.released, 2);
  });
  testWidgets(
      'Android SAF long press opens the original URI exactly once without an iOS menu',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final files = _AndroidFiles();
    const entry =
        LocalEntry(uri: 'content://documents/tree/photos/one', name: 'one.png');
    try {
      await tester.pumpWidget(MaterialApp(
          home: LocalImagesPage(
              entry: entry, entries: const [entry], api: files)));
      await _decode(tester);
      await tester.longPressAt(const Offset(400, 260));
      await tester.pumpAndSettle();
      expect(files.opened, [entry.uri]);
      expect(files.shared, isEmpty);
      expect(files.released, 0);
      expect(find.text('快捷分享'), findsNothing);
      expect(find.text('保存到相册'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
  test(
      'remote sharing resolves the popover anchor only after download completes',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('late-share-origin-');
    final adapter = _ImageAdapter()
      ..downloadGate = Completer<void>()
      ..downloadStarted = Completer<void>();
    Get.put<DioService>(_Dio()).dio.httpClientAdapter = adapter;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    var current = const Rect.fromLTWH(10, 20, 30, 40);
    var resolutions = 0;
    messenger.setMockMethodCallHandler(share, (call) async {
      expect(call.arguments['originX'], 200.0);
      expect(call.arguments['originY'], 250.0);
      expect(call.arguments['originWidth'], 1.0);
      expect(call.arguments['originHeight'], 1.0);
      return '';
    });
    final pool = ImagePreviewFiles();
    try {
      final pending = pool.share(
          MediaRequest.resolve('/photo.png',
              serverUrl: 'https://private.invalid')!,
          'photo.png',
          current, originAtShare: () {
        resolutions++;
        return current;
      });
      await adapter.downloadStarted!.future;
      expect(resolutions, 0);
      current = const Rect.fromLTWH(200, 250, 1, 1);
      adapter.downloadGate!.complete();
      await pending;
      expect(resolutions, 1);
    } finally {
      if (!adapter.downloadGate!.isCompleted) adapter.downloadGate!.complete();
      await pool.close();
      Get.reset();
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(share, null);
      await directory.delete(recursive: true);
    }
  });
  test(
      'releasing the last original lease trims an oversized file before a slow upload',
      () async {
    final directory = await Directory.systemTemp.createTemp('original-lease-');
    Get.put<DioService>(_Dio()).dio.httpClientAdapter = _ImageAdapter();
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    final pool = ImagePreviewFiles();
    File? original;
    try {
      final thumbnail = await pool.withFile(
          MediaRequest.resolve('/large.png',
              serverUrl: 'https://private.invalid')!,
          'large.png', (file) async {
        original = file;
        final handle = await file.open(mode: FileMode.append);
        try {
          await handle.truncate(25 * 1024 * 1024);
        } finally {
          await handle.close();
        }
        expect(await file.exists(), isTrue);
        final small =
            await File('${directory.path}/independent.png').writeAsBytes(_png);
        return small;
      });
      // A pending NAS consumer owns the independent thumbnail, not the original.
      expect(await thumbnail.exists(), isTrue);
      expect(await original!.exists(), isFalse);
    } finally {
      await pool.close();
      Get.reset();
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    }
  });
  testWidgets(
      'a changed or offscreen share context falls back inside the current view',
      (tester) async {
    late BuildContext original, replacement, offscreen;
    await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
      Builder(builder: (context) {
        original = context;
        return const SizedBox(width: 20, height: 20);
      }),
      Positioned(
          left: 40,
          child: Builder(builder: (context) {
            replacement = context;
            return const SizedBox(width: 20, height: 20);
          })),
      Positioned(
          left: -200,
          child: Builder(builder: (context) {
            offscreen = context;
            return const SizedBox(width: 20, height: 20);
          })),
    ])));
    for (final origin in [
      imageShareOrigin(replacement, captured: original),
      imageShareOrigin(offscreen, captured: offscreen),
    ]) {
      expect(origin.size, const Size(1, 1));
      expect(origin.center, const Offset(400, 300));
    }
  });
  for (final result in ['', 'com.apple.UIKit.activity.CopyToPasteboard']) {
    test(
        'remote share streams/coalesces originals, preserves origin and cleans share-only files ($result)',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('image-share-test-');
      final adapter = _ImageAdapter();
      Get.put<DioService>(_Dio()).dio.httpClientAdapter = adapter;
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path);
      String? sharedPath;
      messenger.setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/share'), (call) async {
        sharedPath = (call.arguments['paths'] as List).single as String;
        expect(call.arguments['originWidth'], 123.0);
        expect(call.arguments['originHeight'], 44.0);
        expect(await File(sharedPath!).exists(), isTrue);
        return result;
      });
      final pool = ImagePreviewFiles();
      final request =
          MediaRequest.resolve('/a.png', serverUrl: 'https://private.invalid')!;
      try {
        final files = await Future.wait(
            [pool.file(request, 'a.png'), pool.file(request, 'a.png')]);
        expect(files[0].path, files[1].path);
        expect(adapter.downloads, 1);
        final shared = await pool.share(
            request, 'a.png', const Rect.fromLTWH(1, 2, 123, 44));
        expect(
            shared.status,
            result.isEmpty
                ? ShareResultStatus.dismissed
                : ShareResultStatus.success);
        expect(sharedPath, files[0].path);
        expect(adapter.downloads, 1);
        await pool.close();
        expect(await File(sharedPath!).exists(), isFalse);
        final cold = ImagePreviewFiles();
        await cold.share(request, 'a.png', const Rect.fromLTWH(1, 2, 123, 44));
        expect(await File(sharedPath!).exists(), isFalse);
        await cold.close();
      } finally {
        await pool.close();
        Get.reset();
        messenger.setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/share'), null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
        await directory.delete(recursive: true);
      }
    });
  }
  testWidgets('iPad sharing origin is finite and nonempty, with fallback',
      (tester) async {
    late Rect origin;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return SizedBox(
          width: 320,
          height: 500,
          child: TextButton(
              onPressed: () {
                origin = sharePositionOrigin(context);
              },
              child: const Text('share')));
    })));
    await tester.tap(find.text('share'));
    expect(origin.isFinite, isTrue);
    expect(origin.isEmpty, isFalse);
    expect(sharePositionOrigin().isEmpty, isFalse);
  });
}
