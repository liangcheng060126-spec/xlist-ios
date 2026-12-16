class ComicOrder {
  static int compare(String a, String b) {
    final chunks = RegExp(r'\d+|\D+');
    final left =
        chunks.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
    final right =
        chunks.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
    for (var i = 0; i < left.length && i < right.length; i++) {
      var x = left[i], y = right[i];
      int result;
      if (RegExp(r'^\d').hasMatch(x) && RegExp(r'^\d').hasMatch(y)) {
        x = x.replaceFirst(RegExp(r'^0+(?=\d)'), '');
        y = y.replaceFirst(RegExp(r'^0+(?=\d)'), '');
        result = x.length.compareTo(y.length);
        if (result == 0) result = x.compareTo(y);
      } else {
        result = x.compareTo(y);
      }
      if (result != 0) return result;
    }
    return left.length.compareTo(right.length);
  }

  static List<T> sort<T>(List<T> items, String Function(T) name) {
    final indices = List.generate(items.length, (i) => i);
    indices.sort((a, b) {
      final result = compare(name(items[a]), name(items[b]));
      return result == 0 ? a.compareTo(b) : result;
    });
    return indices.map((index) => items[index]).toList();
  }
}
