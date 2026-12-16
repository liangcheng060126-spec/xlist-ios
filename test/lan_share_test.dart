import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xlist/pages/setting/lan_share_page.dart';
import 'package:xlist/services/lan_share_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, dynamic> state;
  final sources = <Map<String, dynamic>>[];
  var fail = false;
  setUp(() {
    sources.clear();
    fail = false;
    state = {
      'running': false,
      'title': '',
      'urls': <String>[],
      'sent': 0,
      'connections': 0
    };
    messenger.setMockMethodCallHandler(LanShareService.channel, (call) async {
      if (call.method == 'start') {
        if (fail) {
          throw PlatformException(
              code: 'LAN_SHARE', message: '请连接 Wi-Fi 或开启手机热点后再分享');
        }
        final source = jsonDecode(call.arguments['source'] as String)
            as Map<String, dynamic>;
        sources.add(source);
        state = {
          ...state,
          'running': true,
          'folder': source['kind'] == 'folder',
          'title': source['title'],
          'urls': ['http://192.168.1.2:12345/s/test/']
        };
      } else if (call.method == 'stop') {
        state = {...state, 'running': false, 'urls': <String>[]};
      }
      return state;
    });
  });
  tearDown(() {
    Get.reset();
    messenger.setMockMethodCallHandler(LanShareService.channel, null);
  });
  const source = LanShareSource(
      title: '第一集.mp4',
      url: 'https://video.example/1.mp4',
      headers: {
        'Authorization': 'private-token',
        'Referer': 'https://video.example/'
      });
  testWidgets(
      'WMV explains automatic compatibility without changing other format preferences',
      (tester) async {
    final service = Get.put(LanShareService());
    await tester.pumpWidget(const MaterialApp(
        home: LanSharePage(
            source: LanShareSource(
                title: 'Movie.WMV', url: 'content://test/movie'))));
    await tester.pump();
    expect(find.textContaining('WMV / ASF 将自动'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(service.browserDecode.value, true);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
  test('share reuses resolved source headers, refreshes real status and stops',
      () async {
    final service = LanShareService();
    await service.start(source);
    expect(sources.single['headers'], source.headers);
    expect(sources.single['compatible'], true);
    expect(sources.single['browserDecode'], true);
    expect(service.running.value, true);
    state = {...state, 'connections': 2, 'sent': 12345};
    await service.refresh();
    expect(service.connections.value, 2);
    expect(service.sent.value, 12345);
    await service.stop();
    expect(service.running.value, false);
    expect(service.urls, isEmpty);
    expect(service.busy.value, false);
  });
  test('explicit partial ISO sharing preserves original source and opt-in',
      () async {
    final service = LanShareService();
    await service.start(const LanShareSource(
        title: 'disc.iso',
        url: 'content://own/original-disc',
        allowPartialIso: true));
    expect(sources.single['url'], 'content://own/original-disc');
    expect(sources.single['allowPartialIso'], true);
    expect(service.browserDecode.value, true);
    await service.stop();
    await service.start(const LanShareSource(
        title: 'complete.iso', url: 'content://own/complete-disc'));
    expect(sources.last.containsKey('allowPartialIso'), false,
        reason: 'partial permission is not silently shared with another disc');
  });
  test('invalid source and failed start cannot claim success', () async {
    final service = LanShareService();
    await expectLater(service.start(const LanShareSource(title: 'x', url: '')),
        throwsFormatException);
    fail = true;
    await expectLater(service.start(source), throwsA(isA<PlatformException>()));
    expect(service.running.value, false);
    expect(service.busy.value, false);
    expect(sources, isEmpty);
  });
  test('raw mode and conversion state are passed without source disclosure',
      () async {
    final service = LanShareService();
    service.setCompatible(false);
    await service.start(source);
    expect(sources.single['compatible'], false);
    state = {
      ...state,
      'conversion': jsonEncode({'stage': 'preparing', 'mode': 'video'})
    };
    await service.refresh();
    expect(service.conversionLabel, contains('准备'));
    state = {
      ...state,
      'conversion': jsonEncode({'stage': 'ready', 'mode': 'remux'})
    };
    await service.refresh();
    expect(service.conversionLabel, contains('保留原画质'));
    service.setBrowserDecode(false);
    await service.start(source);
    expect(sources.last['browserDecode'], false);
  });
  test('authorized local content URI follows the same share path', () async {
    final service = LanShareService();
    await service
        .start(const LanShareSource(title: '本地.mp4', url: 'content://media/1'));
    expect(sources.single['url'], 'content://media/1');
    expect(sources.single['headers'], isEmpty);
  });
  test('single video carries a scoped directory snapshot for its web playlist',
      () async {
    final service = LanShareService();
    await service.start(const LanShareSource(
        title: 'Episode 1.mp4',
        url: 'content://test/video',
        directory: {
          'title': 'Episodes',
          'url': 'content://test/tree/root/document/root'
        }));
    expect(sources.single['directory']['url'],
        'content://test/tree/root/document/root');
    expect(sources.single.containsKey('kind'), false);
    expect(sources.single['browserDecode'], true);
  });
  test(
      'folder sharing snapshots source and always uses original browser decoding',
      () async {
    final service = LanShareService();
    service.setBrowserDecode(false);
    await service.start(const LanShareSource(
        title: 'Shared',
        url: 'https://server.example',
        isFolder: true,
        folderOptions: {'path': '/shared', 'token': 'private'}));
    expect(sources.single['kind'], 'folder');
    expect(sources.single['path'], '/shared');
    expect(sources.single['browserDecode'], true);
    expect(sources.single['compatible'], false);
    expect(service.browserDecode.value, false,
        reason: 'folder mode does not overwrite video preference');
    expect(service.folder.value, true);
  });
  testWidgets(
      'folder page explains full scope and starts without video conversion switches',
      (tester) async {
    Get.put(LanShareService());
    await tester.pumpWidget(const MaterialApp(
        home: LanSharePage(
            source: LanShareSource(
                title: '本地目录',
                url: 'content://test/tree/root/document/root',
                isFolder: true))));
    await tester.pump();
    expect(find.text('局域网文件夹分享'), findsOneWidget);
    expect(find.textContaining('整个文件夹及子文件夹'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    await tester.ensureVisible(find.text('开始分享文件夹'));
    await tester.tap(find.text('开始分享文件夹'));
    await tester.pumpAndSettle();
    expect(sources.single['kind'], 'folder');
    expect(find.text('重新分享文件夹'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
  testWidgets('share page starts, copies only LAN link, stops and clears timer',
      (tester) async {
    final service = Get.put(LanShareService());
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text'] as String);
      }
      return null;
    });
    await tester
        .pumpWidget(const MaterialApp(home: LanSharePage(source: source)));
    await tester.pump();
    await tester.tap(find.text('开始分享这一集'));
    await tester.pumpAndSettle();
    expect(service.running.value, true);
    expect(find.text('正在分享'), findsOneWidget);
    await tester.ensureVisible(find.text('复制链接'));
    await tester.tap(find.text('复制链接'));
    await tester.pump();
    expect(clipboard.single, 'http://192.168.1.2:12345/s/test/');
    expect(clipboard.single.contains('private-token'), false);
    await tester.ensureVisible(find.text('停止分享'));
    await tester.tap(find.text('停止分享'));
    await tester.pumpAndSettle();
    expect(service.running.value, false);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  testWidgets('settings entry explains how to share, failure is visible',
      (tester) async {
    Get.put(LanShareService());
    await tester.pumpWidget(const MaterialApp(home: LanSharePage()));
    await tester.pump();
    expect(find.textContaining('长按文件夹'), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(
        home: LanSharePage(key: ValueKey('source'), source: source)));
    await tester.pump();
    fail = true;
    await tester.tap(find.text('开始分享这一集'));
    await tester.pumpAndSettle();
    expect(find.text('请连接 Wi-Fi 或开启手机热点后再分享'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
  testWidgets('QR contains selected LAN URL and expires with its share',
      (tester) async {
    final service = Get.put(LanShareService());
    const first = 'http://192.168.1.2:12345/s/current-token/';
    const second = 'http://192.168.2.1:12345/s/current-token/';
    state = {
      ...state,
      'running': true,
      'title': '测试.mp4',
      'urls': [first, second]
    };
    await tester.pumpWidget(const MaterialApp(home: LanSharePage()));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
    await tester.scrollUntilVisible(find.text(second), 300,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    final secondButton = find.descendant(
        of: find.ancestor(of: find.text(second), matching: find.byType(Card)),
        matching: find.text('生成二维码'));
    await tester.ensureVisible(secondButton);
    await tester.tap(secondButton);
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text(second)),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text(first)),
        findsNothing);
    expect(find.text('扫码观看'), findsOneWidget);
    state = {...state, 'running': false, 'urls': <String>[]};
    await service.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
    expect(find.textContaining('此分享链接已失效'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
}
