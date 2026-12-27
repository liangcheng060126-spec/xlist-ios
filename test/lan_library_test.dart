import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xlist/pages/setting/lan_library_page.dart';
import 'package:xlist/services/lan_library_service.dart';
import 'package:xlist/services/lan_share_service.dart';
import 'package:xlist/storages/preferences_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, dynamic> state;
  late PreferencesStorage prefs;
  final sources = <Map<String, dynamic>>[];
  int calls = 0;
  bool fail = false;
  bool failRoot = false;
  bool failValidation = false;
  late Map<String, dynamic> rootState;
  Completer<void>? pending;
  const mounts = [
    {
      'title': 'Test server',
      'url': 'https://example.test',
      'path': '/',
      'group': 'servers',
      'token': 'secret'
    }
  ];
  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('xlist-library-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  setUp(() {
    Get.testMode = true;
    prefs = Get.put(PreferencesStorage());
    prefs.lanLibraryAutoStart.val = false;
    prefs.lanLibraryHost.val = '0.0.0.0';
    prefs.lanLibraryPort.val = 5244;
    sources.clear();
    calls = 0;
    fail = false;
    failRoot = false;
    failValidation = false;
    rootState = {'enabled': false, 'active': false, 'error': ''};
    pending = null;
    state = {
      'running': false,
      'urls': <String>[],
      'error': '',
      'availableAddresses': ['192.168.1.2']
    };
    messenger.setMockMethodCallHandler(LanShareService.channel, (call) async {
      if (call.method == 'rootState') return rootState;
      if (call.method == 'validateLibraryAddress') {
        if (failValidation)
          throw PlatformException(code: 'LAN_SHARE', message: '填写的 IP 未分配给本手机');
        return state;
      }
      if (call.method == 'setRootKeepAlive') {
        if (failRoot)
          throw PlatformException(
              code: 'ROOT_KEEPALIVE', message: '请允许 Xlist 的 Root 授权');
        rootState = {
          'enabled': call.arguments['enabled'],
          'active': false,
          'error': ''
        };
        return rootState;
      }
      if (call.method == 'startLibrary') {
        calls++;
        if (pending != null) await pending!.future;
        if (fail)
          throw PlatformException(code: 'LAN_SHARE', message: '请连接 Wi-Fi');
        final row = Map<String, dynamic>.from(
            jsonDecode(call.arguments['source'] as String) as Map);
        sources.add(row);
        state = {
          'running': true,
          'urls': ['http://192.168.1.2:${row['port']}/']
        };
      } else if (call.method == 'stopLibrary') {
        state = {'running': false, 'urls': <String>[]};
      }
      return state;
    });
  });
  tearDown(() async {
    // Get.reset clears registrations without closing GetxService instances.
    // Cancel delayed onReady auto-starts before the next test installs its mock.
    if (Get.isRegistered<LanLibraryService>()) {
      Get.find<LanLibraryService>().onClose();
    }
    Get.reset();
    messenger.setMockMethodCallHandler(LanShareService.channel, null);
  });
  LanLibraryService service() =>
      Get.put(LanLibraryService(snapshot: () async => mounts));

  test(
      'address accepts automatic and private IPv4, rejects URLs and invalid ports',
      () {
    expect(LanLibraryAddress.host(''), '0.0.0.0');
    expect(LanLibraryAddress.host(' 192.168.5.30 '), '192.168.5.30');
    expect(LanLibraryAddress.host('192。168．5。30'), '192.168.5.30');
    expect(LanLibraryAddress.port('5244'), 5244);
    for (final value in [
      'https://example.com',
      '8.8.8.8',
      '192.168.5.999',
      '192.168.01.2',
      'localhost'
    ]) {
      expect(() => LanLibraryAddress.host(value), throwsFormatException);
    }
    for (final value in ['0', '80', '65536', '5244.0', 'x']) {
      expect(() => LanLibraryAddress.port(value), throwsFormatException);
    }
  });
  test('auto sharing is opt in and survives a new service instance', () async {
    final first = service();
    await first.resumeAutoStart();
    expect(calls, 0);
    await first.configure('192.168.1.2', '5255');
    await first.setEnabled(true);
    expect(first.running.value, true);
    expect(prefs.lanLibraryAutoStart.val, true);
    expect(sources.single['mounts'], mounts);
    expect(sources.single['host'], '192.168.1.2');
    first.onClose();
    state = {'running': false, 'urls': <String>[]};
    final second = LanLibraryService(snapshot: () async => mounts)..onInit();
    await second.resumeAutoStart();
    expect(calls, 2);
    expect(second.port.value, 5255);
    await second.setEnabled(false);
    expect(second.running.value, false);
    expect(prefs.lanLibraryAutoStart.val, false);
    second.onClose();
  });
  test(
      'startup network failure is contained, no retry loop, next resume can retry',
      () async {
    final current = service();
    current.enabled.value = true;
    fail = true;
    await current.resumeAutoStart();
    expect(calls, 1);
    expect(current.error.value, '请连接 Wi-Fi');
    expect(current.busy.value, false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(calls, 1);
    fail = false;
    await current.resumeAutoStart();
    expect(current.running.value, true);
  });
  test('manual stop and notification stop are respected until explicit start',
      () async {
    final current = service();
    await current.setEnabled(true);
    await current.stop();
    await current.resumeAutoStart();
    expect(calls, 1);
    await current.start();
    expect(calls, 2);
    state = {'running': false, 'urls': <String>[], 'stoppedByUser': true};
    await current.resumeAutoStart();
    expect(calls, 2);
    expect(current.running.value, false);
    await current.start();
    expect(current.running.value, true);
  });
  test('disposed service ignores delayed ready auto-start', () async {
    final current = service();
    current.enabled.value = true;
    current.onClose();
    current.onReady();
    await current.resumeAutoStart();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 0);
  });
  test(
      'invalid configuration leaves persisted address and running service intact',
      () async {
    final current = service();
    await current.start();
    await expectLater(
        current.configure('https://wrong', '5244'), throwsFormatException);
    expect(current.host.value, '0.0.0.0');
    expect(prefs.lanLibraryHost.val, '0.0.0.0');
    expect(calls, 1);
    await current.configure('', '5344');
    expect(sources.last['port'], 5344);
    expect(prefs.lanLibraryPort.val, 5344);
  });
  test('concurrent start is coalesced and failure unlocks actions', () async {
    final current = service();
    pending = Completer<void>();
    final start = current.start();
    await Future<void>.delayed(Duration.zero);
    await current.start();
    expect(calls, 1);
    pending!.complete();
    await start;
    expect(current.busy.value, false);
    pending = null;
    fail = true;
    await expectLater(current.start(), throwsA(isA<PlatformException>()));
    expect(current.busy.value, false);
  });
  test('unavailable custom IP cannot replace saved settings while stopped',
      () async {
    final current = service();
    failValidation = true;
    await expectLater(current.configure('192.168.1.16', '5344'),
        throwsA(isA<PlatformException>()));
    expect(current.host.value, '0.0.0.0');
    expect(current.port.value, 5244);
    expect(prefs.lanLibraryHost.val, '0.0.0.0');
    expect(prefs.lanLibraryPort.val, 5244);
    expect(current.busy.value, false);
    expect(current.error.value, contains('未分配'));
    expect(calls, 0);
    failValidation = false;
    await current.configure('', '5344');
    expect(current.error.value, isEmpty);
    expect(current.availableAddresses, ['192.168.1.2']);
    expect(current.port.value, 5344);
  });
  test('failed reconfiguration preserves last saved address and active state',
      () async {
    final current = service();
    await current.start();
    fail = true;
    await expectLater(current.configure('192.168.1.16', '5344'),
        throwsA(isA<PlatformException>()));
    expect(current.host.value, '0.0.0.0');
    expect(current.port.value, 5244);
    expect(prefs.lanLibraryPort.val, 5244);
    expect(current.running.value, true);
    expect(current.busy.value, false);
  });
  testWidgets(
      'start applies edited automatic IP and port without a separate save',
      (tester) async {
    // This check exercises editing/apply state, not scroll mechanics. Keep the
    // complete form mounted; the separate portrait check covers the short viewport.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final current = service();
    current.host.value = '192.168.1.16';
    await tester.pumpWidget(const MaterialApp(home: LanLibraryPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动识别 IP'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '5355');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.tap(find.text('立即启动网页端'));
    await tester.pumpAndSettle();
    expect(sources.single['host'], '0.0.0.0');
    expect(sources.single['port'], 5355);
    expect(prefs.lanLibraryHost.val, '0.0.0.0');
    expect(prefs.lanLibraryPort.val, 5355);
    expect(current.running.value, true);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
  test('root denial does not start sharing or claim active protection',
      () async {
    final current = service();
    failRoot = true;
    await expectLater(
        current.setRootKeepAlive(true), throwsA(isA<PlatformException>()));
    expect(calls, 0);
    expect(current.rootEnabled.value, false);
    expect(current.rootActive.value, false);
    expect(current.rootBusy.value, false);
    expect(current.rootError.value, contains('Root'));
  });
  test(
      'root grant starts a library independently and disabling protection leaves shared content accessible',
      () async {
    final current = service();
    await current.setRootKeepAlive(true);
    expect(current.rootEnabled.value, true);
    expect(current.running.value, true);
    expect(current.enabled.value, false,
        reason:
            'Root keepalive does not silently enable cold-launch auto sharing');
    rootState = {'enabled': true, 'active': true, 'error': ''};
    await current.refresh();
    expect(current.rootActive.value, true);
    await current.setRootKeepAlive(false);
    expect(current.rootEnabled.value, false);
    expect(current.running.value, true);
    expect(calls, 1);
  });
  testWidgets(
      'portrait settings expose toggle, custom address, live QR and clean up polling',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final current = service();
    await tester.pumpWidget(const MaterialApp(home: LanLibraryPage()));
    await tester.pumpAndSettle();
    expect(find.text('打开软件时自动共享'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(current.running.value, true);
    await tester.scrollUntilVisible(find.text('二维码'), 250,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('二维码'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    state = {'running': false, 'urls': <String>[]};
    await current.refresh();
    await tester.pump();
    expect(find.textContaining('共享已停止或地址已变更'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
}
