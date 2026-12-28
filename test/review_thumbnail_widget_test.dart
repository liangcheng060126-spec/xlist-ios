import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/components/local_video_thumbnail.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/storages/preferences_storage.dart';

class _Cache extends VideoThumbnailCache {
  final started = <String>[], cancelled = <String>[];
  @override
  LocalThumbnailRequest requestLocal(
      {required String uri,
      required String name,
      required int size,
      required int modified}) {
    started.add(uri);
    return LocalThumbnailRequest(
        Completer<String?>().future, () => cancelled.add(uri));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final directory =
        await Directory.systemTemp.createTemp('review-thumbnails-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  testWidgets(
      'replacement, preview off and disposal release the matching thumbnail request',
      (tester) async {
    Get.testMode = true;
    final preferences = Get.put(PreferencesStorage());
    preferences.isShowPreview.val = true;
    final cache = _Cache();
    Widget view(String uri) => MaterialApp(
            home: LocalVideoThumbnail(
          uri: uri,
          name: 'movie.mp4',
          fileSize: 1,
          modified: 1,
          size: 48,
          cache: cache,
          fallback: const Icon(Icons.movie),
        ));
    try {
      await tester.pumpWidget(view('xlist-local://external/old'));
      await tester.pumpWidget(view('xlist-local://external/new'));
      expect(cache.cancelled, ['xlist-local://external/old']);
      preferences.isShowPreview.val = false;
      await tester.pump();
      expect(cache.cancelled,
          ['xlist-local://external/old', 'xlist-local://external/new']);
      preferences.isShowPreview.val = true;
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect(cache.started, [
        'xlist-local://external/old',
        'xlist-local://external/new',
        'xlist-local://external/new'
      ]);
      expect(cache.cancelled, cache.started);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      Get.reset();
    }
  });
}
