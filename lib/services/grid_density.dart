import 'package:get/get.dart';
import 'package:xlist/storages/preferences_storage.dart';

class GridDensity extends GetxService {
  GridDensity({int Function()? read, Future<void> Function(int)? write})
      : _write = write ??
            ((value) => Get.find<PreferencesStorage>().setGridColumns(value)) {
    columns.value =
        (read?.call() ?? Get.find<PreferencesStorage>().gridColumns.val)
            .clamp(2, 6)
            .toInt();
  }

  final columns = 3.obs;
  final Future<void> Function(int) _write;

  Future<void> setColumns(int value) async {
    final next = value.clamp(2, 6).toInt();
    if (next == columns.value) return;
    final previous = columns.value;
    columns.value = next;
    try {
      await _write(next);
    } catch (_) {
      if (columns.value == next) columns.value = previous;
      rethrow;
    }
  }
}
