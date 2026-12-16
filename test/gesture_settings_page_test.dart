import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/helper/playback_gestures.dart';
import 'package:xlist/pages/setting/gesture_page.dart';
import 'package:xlist/storages/preferences_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('xlist-gestures-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  tearDown(Get.reset);

  testWidgets(
      'portrait settings persist region choices, disable and restore defaults',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Get.testMode = true;
    final prefs = Get.put(PreferencesStorage());
    await prefs.setPlaybackGestures(const PlaybackGestures().encode());
    await tester.pumpWidget(GetMaterialApp(
        theme: ThemeData(
            appBarTheme: const AppBarTheme(
                backgroundColor: Colors.deepPurple,
                foregroundColor: Colors.white)),
        home: const GestureSettingsPage()));
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '恢复默认'))
            .style!
            .foregroundColor!
            .resolve({}),
        Colors.white);
    await tester.tap(find.byType(DropdownButton<PlaybackGestureAction>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('音量').last);
    await tester.pumpAndSettle();
    expect(PlaybackGestures.decode(prefs.playbackGestures.val).left,
        PlaybackGestureAction.volume);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(PlaybackGestures.decode(prefs.playbackGestures.val).enabled, false);
    await tester.pumpWidget(const GetMaterialApp(home: SizedBox()));
    await tester.pumpWidget(const GetMaterialApp(home: GestureSettingsPage()));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch).first).value, false);
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    final restored = PlaybackGestures.decode(prefs.playbackGestures.val);
    expect(restored.enabled, true);
    expect(restored.left, PlaybackGestureAction.brightness);
    expect(restored.center, PlaybackGestureAction.playlist);
    expect(tester.takeException(), isNull);
  });
}
