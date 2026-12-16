import 'package:get_storage/get_storage.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/models/object.dart';

class HiddenFolderStore {
  HiddenFolderStore(
      {dynamic Function(String)? read,
      Future<void> Function(String, List<String>)? write})
      : _read = read ?? ((key) => GetStorage().read(key)),
        _write = write ?? ((key, names) => GetStorage().write(key, names));
  final dynamic Function(String) _read;
  final Future<void> Function(String, List<String>) _write;

  String _key(String scope) => 'hidden-home-$scope';

  List<String> read(String scope) {
    final value = _read(_key(scope));
    return value is List ? value.whereType<String>().toSet().toList() : [];
  }

  Future<void> hide(String scope, String name) =>
      _write(_key(scope), {...read(scope), name}.toList());

  Future<void> restore(String scope, String name) =>
      _write(_key(scope), read(scope).where((value) => value != name).toList());

  Future<void> restoreAll(String scope) => _write(_key(scope), []);

  static List<ObjectModel> visible(
      List<ObjectModel> items, List<String> hidden) {
    final names = hidden.toSet();
    return items
        .where(
            (item) => !FolderOrder.isFolder(item) || !names.contains(item.name))
        .toList();
  }
}
