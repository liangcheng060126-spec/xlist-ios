import 'dart:async';
import 'dart:convert';
import 'package:collection/collection.dart' show compareNatural;
import 'package:get_storage/get_storage.dart';
import 'package:xlist/models/object.dart';

class ClickFrequencyStore {
  ClickFrequencyStore(
      {dynamic Function(String)? read,
      Future<void> Function(String, Map<String, int>)? write})
      : _read = read ?? ((key) => GetStorage().read(key)),
        _write = write ?? ((key, counts) => GetStorage().write(key, counts));

  static final instance = ClickFrequencyStore();
  static final changes = StreamController<String>.broadcast();
  final dynamic Function(String) _read;
  final Future<void> Function(String, Map<String, int>) _write;
  final Map<String, Future<void>> _pending = {};

  String _storageKey(String scope) => 'click-frequency-v1-$scope';
  static String _itemKey(String name, bool folder) =>
      jsonEncode([folder, name]);
  static bool _isFolder(ObjectModel item) =>
      item.isDir == true || item.type == 1;

  Map<String, int> _counts(String scope) {
    final value = _read(_storageKey(scope));
    if (value is! Map) return {};
    return {
      for (final entry in value.entries)
        if (entry.key is String && entry.value is int && entry.value > 0)
          entry.key as String: entry.value as int
    };
  }

  Future<void> record(String scope, String name, {required bool folder}) {
    // Serialize writes for a directory so rapid taps cannot lose increments.
    final next = (_pending[scope] ?? Future<void>.value())
        .catchError((_) {})
        .then((_) async {
      final counts = _counts(scope);
      final key = _itemKey(name, folder);
      counts[key] = (counts[key] ?? 0) + 1;
      await _write(_storageKey(scope), counts);
      changes.add(scope);
    });
    _pending[scope] = next;
    void remove() {
      if (identical(_pending[scope], next)) _pending.remove(scope);
    }

    unawaited(next.then<void>((_) => remove(),
        onError: (Object _, StackTrace __) => remove()));
    return next;
  }

  List<ObjectModel> sort(List<ObjectModel> items, String scope) {
    final counts = _counts(scope);
    final scores = items
        .map((item) => counts[_itemKey(item.name ?? '', _isFolder(item))] ?? 0)
        .toList();
    final indices = List.generate(items.length, (index) => index);
    indices.sort((a, b) {
      final folderA = _isFolder(items[a]), folderB = _isFolder(items[b]);
      if (folderA != folderB) return folderA ? -1 : 1;
      final frequency = scores[b].compareTo(scores[a]);
      if (frequency != 0) return frequency;
      final name = compareNatural(items[a].name ?? '', items[b].name ?? '');
      return name != 0 ? name : a.compareTo(b);
    });
    return indices.map((index) => items[index]).toList();
  }
}
