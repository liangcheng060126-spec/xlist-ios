import 'dart:convert';

class NavigationConfig {
  static const defaults = [0, 1, 2, 4, 3];
  static const labels = ['首页', '服务器', '播放列表', '设置', '收藏'];

  static List<int> decode(String value) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is! List) return List.of(defaults);
      final ids = decoded
          .whereType<int>()
          .where((id) => id >= 0 && id < 5)
          .toSet()
          .toList();
      return ids.isEmpty ? List.of(defaults) : ids;
    } catch (_) {
      return List.of(defaults);
    }
  }

  static String encode(List<int> ids) {
    if (ids.isEmpty ||
        ids.length > 5 ||
        ids.toSet().length != ids.length ||
        ids.any((id) => id < 0 || id >= 5)) {
      throw ArgumentError('请选择 1～5 个不同的导航入口');
    }
    return jsonEncode(ids);
  }
}
