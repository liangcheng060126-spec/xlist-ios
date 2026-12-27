import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/video_folders.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/storages/index.dart';

ObjectModel item(String name, {bool folder = false}) => ObjectModel()
  ..name = name
  ..isDir = folder
  ..type = folder ? FileType.FOLDER : FileType.VIDEO;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('xlist-video-folders-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => temp.path);
    for (final box in ['GetStorage', 'UserStorage', 'PreferencesStorage']) {
      await GetStorage(box, temp.path).initStorage;
    }
    Get.put(UserStorage());
    Get.put(PreferencesStorage());
  });
  setUp(() => Get.find<PreferencesStorage>().sortType.val = SortType.NAME_ASC);
  tearDownAll(() => Get.reset());

  test(
      'parent and child use natural order, skip empty and non-video folders, stop at parent edge',
      () async {
    final reads = <String>[];
    final queue = VideoFolders.remote('/group/1/', load: (path) async {
      reads.add(path);
      return {
        '/group/': [
          for (final n in ['1', '10', '2', '3']) item(n, folder: true),
          item('4.mp4')
        ],
        '/group/2/': <ObjectModel>[],
        '/group/3/': [item('text.txt'), item('fake.mp4', folder: true)],
        '/group/10/': [item('10.mp4'), item('2.mp4'), item('1.jpg')],
        '/group/1/': [item('2.mp4')],
      }[path]!;
    })!;
    expect(reads, isEmpty);
    final next = await queue.adjacent('/group/1/', 1, cancelled: () => false);
    expect(next!.path, '/group/10/');
    expect(next.videos.map((v) => v.name), ['2.mp4', '10.mp4']);
    expect(reads, ['/group/', '/group/2/', '/group/3/', '/group/10/']);
    expect(await queue.adjacent(next.path, 1, cancelled: () => false), isNull);
    expect((await queue.adjacent(next.path, -1, cancelled: () => false))!.path,
        '/group/1/');
    expect(reads.where((e) => e == '/group/'), hasLength(1));
    expect(VideoFolders.remote('/'), isNull);
  });

  test('displayed sibling order wins and a sibling uses descending video order',
      () async {
    Get.find<PreferencesStorage>().sortType.val = SortType.NAME_DESC;
    final queue = VideoFolders.remote('/2/', siblingNames: ['10', '2', '1'],
        load: (path) async {
      expect(path, '/1/');
      return [item('第2集.mp4'), item('第11集.mp4')];
    })!;
    final next = await queue.adjacent('/2/', 1, cancelled: () => false);
    expect(next!.videos.first.name, '第11集.mp4');
    expect(await queue.adjacent('/gone/', 1, cancelled: () => false), isNull);
  });

  test(
      'leaving playback cancels a pending directory read without scanning further',
      () async {
    final waiting = Completer<List<ObjectModel>>();
    final started = Completer<void>();
    var cancelled = false;
    final queue =
        VideoFolders.remote('/1/', siblingNames: ['1', '2', '3'], load: (path) {
      expect(path, '/2/');
      started.complete();
      return waiting.future;
    })!;
    final result = queue.adjacent('/1/', 1, cancelled: () => cancelled);
    await started.future;
    cancelled = true;
    waiting.complete([item('clip.mp4')]);
    expect(await result, isNull);
  });

  test('a server change invalidates the folder queue', () async {
    final user = Get.find<UserStorage>();
    final queue = VideoFolders.remote('/1/', siblingNames: ['1', '2'],
        load: (path) async {
      user.serverId.val++;
      return [item('clip.mp4')];
    })!;
    expect(await queue.adjacent('/1/', 1, cancelled: () => false), isNull);
  });
}
