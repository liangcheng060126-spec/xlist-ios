import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/object.dart';

ObjectModel folder(String name) =>
    ObjectModel.fromJson({'name': name, 'type': 1, 'is_dir': true, 'size': 0});
ObjectModel file(String name) => ObjectModel.fromJson(
    {'name': name, 'type': 2, 'is_dir': false, 'size': 10});
List<String?> names(List<ObjectModel> items) =>
    items.map((i) => i.name).toList();
void main() {
  test('dragging down or up changes folder slots without moving files', () {
    final items = [folder('a'), file('video.mp4'), folder('b'), folder('c')];
    expect(
        names(FolderOrder.move(items, 'a', 'c')), ['b', 'video.mp4', 'c', 'a']);
    expect(
        names(FolderOrder.move(items, 'c', 'a')), ['c', 'video.mp4', 'a', 'b']);
    expect(names(items), ['a', 'video.mp4', 'b', 'c']);
    expect(names(FolderOrder.move(items, 'video.mp4', 'a')), names(items));
  });
  test('refresh keeps custom order, skips deleted folders and appends new ones',
      () {
    final items = [folder('new'), folder('a'), folder('c'), file('x.mp4')];
    expect(names(FolderOrder.apply(items, ['c', 'deleted', 'c', 'a'])),
        ['c', 'a', 'new', 'x.mp4']);
  });
  test('server and directory scopes isolate saved ordering', () {
    expect(FolderOrder.scope(1, 'http://nas:5244/', '/a/'),
        FolderOrder.scope(1, 'http://nas:5244', '/a'));
    final root = FolderOrder.scope(1, 'http://nas:5244', '/');
    expect(root, isNot(FolderOrder.scope(1, 'http://nas:5244', '/a')));
    expect(root, isNot(FolderOrder.scope(2, 'http://nas:5244', '/')));
    expect(root, isNot(FolderOrder.scope(1, 'http://other:5244', '/')));
  });
  test('stored ordering survives a new store instance and can be reset',
      () async {
    final saved = <String, dynamic>{};
    FolderOrderStore store() => FolderOrderStore(
        read: (key) => saved[key],
        write: (key, value) async {
          saved[key] = List.of(value);
        });
    final scope = FolderOrder.scope(1, 'http://nas', '/');
    await store().save(scope, [folder('b'), file('x'), folder('a')]);
    expect(
        names(
            FolderOrder.apply([folder('a'), folder('b')], store().read(scope))),
        ['b', 'a']);
    await store().clear(scope);
    expect(store().read(scope), isEmpty);
  });
}
