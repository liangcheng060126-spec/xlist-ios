import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/pages/setting/cache_storage_page.dart';
void main() {
 TestWidgetsFlutterBinding.ensureInitialized();
 const channel=MethodChannel('io.xlist/cache_storage');
 final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
 testWidgets('cache dates are sorted newest first', (tester) async {
  messenger.setMockMethodCallHandler(channel,(call) async {
   if(call.method=='status') return {'custom':false,'directory':''};
   if(call.method=='list') return [
    {'name':'aaaaaaaaaaaaaaaa.jpg','date':'2026-10-01','size':1200},
    {'name':'bbbbbbbbbbbbbbbb.jpg','date':'2026-11-03','size':1500}];
   return null;
  });
  await tester.pumpWidget(const MaterialApp(home:CacheStoragePage()));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.text('2026-10-01'),100,scrollable:find.byType(Scrollable).first);
  expect(tester.getTopLeft(find.text('2026-11-03')).dy,lessThan(tester.getTopLeft(find.text('2026-10-01')).dy));
  expect(tester.takeException(),isNull);
  messenger.setMockMethodCallHandler(channel,null);
 });
 testWidgets('cancelled folder picker does not change cache location', (tester) async {
  var custom=false;final calls=<String>[];
  messenger.setMockMethodCallHandler(channel,(call) async {
   calls.add(call.method);
   if(call.method=='status') return {'custom':custom,'directory':''};
   if(call.method=='list') return [];
   if(call.method=='internal') custom=false;
   return null;
  });
  await tester.pumpWidget(const MaterialApp(home:CacheStoragePage()));
  await tester.pumpAndSettle();
  await tester.tap(find.text('自定义文件夹'));await tester.pumpAndSettle();
  expect(calls,contains('chooseCustom'));expect(custom,isFalse);
  expect(find.text('软件内部（默认）'),findsOneWidget);
  expect(tester.takeException(),isNull);
  messenger.setMockMethodCallHandler(channel,null);
 });
}
