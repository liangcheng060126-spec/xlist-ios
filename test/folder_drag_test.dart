import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/components/folder_drag_tile.dart';

void main() {
  for (final grid in [true, false]) {
    testWidgets(
        'immediate drag reorders ${grid ? 'grid' : 'list'} and keeps tap separate',
        (tester) async {
      final items = ['a', 'b', 'c'];
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: StatefulBuilder(builder: (context, update) {
        final children = items
            .map((name) => FolderDragTile(
                key: ValueKey(name),
                scope: 'root',
                name: name,
                onMove: (from, to) => update(() {
                      final old = items.indexOf(from),
                          target = items.indexOf(to);
                      items.insert(target, items.removeAt(old));
                    }),
                child: GestureDetector(
                    onTap: () => taps++,
                    child: SizedBox(
                        width: 150,
                        height: 100,
                        child: Center(child: Text(name))))))
            .toList();
        return grid
            ? GridView.count(crossAxisCount: 3, children: children)
            : ListView(children: children);
      }))));
      final from = tester.getCenter(find.text('a'));
      final to = tester.getCenter(find.text('c'));
      final gesture = await tester.startGesture(from);
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(items, ['b', 'c', 'a']);
      expect(taps, 0);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('folders from another directory are not accepted',
      (tester) async {
    var moves = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Row(children: [
      for (final name in ['a', 'b'])
        FolderDragTile(
            scope: name,
            name: name,
            onMove: (_, __) => moves++,
            child: SizedBox(width: 150, height: 150, child: Text(name))),
    ]))));
    final gesture = await tester.startGesture(tester.getCenter(find.text('a')));
    await gesture.moveTo(tester.getCenter(find.text('b')));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(moves, 0);
  });

  testWidgets(
      'holding a dragged folder near the viewport edge scrolls the directory',
      (tester) async {
    final controller = ScrollController();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(controller: controller, children: [
      for (var i = 0; i < 20; i++)
        FolderDragTile(
            scope: 'root',
            name: 'folder$i',
            onMove: (_, __) {},
            child: SizedBox(height: 100, child: Text('folder$i'))),
    ]))));
    final gesture =
        await tester.startGesture(tester.getCenter(find.text('folder0')));
    await gesture.moveTo(const Offset(200, 580));
    await tester.pump(const Duration(milliseconds: 16));
    var previous = controller.offset;
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(previous));
      expect(controller.offset - previous, lessThan(20));
      previous = controller.offset;
    }
    expect(controller.offset, greaterThan(0));
    await gesture.moveTo(const Offset(200, 300));
    await tester.pump();
    final stopped = controller.offset;
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.offset, stopped);
    await gesture.cancel();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('quick release continues from the current animation size',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 120,
                    height: 190,
                    child: FolderDragTile(
                        scope: 'root',
                        name: 'quick',
                        onMove: (_, __) {},
                        child: const Center(child: Text('quick'))))))));
    final gesture =
        await tester.startGesture(tester.getCenter(find.text('quick')));
    await gesture.moveBy(const Offset(40, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final before =
        tester.getRect(find.byKey(const ValueKey('folder-drag-feedback')));
    await gesture.cancel();
    await tester.pump();
    final after =
        tester.getRect(find.byKey(const ValueKey('folder-drag-release')));
    expect(after.size, before.size);
    expect((after.topLeft - before.topLeft).distance, lessThan(2));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('folder-drag-release')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('first drag shrinks card to an icon and release expands it again',
      (tester) async {
    var moves = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 104,
                    height: 180,
                    child: FolderDragTile(
                        scope: 'root',
                        name: 'folder',
                        onMove: (_, __) => moves++,
                        child: const Center(child: Text('folder'))))))));
    final original = tester.getRect(find.byType(FolderDragTile));
    final start = original.topLeft + const Offset(26, 50);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(10, 12));
    await tester.pump();
    final feedback =
        tester.getRect(find.byKey(const ValueKey('folder-drag-feedback')));
    expect(feedback.size, original.size);
    expect(
        (feedback.topLeft - original.topLeft - const Offset(40, 12)).distance,
        lessThan(2));
    final card = tester.widget<Material>(find.descendant(
        of: find.byKey(const ValueKey('folder-drag-feedback')),
        matching: find.byType(Material)));
    expect(card.borderRadius, BorderRadius.circular(24));
    await tester.pump(const Duration(milliseconds: 200));
    final compact =
        tester.getRect(find.byKey(const ValueKey('folder-drag-feedback')));
    expect(compact.width, lessThan(original.width));
    expect(compact.height, lessThan(original.height));
    expect(compact.width, compact.height);
    expect(
        (compact.center - start - const Offset(40, 12)).distance, lessThan(2));
    await gesture.cancel();
    await tester.pump();
    final release = find.byKey(const ValueKey('folder-drag-release'));
    expect(release, findsOneWidget);
    final releasedSize = tester.getSize(release);
    await tester.pump(const Duration(milliseconds: 110));
    expect(tester.getSize(release).height, greaterThan(releasedSize.height));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('folder-drag-feedback')), findsNothing);
    expect(release, findsNothing);
    expect(moves, 0);
    expect(tester.takeException(), isNull);
  });
}
