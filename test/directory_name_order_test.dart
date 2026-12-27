import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/common/utils.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/click_frequency.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/object.dart';

ObjectModel folder(String name) => ObjectModel()
  ..name = name
  ..type = FileType.FOLDER
  ..isDir = true;

ObjectModel file(String name) => ObjectModel()
  ..name = name
  ..type = 2
  ..isDir = false;

List<String?> names(List<ObjectModel> items) =>
    items.map((item) => item.name).toList();

void main() {
  test('numeric folders 1 through 109 sort naturally in both directions', () {
    final expected = List.generate(109, (i) => '${i + 1}');
    final serverOrder = [...expected]..sort();
    final items = serverOrder.map(folder).toList();
    expect(
        names(CommonUtils.sortObjectList(items, SortType.NAME_ASC)), expected);
    expect(names(CommonUtils.sortObjectList(items, SortType.NAME_DESC)),
        expected.reversed);
    expect(names(items), serverOrder);
  });

  test('folders stay first with multiple numbers and zero padding', () {
    final items = [
      file('第2季第10集.mp4'),
      folder('10'),
      file('第10季第1集.mp4'),
      folder('02'),
      file('第2季第3集.mp4'),
      folder('2'),
    ];
    expect(names(CommonUtils.sortObjectList(items, SortType.NAME_ASC)),
        ['2', '02', '10', '第2季第3集.mp4', '第2季第10集.mp4', '第10季第1集.mp4']);
    expect(names(CommonUtils.sortObjectList(items, SortType.NAME_DESC)),
        ['10', '02', '2', '第10季第1集.mp4', '第2季第10集.mp4', '第2季第3集.mp4']);
  });

  test('saved folders keep priority over naturally ordered additions', () {
    final items = ['10', '100', '2', '1'].map(folder).toList();
    final sorted = CommonUtils.sortObjectList(items, SortType.NAME_ASC);
    expect(names(FolderOrder.apply(sorted, ['100', '1'])),
        ['100', '1', '2', '10']);
  });

  test('click frequency uses natural names only to break ties', () async {
    final disk = <String, dynamic>{};
    final store = ClickFrequencyStore(
      read: (key) => disk[key],
      write: (key, value) async {
        disk[key] = value;
      },
    );
    await store.record('root', '100', folder: true);
    final items = ['10', '100', '2', '1'].map(folder).toList();
    expect(names(store.sort(items, 'root')), ['100', '1', '2', '10']);
  });
}
