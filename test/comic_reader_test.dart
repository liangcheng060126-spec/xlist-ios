import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/helper/comic_order.dart';
import 'package:xlist/pages/local_files/images.dart';
import 'package:xlist/pages/setting/preview/image/controller.dart';
import 'package:xlist/pages/setting/preview/image/view.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/reader_display.dart';
import 'package:xlist/storages/preferences_storage.dart';

Future<Uint8List> pictureBytes({int width = 100, int height = 50}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = Colors.blue);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
      .buffer
      .asUint8List();
  image.dispose();
  picture.dispose();
  return bytes;
}

Future<void> decode(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List bytes;
  late Uint8List tallBytes;
  late Uint8List longBytes;
  setUpAll(() async {
    bytes = await pictureBytes();
    tallBytes = await pictureBytes(width: 100, height: 200);
    longBytes = await pictureBytes(width: 100, height: 2000);
    final directory = await Directory.systemTemp.createTemp('xlist-comic-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
  });
  tearDown(() async {
    Get.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(LocalFilesApi.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ReaderDisplaySession.channel, null);
  });

  List<ComicPicture> pictures(List<String> names) => names
      .map((name) => ComicPicture(
          id: name, name: name, load: (_) async => MemoryImage(bytes)))
      .toList();
  Widget reader(List<ComicPicture> items,
          {String? initial, bool continuous = true}) =>
      MaterialApp(
          home: StatefulBuilder(
              builder: (context, change) => ComicReader(
                  pictures: items,
                  initialId: initial ?? items.first.id,
                  continuous: continuous,
                  onModeChanged: (value) => change(() => continuous = value),
                  onBack: () {})));

  test(
      'natural order handles numbers, case, leading zero ties and huge page numbers',
      () {
    expect(ComicOrder.sort(['10.jpg', '2.jpg', '1.jpg'], (s) => s),
        ['1.jpg', '2.jpg', '10.jpg']);
    expect(
        ComicOrder.sort(['页10.PNG', '页02.png', '页2.png', '页1.png'], (s) => s),
        ['页1.png', '页02.png', '页2.png', '页10.PNG']);
    expect(ComicOrder.compare('A2.jpg', 'a10.jpg'), lessThan(0));
    expect(
        ComicOrder.compare(
            '999999999999999999999.png', '1000000000000000000000.png'),
        lessThan(0));
  });

  testWidgets('strip sorts naturally and joins full width pages without gaps',
      (tester) async {
    await tester.pumpWidget(
        reader(pictures(['10.jpg', '2.jpg', '1.jpg']), initial: '1.jpg'));
    await decode(tester);
    final first = tester.getRect(find.byKey(const ValueKey('1.jpg:true')));
    final second = tester.getRect(find.byKey(const ValueKey('2.jpg:true')));
    expect(first.width, 800);
    expect(first.height, closeTo(400, 1));
    expect(second.top, closeTo(first.bottom, .01));
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
    await decode(tester);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'scrolling back reuses nearby images without placeholder height jumps',
      (tester) async {
    final loads = <int, int>{};
    final items = List.generate(
        40,
        (i) => ComicPicture(
            id: '$i',
            name: '$i.png',
            load: (_) async {
              loads[i] = (loads[i] ?? 0) + 1;
              return MemoryImage(Uint8List.fromList(bytes));
            }));
    await tester.pumpWidget(reader(items));
    await decode(tester);
    final scroll = tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first);
    scroll.position.jumpTo(1600);
    await decode(tester);
    expect(find.byKey(const ValueKey('0:true')), findsNothing);
    scroll.position.jumpTo(0);
    await tester.pump();
    final first = tester.getRect(find.byKey(const ValueKey('0:true')));
    expect(first.height, closeTo(400, .01));
    expect(first.top, closeTo(0, .01));
    await decode(tester);
    expect(loads[0], 1);
    expect(tester.getRect(find.byKey(const ValueKey('0:true'))), first);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'evicted distant pages retain geometry while reloading on reverse scroll',
      (tester) async {
    final loads = <int, int>{};
    final pending = <Completer<ImageProvider>>[];
    var delay = false;
    final items = List.generate(
        80,
        (i) => ComicPicture(
            id: '$i',
            name: '$i.png',
            load: (_) async {
              loads[i] = (loads[i] ?? 0) + 1;
              if (delay) {
                final job = Completer<ImageProvider>();
                pending.add(job);
                return job.future;
              }
              return MemoryImage(Uint8List.fromList(bytes));
            }));
    await tester.pumpWidget(reader(items));
    await decode(tester);
    final scroll = tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first);
    for (var i = 1; i <= 20; i++) {
      scroll.position.jumpTo(i * 400.0);
      await decode(tester);
    }
    expect(loads.length, greaterThan(8));
    expect(find.byKey(const ValueKey('0:true')), findsNothing);
    delay = true;
    scroll.position.jumpTo(0);
    await tester.pump();
    expect(loads[0], 2);
    final waiting = tester.getRect(find.byKey(const ValueKey('0:true')));
    expect(waiting.height, closeTo(400, .01));
    for (final job in pending) {
      job.complete(MemoryImage(Uint8List.fromList(bytes)));
    }
    await decode(tester);
    expect(tester.getRect(find.byKey(const ValueKey('0:true'))), waiting);
    expect(scroll.position.pixels, closeTo(0, .01));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'opening middle page anchors selected image and allows reading backwards',
      (tester) async {
    await tester.pumpWidget(
        reader(pictures(['1.jpg', '10.jpg', '2.jpg']), initial: '2.jpg'));
    await decode(tester);
    expect(tester.getTopLeft(find.byKey(const ValueKey('2.jpg:true'))).dy,
        closeTo(0, 1));
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 420));
    await decode(tester);
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('switch restores single image paging and preserves active image',
      (tester) async {
    await tester.pumpWidget(
        reader(pictures(['10.jpg', '2.jpg', '1.jpg']), initial: '2.jpg'));
    await decode(tester);
    await tester.tap(find.byType(Switch));
    await decode(tester);
    expect(tester.widget<Switch>(find.byType(Switch)).value, false);
    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-650, 0));
    await decode(tester);
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await decode(tester);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'large folders load nearby pages with at most three simultaneous requests',
      (tester) async {
    var running = 0, peak = 0, loads = 0;
    final pending = <Completer<ImageProvider>>[];
    final items = List.generate(
        200,
        (i) => ComicPicture(
            id: '$i',
            name: '$i.png',
            load: (_) async {
              loads++;
              running++;
              if (running > peak) peak = running;
              final job = Completer<ImageProvider>();
              pending.add(job);
              try {
                return await job.future;
              } finally {
                running--;
              }
            }));
    await tester.pumpWidget(reader(items));
    await tester.pump();
    expect(loads, inInclusiveRange(1, 3));
    expect(peak, lessThanOrEqualTo(3));
    await tester.pumpWidget(const SizedBox());
    for (final job in pending) {
      job.complete(MemoryImage(bytes));
    }
    await decode(tester);
    expect(loads, lessThan(10));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'tap hides controls without closing and double tap zooms the strip',
      (tester) async {
    await tester.pumpWidget(reader(pictures(['1.jpg', '2.jpg'])));
    await decode(tester);
    await tester.tapAt(const Offset(400, 250));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(ComicReader), findsOneWidget);
    await tester.tapAt(const Offset(400, 250));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(Switch), findsOneWidget);
    await tester.tapAt(const Offset(400, 250));
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tapAt(const Offset(400, 250));
    await decode(tester);
    expect(tester.getSize(find.byKey(const ValueKey('1.jpg:true'))).width,
        closeTo(1600, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed page can be retried independently', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(reader([
      ComicPicture(
          id: '1',
          name: '1.png',
          load: (_) async {
            if (++attempts == 1) throw StateError('offline');
            return MemoryImage(bytes);
          })
    ]));
    await decode(tester);
    expect(find.text('重新加载此页'), findsOneWidget);
    await tester.tap(find.text('重新加载此页'));
    await decode(tester);
    expect(attempts, 2);
    expect(find.text('重新加载此页'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'local folder images use continuous reader and persist toggle across reopening',
      (tester) async {
    final preferences = Get.put(PreferencesStorage());
    preferences.comicReaderEnabled.val = true;
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
      calls.add(call);
      return bytes;
    });
    const entry = LocalEntry(uri: 'content://folder/1', name: '1.png');
    const items = [
      entry,
      LocalEntry(uri: 'content://folder/10', name: '10.png'),
      LocalEntry(uri: 'content://folder/text', name: 'a.txt')
    ];
    await tester.pumpWidget(
        const MaterialApp(home: LocalImagesPage(entry: entry, entries: items)));
    await decode(tester);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(
        calls.every((c) =>
            c.method == 'image' &&
            c.arguments['maxHeight'] == 8192 &&
            c.arguments['maxWidth'] <= 1536),
        true);
    await tester.tap(find.byType(Switch));
    await decode(tester);
    expect(PreferencesStorage().comicReaderEnabled.val, false);
    expect(SettingImageController().comicReaderEnabled.value, false);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
        const MaterialApp(home: LocalImagesPage(entry: entry, entries: items)));
    await decode(tester);
    expect(tester.widget<Switch>(find.byType(Switch)).value, false);
    expect(find.byType(PageView), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    preferences.comicReaderEnabled.val = true;
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'image settings survives route controller removal during fast reopening',
      (tester) async {
    Get.put(DeviceInfoService());
    final preferences = Get.put(PreferencesStorage());
    preferences.comicReaderEnabled.val = true;
    Get.put(SettingImageController());
    await tester.pumpWidget(ScreenUtilInit(
        builder: (_, __) => const GetMaterialApp(home: SettingImagePage())));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CupertinoSwitch));
    await tester.pumpAndSettle();
    expect(preferences.comicReaderEnabled.val, false);
    Get.delete<SettingImageController>();
    await tester.tap(find.byType(CupertinoSwitch));
    await tester.pumpAndSettle();
    expect(preferences.comicReaderEnabled.val, true);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ScreenUtilInit(
        builder: (_, __) => const GetMaterialApp(home: SettingImagePage())));
    await tester.pumpAndSettle();
    expect(tester.widget<CupertinoSwitch>(find.byType(CupertinoSwitch)).value,
        true);
    await tester.pumpWidget(const SizedBox());
  });

  test('reader display sessions keep distinct identities and release only once',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ReaderDisplaySession.channel, (call) async {
      calls.add(call);
      return null;
    });
    final first = ReaderDisplaySession(), second = ReaderDisplaySession();
    await first.open();
    await second.open();
    await first.close();
    await first.close();
    await second.refresh();
    await second.close();
    await second.refresh();
    expect(calls.map((c) => c.method),
        ['enter', 'enter', 'leave', 'enter', 'leave']);
    expect(calls[0].arguments['id'], calls[2].arguments['id']);
    expect(calls[1].arguments['id'], calls[3].arguments['id']);
    expect(calls[1].arguments['id'], calls[4].arguments['id']);
    expect(calls[0].arguments['id'], isNot(calls[1].arguments['id']));
  });

  testWidgets('reader reapplies display on resume and releases on exit',
      (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ReaderDisplaySession.channel, (call) async {
      calls.add(call);
      return null;
    });
    await tester.pumpWidget(reader(pictures(['1.jpg'])));
    await decode(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(calls.map((c) => c.method), ['enter', 'enter', 'leave']);
    expect(calls.map((c) => c.arguments['id']).toSet().length, 1);
  });

  testWidgets('rotation fills the new width and preserves the reading position',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = pictures(List.generate(20, (i) => '$i.jpg'));
    await tester.pumpWidget(reader(items));
    await decode(tester);
    final scroll = tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first);
    scroll.position.jumpTo(620);
    await decode(tester);
    final before = tester.getRect(find.byKey(const ValueKey('2.jpg:true')));
    expect(find.text('3 / 20'), findsOneWidget);
    tester.view.physicalSize = const Size(1000, 600);
    await decode(tester);
    final after = tester.getRect(find.byKey(const ValueKey('2.jpg:true')));
    expect(after.width, 1000);
    expect(after.top / after.width, closeTo(before.top / before.width, .01));
    expect(find.text('3 / 20'), findsOneWidget);
    tester.view.physicalSize = const Size(600, 1000);
    await decode(tester);
    final restored = tester.getRect(find.byKey(const ValueKey('2.jpg:true')));
    expect(restored.top, closeTo(before.top, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'single image mode also fits landscape without resetting the page',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(reader(pictures(['1.jpg', '2.jpg', '3.jpg']),
        initial: '2.jpg', continuous: false));
    await decode(tester);
    tester.view.physicalSize = const Size(1000, 600);
    await decode(tester);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(
        tester.getSize(find.byKey(const ValueKey('2.jpg:false'))).width, 1000);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'pictures extend behind cutouts while controls stay in the safe area',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(
                size: Size(800, 600),
                padding: EdgeInsets.fromLTRB(24, 30, 24, 20)),
            child: ComicReader(
                pictures: pictures(['1.jpg']),
                initialId: '1.jpg',
                continuous: true,
                onModeChanged: (_) {},
                onBack: () {}))));
    await decode(tester);
    final image = tester.getRect(find.byKey(const ValueKey('1.jpg:true')));
    expect(image.left, 0);
    expect(image.width, 800);
    final back = tester.getRect(find.byTooltip('返回'));
    expect(back.left, greaterThanOrEqualTo(24));
    expect(back.top, greaterThanOrEqualTo(30));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'scale slider shrinks and enlarges without stretching and original resets it',
      (tester) async {
    await tester.pumpWidget(reader(pictures(['1.jpg', '2.jpg'])));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    final slider = find.byKey(const ValueKey('reader-scale-slider'));
    tester.widget<Slider>(slider).onChanged!(.5);
    await decode(tester);
    var rect = tester.getRect(find.byKey(const ValueKey('1.jpg:true')));
    expect(rect.width, 400);
    expect(rect.height, 200);
    expect(rect.left, 200);
    expect(find.text('50%'), findsOneWidget);
    tester.widget<Slider>(slider).onChanged!(2);
    await decode(tester);
    rect = tester.getRect(find.byKey(const ValueKey('1.jpg:true')));
    expect(rect.width / rect.height, closeTo(2, .001));
    expect(rect.width, 1600);
    await tester.tap(find.text('原图比例（适宽）'));
    await decode(tester);
    expect(tester.getSize(find.byKey(const ValueKey('1.jpg:true'))).width, 800);
    expect(find.text('100%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('fit screen contains a tall image and track taps change scale',
      (tester) async {
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'tall',
          name: 'tall.png',
          load: (_) async => MemoryImage(tallBytes))
    ]));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    await tester.tap(find.text('适屏'));
    await decode(tester);
    final rect = tester.getRect(find.byKey(const ValueKey('tall:true')));
    expect(rect.width, closeTo(300, 1));
    expect(rect.height, closeTo(600, 1));
    final slider = find.byKey(const ValueKey('reader-scale-slider'));
    final area = tester.getRect(slider);
    await tester.tapAt(Offset(area.right - 90, area.center.dy));
    await decode(tester);
    expect(tester.widget<Slider>(slider).value, greaterThan(2));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'single image mode scale controls update the rendered photo and preserve its page',
      (tester) async {
    await tester.pumpWidget(reader(pictures(['1.jpg', '2.jpg']),
        initial: '2.jpg', continuous: false));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    tester
        .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
        .onChanged!(1.5);
    await decode(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    final size = tester.getRect(find.byKey(const ValueKey('2.jpg:false')));
    expect(size.width, closeTo(1200, 1));
    await tester.tap(find.text('原图比例（适宽）'));
    await decode(tester);
    expect(tester.getRect(find.byKey(const ValueKey('2.jpg:false'))).width,
        closeTo(800, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('fit screen can reduce a long image below ten percent',
      (tester) async {
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'long',
          name: 'long.png',
          load: (_) async => MemoryImage(longBytes))
    ]));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    await tester.tap(find.text('适屏'));
    await decode(tester);
    final size = tester.getSize(find.byKey(const ValueKey('long:true')));
    expect(size.width, closeTo(30, 1));
    expect(size.height, closeTo(600, 1));
    expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
            .value,
        closeTo(.0375, .001));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  void phoneView(WidgetTester tester, {Size size = const Size(400, 800)}) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets(
      'single long page uses image bounds, starts at top and pans without blank overscroll',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'long',
          name: 'long.png',
          load: (_) async => MemoryImage(longBytes))
    ], continuous: false));
    await decode(tester);
    var rect = tester.getRect(find.byKey(const ValueKey('long:false')));
    expect(rect.width, 400);
    expect(rect.height, closeTo(8000, 1));
    expect(rect.top, closeTo(0, 1));
    expect(find.byType(SingleChildScrollView), findsNothing);
    await tester.drag(find.byType(PhotoViewGallery), const Offset(0, -10000));
    await tester.pump(const Duration(seconds: 1));
    rect = tester.getRect(find.byKey(const ValueKey('long:false')));
    expect(rect.top, lessThanOrEqualTo(0));
    expect(rect.bottom, closeTo(800, 2));
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    await tester.tap(find.text('适屏'));
    await decode(tester);
    rect = tester.getRect(find.byKey(const ValueKey('long:false')));
    expect(rect.height, closeTo(800, 1));
    expect(rect.width, closeTo(40, 1));
    expect(rect.top, closeTo(0, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'single double tap keeps the tapped image point and restores sensible bounds',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'page',
          name: 'page.png',
          load: (_) async => MemoryImage(tallBytes))
    ], continuous: false));
    await decode(tester);
    const point = Offset(100, 250);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tapAt(point);
    await decode(tester);
    var rect = tester.getRect(find.byKey(const ValueKey('page:false')));
    expect(rect.width, closeTo(800, 1));
    expect(rect.height, closeTo(1600, 1));
    expect(rect.left + rect.width * .25, closeTo(point.dx, 1));
    expect(rect.top + rect.height * .3125, closeTo(point.dy, 1));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tapAt(point);
    await decode(tester);
    rect = tester.getRect(find.byKey(const ValueKey('page:false')));
    expect(rect.width, closeTo(400, 1));
    expect(rect.top, closeTo(0, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'each single page keeps its own zoom instead of inheriting a cropped previous page',
      (tester) async {
    phoneView(tester);
    final items = ['1', '2']
        .map((id) => ComicPicture(
            id: id, name: '$id.png', load: (_) async => MemoryImage(tallBytes)))
        .toList();
    await tester.pumpWidget(reader(items, initial: '1', continuous: false));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    tester
        .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
        .onChanged!(2);
    await decode(tester);
    final before = tester.getRect(find.byKey(const ValueKey('1:false')));
    tester
        .widget<PhotoViewGallery>(find.byType(PhotoViewGallery))
        .pageController!
        .jumpToPage(1);
    await decode(tester);
    expect(tester.getRect(find.byKey(const ValueKey('2:false'))).width,
        closeTo(400, 1));
    tester
        .widget<PhotoViewGallery>(find.byType(PhotoViewGallery))
        .pageController!
        .jumpToPage(0);
    await decode(tester);
    expect(tester.getRect(find.byKey(const ValueKey('1:false'))), before);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('rotating a single long page preserves the point being read',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'long',
          name: 'long.png',
          load: (_) async => MemoryImage(longBytes))
    ], continuous: false));
    await decode(tester);
    await tester.drag(find.byType(PhotoViewGallery), const Offset(0, -1000));
    await tester.pump(const Duration(seconds: 1));
    final before = tester.getRect(find.byKey(const ValueKey('long:false')));
    final fraction = (400 - before.top) / before.height;
    tester.view.physicalSize = const Size(800, 400);
    await decode(tester);
    final after = tester.getRect(find.byKey(const ValueKey('long:false')));
    expect((200 - after.top) / after.height, closeTo(fraction, .002));
    expect(after.width, 800);
    tester.view.physicalSize = const Size(400, 800);
    await decode(tester);
    final restored = tester.getRect(find.byKey(const ValueKey('long:false')));
    expect((400 - restored.top) / restored.height, closeTo(fraction, .002));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'single fill covers the viewport and shrinking cannot create extra empty margins',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader(pictures(['wide']), continuous: false));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    await tester.tap(find.text('铺满'));
    await decode(tester);
    var rect = tester.getRect(find.byKey(const ValueKey('wide:false')));
    expect(rect.width, greaterThanOrEqualTo(400));
    expect(rect.height, closeTo(800, 1));
    expect(rect.top, closeTo(0, 1));
    expect(rect.width / rect.height, closeTo(2, .001));
    tester
        .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
        .onChanged!(.05);
    await decode(tester);
    rect = tester.getRect(find.byKey(const ValueKey('wide:false')));
    expect(rect.width, closeTo(400, 1));
    expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
            .value,
        1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'zoom retains the visible image while a sharper decode is pending',
      (tester) async {
    phoneView(tester);
    final pending = Completer<ImageProvider>();
    final pixels = <int>[];
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'page',
          name: 'page.png',
          load: (p) async {
            pixels.add(p);
            if (p > 400) return await pending.future;
            return MemoryImage(tallBytes);
          })
    ], continuous: false));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    tester
        .widget<Slider>(find.byKey(const ValueKey('reader-scale-slider')))
        .onChanged!(2);
    await decode(tester);
    expect(pixels.last, greaterThan(400));
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    pending.complete(MemoryImage(tallBytes));
    await decode(tester);
    expect(tester.getRect(find.byKey(const ValueKey('page:false'))).width,
        closeTo(800, 1));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'single pinch enlarges the actual image without an inner scroll view',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'page',
          name: 'page.png',
          load: (_) async => MemoryImage(tallBytes))
    ], continuous: false));
    await decode(tester);
    final first = await tester.startGesture(const Offset(160, 350), pointer: 1);
    final second =
        await tester.startGesture(const Offset(240, 450), pointer: 2);
    await first.moveTo(const Offset(120, 300));
    await second.moveTo(const Offset(280, 500));
    await tester.pump();
    await first.up();
    await second.up();
    await decode(tester);
    final rect = tester.getRect(find.byKey(const ValueKey('page:false')));
    expect(rect.width, greaterThan(600));
    expect(rect.width / rect.height, closeTo(.5, .001));
    expect(rect.left, lessThanOrEqualTo(0));
    expect(rect.right, greaterThanOrEqualTo(400));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('single fill mode adapts both ways through rotation',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader(pictures(['wide']), continuous: false));
    await decode(tester);
    await tester.tap(find.byTooltip('显示比例'));
    await tester.pump();
    await tester.tap(find.text('铺满'));
    await decode(tester);
    tester.view.physicalSize = const Size(800, 400);
    await decode(tester);
    var rect = tester.getRect(find.byKey(const ValueKey('wide:false')));
    expect(rect.width, closeTo(800, 1));
    expect(rect.height, closeTo(400, 1));
    tester.view.physicalSize = const Size(400, 800);
    await decode(tester);
    rect = tester.getRect(find.byKey(const ValueKey('wide:false')));
    expect(rect.height, closeTo(800, 1));
    expect(rect.width, greaterThanOrEqualTo(400));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('double tap zoom animates and yields immediately to a new touch',
      (tester) async {
    phoneView(tester);
    await tester.pumpWidget(reader([
      ComicPicture(
          id: 'page',
          name: 'page.png',
          load: (_) async => MemoryImage(tallBytes))
    ], continuous: false));
    await decode(tester);
    await tester.tapAt(const Offset(100, 250));
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tapAt(const Offset(100, 250));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final partial =
        tester.getRect(find.byKey(const ValueKey('page:false'))).width;
    expect(partial, greaterThan(400));
    expect(partial, lessThan(800));
    final finger = await tester.startGesture(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getRect(find.byKey(const ValueKey('page:false'))).width,
        closeTo(partial, 1));
    await finger.cancel();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
