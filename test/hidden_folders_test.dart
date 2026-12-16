import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/helper/hidden_folders.dart';
import 'package:xlist/models/object.dart';

void main() {
  test(
      'hidden folders persist, isolate servers and can be restored individually',
      () async {
    final disk = <String, dynamic>{};
    HiddenFolderStore store() => HiddenFolderStore(
        read: (key) => disk[key],
        write: (key, names) async {
          disk[key] = names;
        });
    final first = FolderOrder.scope(1, 'http://server:5244', '/');
    final otherAccount = FolderOrder.scope(2, 'http://server:5244', '/');
    final otherServer = FolderOrder.scope(1, 'http://other:5244', '/');
    await store().hide(first, '照片');
    await store().hide(first, '视频');
    await store().hide(first, '照片');
    expect(store().read(first), ['照片', '视频']);
    expect(store().read(otherAccount), isEmpty);
    expect(store().read(otherServer), isEmpty);
    await store().restore(first, '照片');
    expect(store().read(first), ['视频']);
    await store().restoreAll(first);
    expect(store().read(first), isEmpty);
  });

  test(
      'hiding only filters folders and preserves the unfiltered order for restore',
      () {
    final items = [
      ObjectModel.fromJson({'name': 'keep', 'is_dir': true, 'type': 1}),
      ObjectModel.fromJson({'name': 'hidden', 'is_dir': true, 'type': 1}),
      ObjectModel.fromJson({'name': 'hidden', 'is_dir': false, 'type': 0}),
      ObjectModel.fromJson({'name': 'end', 'is_dir': true, 'type': 1}),
    ];
    final visible = HiddenFolderStore.visible(items, ['hidden']);
    expect(visible, [items[0], items[2], items[3]]);
    expect(items.length, 4);
    expect(HiddenFolderStore.visible(items, []), items);
  });
}
