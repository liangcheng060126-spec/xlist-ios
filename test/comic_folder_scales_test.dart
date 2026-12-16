import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/helper/comic_folder_scales.dart';
import 'package:xlist/helper/comic_page_layout.dart';
import 'package:xlist/storages/preferences_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List png;
  setUpAll(() async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-folder-scale-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
    final image = await recorder.endRecording().toImage(100, 200);
    png = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    image.dispose();
  });
  setUp(() {
    Get.put(PreferencesStorage()).comicFolderScales.val = '{}';
  });
  tearDown(Get.reset);
  test(
      'folder identities normalize remote paths and isolate server and account',
      () {
    final a =
        ComicFolderScales.remote('https://nas.test/', '1:2', '/Comics/A/');
    expect(a, ComicFolderScales.remote('https://nas.test', '1:2', 'Comics/A'));
    expect(
        a,
        isNot(
            ComicFolderScales.remote('https://nas.test', '1:3', '/Comics/A')));
    expect(
        a,
        isNot(ComicFolderScales.remote(
            'https://other.test', '1:2', '/Comics/A')));
    expect(
        a,
        isNot(
            ComicFolderScales.remote('https://nas.test', '1:2', '/Comics/B')));
  });
  test(
      'local pictures bind by parent document, without binding adjacent folders',
      () {
    String image(String path) =>
        'content://documents/tree/primary%3ATest/document/${Uri.encodeComponent('primary:Test/$path')}';
    expect(ComicFolderScales.local(image('A/1.png')),
        ComicFolderScales.local(image('A/2.png')));
    expect(ComicFolderScales.local(image('A/1.png')),
        isNot(ComicFolderScales.local(image('B/1.png'))));
  });
  test('folder modes persist independently and malformed preferences fall back',
      () {
    ComicFolderScales.write('a', false, 2.2, null);
    ComicFolderScales.write('b', false, 1, ComicPageFit.screen);
    ComicFolderScales.write('a', true, 1.5, ComicPageFit.width);
    expect(ComicFolderScales.read('a', false)!.zoom, 2.2);
    expect(ComicFolderScales.read('a', true)!.zoom, 1.5);
    expect(ComicFolderScales.read('b', false)!.fit, ComicPageFit.screen);
    Get.find<PreferencesStorage>().comicFolderScales.val = 'invalid';
    expect(ComicFolderScales.read('a', false), isNull);
  });
  testWidgets(
      'reopening applies folder zoom, changing folder isolates and exit flushes pending scale',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pictures = [
      ComicPicture(id: '1', name: '1.png', load: (_) async => MemoryImage(png))
    ];
    Widget reader(String folder) => MaterialApp(
        home: ComicReader(
            folderKey: folder,
            pictures: pictures,
            initialId: '1',
            continuous: false,
            onModeChanged: (_) {},
            onBack: () {}));
    Future<void> settle() async {
      for (var i=0;i<5;i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }
    ComicFolderScales.write('a', false, 2.1, null);
    await tester.pumpWidget(reader('a'));
    await settle();
    await tester.tap(find.byTooltip('显示比例'));
    await settle();
    expect(find.text('210%'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(1.75);
    await tester.pumpWidget(reader('b'));
    await settle();
    expect(find.text('100%'), findsOneWidget);
    expect(ComicFolderScales.read('a', false)!.zoom, closeTo(1.75, .001));
    tester.widget<Slider>(find.byType(Slider)).onChanged!(1.35);
    await tester.pumpWidget(const SizedBox());
    expect(ComicFolderScales.read('b', false)!.zoom, closeTo(1.35, .001));
    await tester.pumpWidget(reader('a'));
    await settle();
    await tester.tap(find.byTooltip('显示比例'));
    await settle();
    expect(find.text('175%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
