import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/navigation_config.dart';

void main() {
  test('navigation order survives persistence including a single entry', () {
    for (final ids in [
      [4],
      [3, 4, 1, 2, 0]
    ]) {
      expect(NavigationConfig.decode(NavigationConfig.encode(ids)), ids);
    }
  });

  test('invalid stored values recover without exceeding five distinct entries',
      () {
    expect(NavigationConfig.decode('[4,4,99,"home",1]'), [4, 1]);
    for (final value in ['[]', 'null', 'broken', '[99]']) {
      expect(NavigationConfig.decode(value), NavigationConfig.defaults);
    }
    for (final ids in [
      <int>[],
      [0, 0],
      [5],
      [0, 1, 2, 3, 4, 0]
    ]) {
      expect(() => NavigationConfig.encode(ids), throwsArgumentError);
    }
  });
}
