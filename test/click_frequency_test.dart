import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/click_frequency.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/object.dart';

ObjectModel folder(String name) =>
    ObjectModel.fromJson({'name': name, 'type': 1, 'is_dir': true});
ObjectModel file(String name) =>
    ObjectModel.fromJson({'name': name, 'type': 2, 'is_dir': false});
List<String?> names(List<ObjectModel> items) =>
    items.map((item) => item.name).toList();

class _Listing extends GetxController with FolderOrdering {
  _Listing(this.folderOrderScope, this.clickFrequencyStore);
  @override
  final String folderOrderScope;
  @override
  final ClickFrequencyStore clickFrequencyStore;
  @override
  final sortType = SortType.CLICK_DESC.obs;
  @override
  final objects = <ObjectModel>[].obs;
  @override
  Future<void> getObjectList(
      {bool refresh = false, bool retryAuth = true}) async {}
}

void main() {
  test(
      'frequency persists and isolates directory, server, account and item kind',
      () async {
    final disk = <String, dynamic>{};
    ClickFrequencyStore store() => ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          disk[key] = Map.of(value);
        });
    final scope = FolderOrder.scope(1, 'http://nas:5244/', '/a/');
    final otherDirectory = FolderOrder.scope(1, 'http://nas:5244', '/b');
    final otherServer = FolderOrder.scope(1, 'http://other:5244', '/a');
    final otherAccount = FolderOrder.scope(2, 'http://nas:5244', '/a');
    final items = [folder('a'), folder('b'), file('a'), file('b')];
    final first = store();
    await first.record(scope, 'b', folder: true);
    await first.record(scope, 'a', folder: false);
    expect(names(store().sort(items, scope)), ['b', 'a', 'a', 'b']);
    for (final other in [otherDirectory, otherServer, otherAccount]) {
      expect(names(store().sort(items, other)), ['a', 'b', 'a', 'b']);
    }
    expect(names(items), ['a', 'b', 'a', 'b']);
  });

  test('rapid taps are serialized and highest count wins after a new instance',
      () async {
    final disk = <String, dynamic>{};
    final store = ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          disk[key] = Map.of(value);
        });
    await Future.wait(
        List.generate(10, (_) => store.record('root', 'b', folder: true)));
    for (var i = 0; i < 9; i++) {
      await store.record('root', 'a', folder: true);
    }
    final reloaded = ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          disk[key] = value;
        });
    expect(
        names(reloaded.sort([folder('a'), folder('b')], 'root')), ['b', 'a']);
  });

  test('ties sort by name and frequency never moves files before folders',
      () async {
    final disk = <String, dynamic>{};
    final store = ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          disk[key] = value;
        });
    await store.record('root', 'file', folder: false);
    expect(names(store.sort([file('file'), folder('b'), folder('a')], 'root')),
        ['a', 'b', 'file']);
    expect(names(store.sort([folder('deleted'), folder('new')], 'root')),
        ['deleted', 'new']);
  });

  test(
      'a visible frequency listing updates locally and ignores unrelated events',
      () async {
    final disk = <String, dynamic>{};
    final store = ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          disk[key] = value;
        });
    final controller = _Listing('root', store);
    controller.objects.assignAll([folder('a'), folder('b')]);
    controller.onInit();
    addTearDown(controller.onClose);
    await store.record('another-directory', 'b', folder: true);
    await Future<void>.delayed(Duration.zero);
    expect(names(controller.objects), ['a', 'b']);
    await store.record('root', 'b', folder: true);
    await Future<void>.delayed(Duration.zero);
    expect(names(controller.objects), ['b', 'a']);
    expect(names(controller.applyFolderOrder([folder('a'), folder('b')])),
        ['b', 'a']);
    controller.sortType.value = SortType.NAME_ASC;
    await store.record('root', 'a', folder: true);
    await store.record('root', 'a', folder: true);
    await Future<void>.delayed(Duration.zero);
    expect(names(controller.objects), ['b', 'a']);
  });

  test('a failed write does not poison later counter updates', () async {
    final disk = <String, dynamic>{};
    var fail = true;
    final store = ClickFrequencyStore(
        read: (key) => disk[key],
        write: (key, value) async {
          if (fail) throw StateError('disk unavailable');
          disk[key] = value;
        });
    await expectLater(
        store.record('root', 'b', folder: true), throwsStateError);
    fail = false;
    await store.record('root', 'b', folder: true);
    expect(names(store.sort([folder('a'), folder('b')], 'root')), ['b', 'a']);
  });
}
