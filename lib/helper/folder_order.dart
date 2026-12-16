import 'dart:convert';
import 'dart:async';
import 'package:crypto/crypto.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:xlist/helper/click_frequency.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/storages/preferences_storage.dart';

class FolderOrder {
  static bool isFolder(ObjectModel item) =>
      item.isDir == true || item.type == 1;

  static String scope(int serverId, String serverUrl, String path) {
    final directory =
        '/${path.split('/').where((p) => p.isNotEmpty).join('/')}';
    return 'folder-order-v1-${sha256.convert(utf8.encode(jsonEncode([
          serverId,
          serverUrl.replaceAll(RegExp(r'/+$'), ''),
          directory,
        ])))}';
  }

  /// Substitute folder slots only; leave file ordering untouched.
  static List<ObjectModel> apply(List<ObjectModel> items, List<String> saved) {
    final rank = <String, int>{};
    for (final name in saved) {
      rank.putIfAbsent(name, () => rank.length);
    }
    final folders = items.where(isFolder).toList();
    final original = {
      for (var i = 0; i < folders.length; i++) folders[i].name: i
    };
    folders.sort((a, b) {
      final comparison =
          (rank[a.name] ?? rank.length).compareTo(rank[b.name] ?? rank.length);
      return comparison == 0
          ? original[a.name]!.compareTo(original[b.name]!)
          : comparison;
    });
    var index = 0;
    return items
        .map((item) => isFolder(item) ? folders[index++] : item)
        .toList();
  }

  static List<ObjectModel> move(
      List<ObjectModel> items, String from, String to) {
    final folders = items.where(isFolder).toList();
    final oldIndex = folders.indexWhere((f) => f.name == from);
    final newIndex = folders.indexWhere((f) => f.name == to);
    if (oldIndex < 0 || newIndex < 0 || oldIndex == newIndex)
      return List.of(items);
    folders.insert(newIndex, folders.removeAt(oldIndex));
    return apply(items, folders.map((f) => f.name!).toList());
  }
}

class FolderOrderStore {
  FolderOrderStore(
      {dynamic Function(String)? read,
      Future<void> Function(String, List<String>)? write})
      : _read = read ?? ((key) => GetStorage().read(key)),
        _write = write ?? ((key, names) => GetStorage().write(key, names));
  final dynamic Function(String) _read;
  final Future<void> Function(String, List<String>) _write;

  List<String> read(String scope) {
    final value = _read(scope);
    return value is List ? value.whereType<String>().toSet().toList() : [];
  }

  Future<void> save(String scope, List<ObjectModel> items) => _write(
      scope, items.where(FolderOrder.isFolder).map((f) => f.name!).toList());
  Future<void> clear(String scope) => _write(scope, []);
}

mixin FolderOrdering on GetxController {
  RxList<ObjectModel> get objects;
  String get folderOrderScope;
  RxInt get sortType;
  Future<void> getObjectList({bool refresh = false, bool retryAuth = true});
  final hasCustomFolderOrder = false.obs;
  final isFolderDragMode = false.obs;
  String? _dragScope;

  void startFolderDragMode() {
    if (!objects.any(FolderOrder.isFolder)) return;
    _dragScope = folderOrderScope;
    isFolderDragMode.value = true;
    DiagnosticLog.instance.record('folder.mode_enabled');
  }

  void stopFolderDragMode() {
    if (isFolderDragMode.value)
      DiagnosticLog.instance.record('folder.mode_disabled');
    isFolderDragMode.value = false;
    _dragScope = null;
  }

  final FolderOrderStore _folderOrderStore = FolderOrderStore();
  bool _savingOrder = false;
  StreamSubscription<String>? _clickSubscription;
  ClickFrequencyStore get clickFrequencyStore => ClickFrequencyStore.instance;

  @override
  void onInit() {
    super.onInit();
    _clickSubscription = ClickFrequencyStore.changes.stream.listen((scope) {
      if (!isClosed &&
          scope == folderOrderScope &&
          sortType.value == SortType.CLICK_DESC) {
        objects.assignAll(clickFrequencyStore.sort(objects.toList(), scope));
      }
    });
  }

  @override
  void onClose() {
    _clickSubscription?.cancel();
    super.onClose();
  }

  List<ObjectModel> applyFolderOrder(List<ObjectModel> sorted) {
    if (isFolderDragMode.value && _dragScope != folderOrderScope)
      stopFolderDragMode();
    if (sortType.value == SortType.CLICK_DESC) {
      hasCustomFolderOrder.value = false;
      return clickFrequencyStore.sort(sorted, folderOrderScope);
    }
    final saved = _folderOrderStore.read(folderOrderScope);
    hasCustomFolderOrder.value = saved.isNotEmpty;
    return FolderOrder.apply(sorted, saved);
  }

  Future<void> reorderFolders(String from, String to) async {
    if (_savingOrder || from == to) return;
    _savingOrder = true;
    if (sortType.value == SortType.CLICK_DESC) {
      sortType.value = SortType.NAME_ASC;
      Get.find<PreferencesStorage>().sortType.val = SortType.NAME_ASC;
    }
    final scope = folderOrderScope;
    final before = objects.toList();
    final after = FolderOrder.move(before, from, to);
    objects.assignAll(after);
    try {
      await _folderOrderStore.save(scope, after);
      if (folderOrderScope == scope) hasCustomFolderOrder.value = true;
    } catch (_) {
      if (folderOrderScope == scope) objects.assignAll(before);
      SmartDialog.showToast('排序保存失败，请重试');
    } finally {
      _savingOrder = false;
    }
  }

  Future<void> clearFolderOrder() async {
    await _folderOrderStore.clear(folderOrderScope);
    hasCustomFolderOrder.value = false;
  }

  Future<void> resetFolderOrder() async {
    await clearFolderOrder();
    await getObjectList();
  }
}
