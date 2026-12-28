import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/local_files_shortcut.dart';
import 'package:xlist/pages/local_files/view.dart';
import 'package:xlist/services/local_files.dart';

const rootUri = 'content://test/tree/root/document/root';
Map<String, dynamic> row(String name, String id,
        {bool folder = false,
        String mime = '',
        bool accessible = true,
        String? treeUri}) =>
    {
      'uri': '$rootUri%2F$id',
      'name': name,
      'isDirectory': folder,
      'mime': mime,
      'accessible': accessible,
      'size': folder ? 0 : 2048,
      if (treeUri != null) 'treeUri': treeUri,
    };
final root = {
  ...row('手机目录', '', folder: true, treeUri: 'content://test/tree/root'),
  'uri': rootUri
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
      () => messenger.setMockMethodCallHandler(LocalFilesApi.channel, null));

  for (final name in ['archive.db', 'config.plist']) {
    testWidgets(
        'iOS folder $name opens as a directory rather than an inspector',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final listed = <String>[];
      messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
        if (call.method == 'roots') return [root];
        if (call.method == 'list') {
          listed.add(call.arguments['uri'] as String);
          return listed.length == 1 ? [row(name, name, folder: true)] : [];
        }
        throw StateError('directory triggered inspector method ${call.method}');
      });
      try {
        await tester.pumpWidget(const MaterialApp(home: LocalFilesPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.text('手机目录'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        expect(listed, [rootUri, row(name, name)['uri']]);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  test(
      'local file recognition handles MIME, extensions and opaque document URIs',
      () {
    expect(LocalEntry.fromMap(row('目录.mp4', 'folder', folder: true)).kind,
        LocalFileKind.folder);
    expect(LocalEntry.fromMap(row('无扩展名', 'image', mime: 'image/jpeg')).kind,
        LocalFileKind.image);
    for (final item in {
      'PHOTO.JPG': LocalFileKind.image,
      '电影.MKV': LocalFileKind.video,
      'DVD.ISO': LocalFileKind.video,
      '音乐.FLAC': LocalFileKind.audio,
      '说明.md': LocalFileKind.text,
      '资料.PDF': LocalFileKind.document,
      '备份.7z': LocalFileKind.archive,
      'unknown.bin': LocalFileKind.other,
    }.entries) {
      expect(LocalEntry.fromMap(row(item.key, item.key)).kind, item.value);
    }
    final entry = LocalEntry.fromMap(row('same.txt', 'unique%3Aopaque'));
    expect(entry.uri, contains('unique%3Aopaque'));
    expect(entry.sizeLabel, '2.0 KB');
  });

  test('local folders and files sort by number ignoring case', () async {
    messenger.setMockMethodCallHandler(
        LocalFilesApi.channel,
        (call) async => [
              row('Clip10.mp4', '1'),
              row('10', '2', folder: true),
              row('clip2.mp4', '3'),
              row('2', '4', folder: true),
            ]);
    final entries = await const LocalFilesApi().entries(rootUri);
    expect(entries.map((entry) => entry.name),
        ['2', '10', 'clip2.mp4', 'Clip10.mp4']);
  });

  test('listing keeps folders first and keeps exact provider URIs', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      calls.add(call);
      return [
        row('z.txt', '1'),
        row('B', '2', folder: true),
        row('A', '3', folder: true)
      ];
    });
    final entries = await const LocalFilesApi().entries(rootUri);
    expect(entries.map((entry) => entry.name), ['A', 'B', 'z.txt']);
    expect(entries.first.uri, row('A', '3')['uri']);
    expect(calls.single.method, 'list');
    expect(calls.single.arguments, {'uri': rootUri});
  });

  testWidgets(
      'home shortcut browses offline folders, previews text and opens documents',
      (tester) async {
    final opened = <String>[];
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      switch (call.method) {
        case 'roots':
          return [root];
        case 'list':
          return [
            row('子文件夹', 'sub', folder: true),
            row('说明.txt', 'text'),
            row('文档.pdf', 'pdf'),
            row('音乐.mp3', 'audio'),
            row('电影.mp4', 'video')
          ];
        case 'text':
          return Uint8List.fromList(utf8.encode('本地中文内容'));
        case 'open':
          opened.add(call.arguments['uri'] as String);
          return true;
        default:
          throw PlatformException(code: 'unexpected', message: call.method);
      }
    });
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 200, height: 180, child: LocalFilesShortcut()))));
    await tester.tap(find.text('本地文件'));
    await tester.pumpAndSettle();
    expect(find.byType(LocalFilesPage), findsOneWidget);
    await tester.tap(find.text('手机目录'));
    await tester.pumpAndSettle();
    expect(find.text('子文件夹'), findsOneWidget);
    await tester.tap(find.text('说明.txt'));
    await tester.pumpAndSettle();
    expect(find.text('本地中文内容'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('文档.pdf'));
    await tester.pumpAndSettle();
    expect(opened.single, row('文档.pdf', 'pdf')['uri']);
    expect(find.byIcon(Icons.audio_file_outlined), findsOneWidget);
    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'picker cancellation leaves roots empty and selected roots survive page recreation',
      (tester) async {
    var choose = false;
    final saved = <Map<String, dynamic>>[];
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      if (call.method == 'roots') return saved;
      if (call.method == 'chooseRoot') {
        if (!choose) return null;
        saved.add(root);
        return root;
      }
      throw PlatformException(code: 'unexpected');
    });
    await tester.pumpWidget(const MaterialApp(home: LocalFilesPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加本地文件夹'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text('添加手机中的文件夹，即可浏览本地文件'), findsOneWidget);
    choose = true;
    await tester.tap(find.text('添加本地文件夹'));
    await tester.pumpAndSettle();
    expect(find.text('手机目录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const MaterialApp(home: LocalFilesPage()));
    await tester.pumpAndSettle();
    expect(find.text('手机目录'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'revoked directory permission offers recovery and retry can reload files',
      (tester) async {
    var revoked = true;
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      if (call.method == 'list') {
        if (revoked) {
          throw PlatformException(
              code: 'PERMISSION', message: '文件夹授权已失效，请重新选择文件夹');
        }
        return [row('恢复后的文件.txt', 'restored')];
      }
      throw PlatformException(code: 'unexpected');
    });
    await tester.pumpWidget(
        MaterialApp(home: LocalFilesPage(directory: LocalEntry.fromMap(root))));
    await tester.pumpAndSettle();
    expect(find.text('文件夹授权已失效，请重新选择文件夹'), findsOneWidget);
    expect(find.text('重新选择文件夹'), findsOneWidget);
    revoked = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('恢复后的文件.txt'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'long press on a nested local directory offers LAN folder sharing',
      (tester) async {
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      if (call.method == 'list') return [row('子文件夹', 'child', folder: true)];
      throw PlatformException(code: 'unexpected');
    });
    await tester.pumpWidget(
        MaterialApp(home: LocalFilesPage(directory: LocalEntry.fromMap(root))));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('子文件夹'));
    await tester.pumpAndSettle();
    expect(find.text('局域网分享文件夹'), findsOneWidget);
    expect(find.text('移除入口'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'iOS local file menu supports rename and inspectors without LAN sharing',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const folder = LocalEntry(
        uri: 'xlist-local://files/', name: '我的文件', isDirectory: true);
    final renamed = <Map>[];
    messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      if (call.method == 'list') {
        return [
          {
            'uri': 'xlist-local://files/item.txt',
            'name': 'item.txt',
            'size': 12
          }
        ];
      }
      if (call.method == 'rename') {
        renamed.add(call.arguments as Map);
        return null;
      }
      return null;
    });
    try {
      await tester.pumpWidget(
          const MaterialApp(home: LocalFilesPage(directory: folder)));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('item.txt'));
      await tester.pumpAndSettle();
      expect(find.text('局域网分享文件夹'), findsNothing);
      expect(find.text('重命名'), findsOneWidget);
      expect(find.text('按 Hex 查看'), findsOneWidget);
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'renamed.txt');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(renamed, hasLength(1));
      expect(renamed.single['uri'], 'xlist-local://files/item.txt');
      expect(renamed.single['name'], 'renamed.txt');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('batch move reports MOVE_PARTIAL_SOURCE_RETAINED separately', () async {
    const a = LocalEntry(uri: 'xlist-local://files/a.txt', name: 'a.txt');
    const b = LocalEntry(uri: 'xlist-local://files/b.txt', name: 'b.txt');
    const c = LocalEntry(uri: 'xlist-local://files/c.txt', name: 'c.txt');
    final result = await LocalBatchResult.run([a, b, c], (entry) async {
      if (entry.name == 'b.txt') {
        throw PlatformException(code: 'MOVE_PARTIAL_SOURCE_RETAINED');
      }
      if (entry.name == 'c.txt') {
        throw PlatformException(code: 'CONFLICT');
      }
    });
    expect(result.succeeded.map((e) => e.name), ['a.txt']);
    expect(result.partial.map((e) => e.name), ['b.txt']);
    expect(result.failed.map((e) => e.name), ['c.txt']);
  });
}
