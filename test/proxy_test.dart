import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/models/vmess_node.dart';
import 'package:xlist/services/proxy_service.dart';
import 'package:xlist/pages/setting/proxy_page.dart';
import 'package:xlist/pages/setting/vmess_node_editor.dart';

const uuid = 'd953b7fd-9fc3-4e19-8a27-00c577a7ef10';
Map<String, dynamic> share(
        {String host = 'node.example', String name = '测试节点'}) =>
    {
      'v': '2',
      'ps': name,
      'add': host,
      'port': '443',
      'id': uuid,
      'aid': '0',
      'net': 'ws',
      'type': 'none',
      'host': 'edge.example',
      'path': '/vmess',
      'tls': 'tls',
      'sni': 'edge.example',
      'alpn': 'h2,http/1.1',
    };
String link(Map<String, dynamic> row) =>
    'vmess://${base64Url.encode(utf8.encode(jsonEncode(row))).replaceAll('=', '')}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var saved = '{"nodes":[],"selectedId":""}';
  Map<String, dynamic> runtime = {'stage': 'idle', 'error': ''};
  final starts = <Map<String, dynamic>>[];
  var allow = true, failSave = false;
  setUp(() {
    saved = '{"nodes":[],"selectedId":""}';
    runtime = {'stage': 'idle', 'error': ''};
    starts.clear();
    allow = true;
    failSave = false;
    messenger.setMockMethodCallHandler(
        MethodChannel(ProxyService.events.name), (_) async => null);
    messenger.setMockMethodCallHandler(ProxyService.channel, (call) async {
      switch (call.method) {
        case 'load':
          return saved;
        case 'state':
          return runtime;
        case 'save':
          if (failSave) throw PlatformException(code: 'STORE');
          saved = call.arguments['value'] as String;
          return null;
        case 'start':
          if (!allow) return false;
          final node = jsonDecode(call.arguments['node'] as String)
              as Map<String, dynamic>;
          starts.add(node);
          runtime = {'stage': 'running', 'nodeId': node['id'], 'error': ''};
          return true;
        case 'stop':
          runtime = {'stage': 'idle', 'error': ''};
          return null;
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
  });
  tearDown(() {
    Get.reset();
    messenger.setMockMethodCallHandler(ProxyService.channel, null);
    messenger.setMockMethodCallHandler(
        MethodChannel(ProxyService.events.name), null);
  });
  Future<ProxyService> service() async =>
      Get.put<ProxyService>(await ProxyService().init());

  test(
      'VMess v2 import preserves transport, TLS, UUID and natural IPv6 endpoint',
      () {
    final node = VmessNode.import(link(share())).single;
    expect(node.name, '测试节点');
    expect(node.uuid, uuid);
    expect(node.port, 443);
    expect(node.transport, 'ws');
    expect(node.tls, true);
    expect(node.host, 'edge.example');
    expect(node.path, '/vmess');
    expect(node.sni, 'edge.example');
    expect(node.alpn, 'h2,http/1.1');
    final ipv6 = VmessNode.import(link(share(host: '[2001:db8::1]'))).single;
    expect(ipv6.address, '2001:db8::1');
    expect(ipv6.endpoint, '[2001:db8::1]:443');
    expect(VmessNode.fromJson(node.toJson()).fingerprint, node.fingerprint);
  });
  test(
      'multiple lines, base64 lists, share JSON and normalized JSON import consistently',
      () {
    final links = '${link(share())}\n${link(share(host: 'other.example'))}';
    expect(VmessNode.import(links).length, 2);
    expect(VmessNode.import(base64.encode(utf8.encode(links))).length, 2);
    final node = VmessNode.import(jsonEncode(share())).single;
    expect(node.uuid, uuid);
    expect(
        VmessNode.import(jsonEncode({
          'nodes': [node.toJson()]
        })).single.fingerprint,
        node.fingerprint);
  });
  for (final entry in {
    'legacy alterId': {'aid': 64},
    'invalid port': {'port': 70000},
    'invalid UUID': {'id': 'bad'},
    'unsupported transport': {'net': 'kcp'},
    'invalid address': {'add': 'https://node.example/path'},
    'invalid DNS': {'dns': '999.999.999.999'},
    'disabled TLS validation': {'allowInsecure': true},
  }.entries) {
    test('reject ${entry.key} before saving or connecting', () {
      expect(() => VmessNode.import(link({...share(), ...entry.value})),
          throwsFormatException);
    });
  }
  test('oversized and non-VMess imports fail with bounded input', () {
    expect(
        () => VmessNode.import('x' * (256 * 1024 + 1)), throwsFormatException);
    expect(() => VmessNode.import(base64.encode(utf8.encode('vless://bad'))),
        throwsFormatException);
    expect(() => VmessNode.import('vmess://bad%%'), throwsFormatException);
  });
  test(
      'node storage deduplicates credentials and regenerates colliding local IDs',
      () async {
    final proxy = await service();
    final first = VmessNode.import(link(share())).single;
    expect(await proxy.add([first, first]), 1);
    final next =
        VmessNode.fromJson({...first.toJson(), 'address': 'second.example'});
    expect(await proxy.add([next]), 1);
    expect(proxy.nodes.map((n) => n.id).toSet().length, 2);
    expect(proxy.selectedId.value, first.id);
    final previous = proxy.nodes.map((n) => n.fingerprint).toList();
    await proxy.reload();
    expect(proxy.nodes.map((n) => n.fingerprint), previous);
  });
  test('permission rejection cannot report a running proxy', () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(link(share())));
    allow = false;
    await expectLater(proxy.toggle(true), throwsFormatException);
    expect(proxy.enabled, false);
    expect(proxy.busy.value, false);
    expect(starts, isEmpty);
  });
  test('switching a live node applies it and stop restores actual idle state',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share())}\n${link(share(host: 'second.example'))}'));
    await proxy.toggle(true);
    expect(proxy.enabled, true);
    await proxy.select(proxy.nodes.last.id);
    expect(starts.map((n) => n['address']), ['node.example', 'second.example']);
    await expectLater(
        proxy.remove(proxy.selectedId.value), throwsFormatException);
    await proxy.toggle(false);
    expect(proxy.enabled, false);
    await proxy.remove(proxy.selectedId.value);
    expect(proxy.nodes.length, 1);
  });
  test(
      'cancelled live node change rolls back selection, failed save leaves data intact',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share())}\n${link(share(host: 'second.example'))}'));
    await proxy.toggle(true);
    final first = proxy.selectedId.value;
    allow = false;
    await expectLater(proxy.select(proxy.nodes.last.id), throwsFormatException);
    expect(proxy.selectedId.value, first);
    expect((jsonDecode(saved) as Map)['selectedId'], first);
    failSave = true;
    await expectLater(
        proxy.add(VmessNode.import(link(share(host: 'third.example')))),
        throwsA(isA<PlatformException>()));
    expect(proxy.nodes.length, 2);
    expect(proxy.busy.value, false);
  });
  test('editing keeps identity, selection and order and survives reload',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share())}\n${link(share(host: 'second.example'))}'));
    final original = proxy.nodes.first;
    final edit = VmessNode.fromJson({
      ...original.toJson(),
      'id': 'different-local-id',
      'name': '新名称',
      'address': 'edited.example',
      'port': 8080,
      'transport': 'grpc',
      'path': 'my-service',
      'dns': '2001:4860:4860::8888',
    });
    await proxy.updateNode(original.id, edit);
    await proxy.reload();
    expect(proxy.nodes.length, 2);
    expect(proxy.nodes.first.id, original.id);
    expect(proxy.selectedId.value, original.id);
    expect(proxy.selected!.name, '新名称');
    expect(proxy.selected!.address, 'edited.example');
    expect(proxy.selected!.port, 8080);
    expect(proxy.selected!.transport, 'grpc');
    expect(proxy.selected!.path, 'my-service');
    expect(proxy.selected!.dns, '2001:4860:4860::8888');
    expect(starts, isEmpty);
  });

  test('live edit reconnects only when active connection parameters change',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share())}\n${link(share(host: 'second.example'))}'));
    await proxy.toggle(true);
    final first = proxy.nodes.first;
    await proxy.updateNode(
        first.id, VmessNode.fromJson({...first.toJson(), 'name': '只改名称'}));
    expect(starts.length, 1);
    final other = proxy.nodes.last;
    await proxy.updateNode(
        other.id, VmessNode.fromJson({...other.toJson(), 'port': 8443}));
    expect(starts.length, 1);
    await proxy.updateNode(first.id,
        VmessNode.fromJson({...proxy.selected!.toJson(), 'port': 8080}));
    expect(starts.length, 2);
    expect(starts.last['port'], 8080);
    expect(starts.last['id'], first.id);
    expect(proxy.enabled, true);
  });

  test(
      'edit validation, duplicate and missing node leave persisted data intact',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share())}\n${link(share(host: 'second.example'))}'));
    final before = saved;
    await expectLater(proxy.updateNode(proxy.nodes.first.id, proxy.nodes.last),
        throwsFormatException);
    await expectLater(
        proxy.updateNode('missing', proxy.nodes.first), throwsFormatException);
    const invalid =
        VmessNode(id: 'x', name: 'x', address: '', port: 0, uuid: uuid);
    await expectLater(
        proxy.updateNode(proxy.nodes.first.id, invalid), throwsFormatException);
    expect(saved, before);
    expect(proxy.busy.value, false);
  });

  test(
      'failed edit save and cancelled reconnect preserve original configuration',
      () async {
    final proxy = await service();
    await proxy.add(VmessNode.import(link(share())));
    await proxy.toggle(true);
    final before = saved;
    final first = proxy.selected!;
    final edit = VmessNode.fromJson({...first.toJson(), 'port': 8080});
    failSave = true;
    await expectLater(
        proxy.updateNode(first.id, edit), throwsA(isA<PlatformException>()));
    expect(saved, before);
    expect(proxy.selected!.port, 443);
    expect(starts.length, 1);
    failSave = false;
    allow = false;
    await expectLater(proxy.updateNode(first.id, edit), throwsFormatException);
    expect(saved, before);
    expect(proxy.selected!.port, 443);
    expect(proxy.busy.value, false);
  });

  testWidgets(
      'settings edit pre-fills fields, cancels without changes and saves',
      (tester) async {
    final proxy = await service();
    await proxy.add(VmessNode.import(link(share())));
    final original = proxy.selected!;
    await tester.pumpWidget(const MaterialApp(home: ProxySettingsPage()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('编辑节点'));
    await tester.tap(find.byTooltip('编辑节点'));
    await tester.pumpAndSettle();
    expect(find.byType(VmessNodeEditor), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('node-address')))
            .controller!.text,
        original.address);
    await tester.enterText(find.byKey(const ValueKey('node-name')), '未保存');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(proxy.selected!.name, original.name);
    await tester.ensureVisible(find.byTooltip('编辑节点'));
    await tester.tap(find.byTooltip('编辑节点'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('node-name')), '编辑后的节点');
    await tester.enterText(find.byKey(const ValueKey('node-port')), '8080');
    final editorScroll = find
        .descendant(
            of: find.descendant(
                of: find.byType(VmessNodeEditor),
                matching: find.byType(ListView)),
            matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(find.byKey(const ValueKey('node-dns')), 400,
        scrollable: editorScroll);
    await tester.enterText(find.byKey(const ValueKey('node-dns')), '8.8.8.8');
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('node-port')), -400,
        scrollable: editorScroll);
    expect(
        tester
            .state<FormFieldState>(find.byKey(const ValueKey('node-port')))
            .value,
        '8080');
    await tester.tap(find.text('保存').first);
    await tester.pumpAndSettle();
    expect(find.byType(VmessNodeEditor), findsNothing);
    expect(proxy.selected!.name, '编辑后的节点');
    expect(proxy.selected!.port, 8080);
    expect(proxy.selected!.dns, '8.8.8.8');
    expect(proxy.selected!.id, original.id);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'editor rejects invalid input and retains draft on storage failure',
      (tester) async {
    final proxy = await service();
    await proxy.add(VmessNode.import(link(share())));
    final before = saved;
    await tester.pumpWidget(MaterialApp(
        home: VmessNodeEditor(
            node: proxy.selected!,
            onSave: (node) => proxy.updateNode(proxy.selectedId.value, node))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('node-port')), '99999');
    await tester.tap(find.text('保存').first);
    await tester.pumpAndSettle();
    expect(find.text('端口需为 1～65535'), findsOneWidget);
    expect(saved, before);
    await tester.enterText(find.byKey(const ValueKey('node-port')), '8080');
    failSave = true;
    await tester.tap(find.text('保存').first);
    await tester.pumpAndSettle();
    expect(find.byType(VmessNodeEditor), findsOneWidget);
    expect(saved, before);
    expect(
        tester
                .widget<TextFormField>(find.byKey(const ValueKey('node-port')))
                .controller
                ?.text ??
            tester
                .state<FormFieldState>(find.byKey(const ValueKey('node-port')))
                .value,
        '8080');
    expect(find.text('保存'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings chooses nodes, connects, shows rates and disconnects',
      (tester) async {
    final proxy = await service();
    await proxy.add(VmessNode.import(
        '${link(share(name: '节点 A'))}\n${link(share(host: 'second.example', name: '节点 B'))}'));
    await tester.pumpWidget(const MaterialApp(home: ProxySettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('仅代理 Xlist'), findsOneWidget);
    await tester.ensureVisible(find.text('节点 B'));
    await tester.tap(find.text('节点 B'));
    await tester.pumpAndSettle();
    expect(proxy.selected!.name, '节点 B');
    await tester.scrollUntilVisible(find.byType(Switch), -400);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('运行中'), findsOneWidget);
    expect(starts.last['address'], 'second.example');
    runtime = {
      ...runtime,
      'downloadRate': 2048,
      'uploadRate': 512,
      'downloaded': 4096,
      'uploaded': 1024
    };
    await proxy.refreshState();
    await tester.pump();
    expect(find.textContaining('2.0 KB/s'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('已关闭'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'node import previews before saving and disposes the editor safely',
      (tester) async {
    final proxy = await service();
    await tester.pumpWidget(const MaterialApp(home: ProxySettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加节点'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), link(share()));
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('导入 1 个节点？'), findsOneWidget);
    expect(proxy.nodes, isEmpty);
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    expect(proxy.nodes.length, 1);
    expect(proxy.enabled, false);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
