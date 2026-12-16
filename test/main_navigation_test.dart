import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/main_tab_scaffold.dart';

void main() {
  testWidgets(
      'reordered navigation selects stable page IDs and supports one entry',
      (tester) async {
    var selected = 4;
    var ids = [4, 0, 3];
    var customized = 0;
    late StateSetter update;
    await tester.pumpWidget(
        MaterialApp(home: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return MainTabScaffold(
          currentIndex: selected,
          tabIds: ids,
          onCustomize: () => customized++,
          onChanged: (id) => setState(() => selected = id),
          builders: List.generate(5, (i) => () => Text('content $i')));
    })));
    expect(find.text('content 4'), findsOneWidget);
    await tester.longPress(find.text('收藏'));
    expect(customized, 1);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(find.text('content 3'), findsOneWidget);
    update(() => ids = [4]);
    await tester.pumpAndSettle();
    expect(find.text('content 4'), findsOneWidget);
    expect(find.byType(BottomNavigationBar), findsNothing);
    await tester.longPress(find.text('收藏'));
    expect(customized, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('four tabs build lazily and retain home state', (tester) async {
    var index = 0;
    var serverBuilds = 0;
    await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
      builder: (context, update) => MainTabScaffold(
        currentIndex: index,
        onChanged: (value) => update(() => index = value),
        builders: [
          () => const _Counter(),
          () {
            serverBuilds++;
            return const Text('server content');
          },
          () => const Text('playlist content'),
          () => const Text('settings content'),
        ],
      ),
    )));
    expect(serverBuilds, 0);
    for (final label in ['首页', '服务器', '播放列表', '设置']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('count: 0'));
    await tester.pump();
    await tester.tap(find.text('服务器'));
    await tester.pumpAndSettle();
    expect(find.text('server content'), findsOneWidget);
    expect(find.text('count: 1'), findsNothing);
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(find.text('count: 1'), findsOneWidget);
    await tester.tap(find.text('播放列表'));
    await tester.pumpAndSettle();
    expect(find.text('playlist content'), findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('settings content'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('system back from a secondary tab selects home', (tester) async {
    var index = 1;
    await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
      builder: (context, update) => MainTabScaffold(
        currentIndex: index,
        onChanged: (value) => update(() => index = value),
        builders: List.generate(4, (i) => () => Text('tab $i')),
      ),
    )));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(index, 0);
    expect(find.text('tab 0'), findsOneWidget);
  });
}

class _Counter extends StatefulWidget {
  const _Counter();
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int count = 0;
  @override
  Widget build(BuildContext context) => TextButton(
      onPressed: () => setState(() => count++), child: Text('count: $count'));
}
