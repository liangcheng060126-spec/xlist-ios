import 'package:flutter/foundation.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/pages/setting/download/controller.dart';
import 'package:xlist/pages/setting/download/view.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/global.dart';
import 'package:xlist/main.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/services/database_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sqflite/sqflite.dart' as sql;
import 'package:xlist/services/download_service.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/services/runtime_self_check.dart';

class _Sql extends Fake implements sql.Database {
  final queries = <String>[];
  @override
  Future<List<Map<String, Object?>>> rawQuery(String query,
      [List<Object?>? arguments]) async {
    queries.add(query);
    if (query == 'SELECT 1')
      return [
        {'1': 1}
      ];
    if (query == 'SELECT url FROM server')
      return [
        {'url': 'https://alice:secret@10.3.4.5:5244/private?token=hidden'}
      ];
    throw StateError('Unexpected query');
  }
}

class _Db extends Fake implements XlistDatabase {
  @override
  final sql.Database database = _Sql();
}

class _Database extends DatabaseService {
  final _db = _Db();
  @override
  XlistDatabase get database => _db;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() async {
    Get.reset();
    await RuntimeDiagnostics.instance.clear();
  });
  test(
      'three iOS adapter probes invoke supported only, without starting media or choosing directories',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final dir = await Directory.systemTemp.createTemp('adapter-probes-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    final channels = [
      for (final name in [
        'video_thumbnail',
        'picture_in_picture',
        'local_files'
      ])
        MethodChannel('io.xlist/$name')
    ];
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(pathChannel, (_) async => dir.path);
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add('${channel.name}:${call.method}');
        return true;
      });
    }
    final diagnostics = RuntimeDiagnostics();
    try {
      final check =
          RuntimeSelfCheck(diagnostics: diagnostics, foreground: () => true);
      final results = await check.run();
      for (final id in [
        ProbeId.thumbnail_adapter,
        ProbeId.pip_support,
        ProbeId.local_files_adapter
      ]) {
        expect(results.singleWhere((row) => row.id == id).status,
            ProbeStatus.passed);
      }
      expect(calls.toSet(),
          {for (final channel in channels) '${channel.name}:supported'});
      expect(calls, hasLength(3));
    } finally {
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      messenger.setMockMethodCallHandler(pathChannel, null);
      debugDefaultTargetPlatformOverride = null;
      await diagnostics.clear();
      await dir.delete(recursive: true);
    }
  });
  test('real local probes use read-only SQL and clean random storage files',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-probe-test-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
        pathChannel, (_) async => directory.path);
    PackageInfo.setMockInitialValues(
        appName: 'Xlist',
        packageName: 'io.xlist',
        version: '1.11.9',
        buildNumber: '43',
        buildSignature: '');
    final database = _Database();
    Get.put<DatabaseService>(database);
    final diagnostics = RuntimeDiagnostics();
    try {
      await diagnostics.init(directory);
      final check =
          RuntimeSelfCheck(diagnostics: diagnostics, foreground: () => true);
      final results = await check.run();
      expect(results.length, ProbeId.values.length);
      for (final id in [
        ProbeId.storage_support,
        ProbeId.storage_documents,
        ProbeId.storage_temporary,
        ProbeId.database_ready,
        ProbeId.servers_summary,
        ProbeId.capabilities_snapshot
      ]) {
        expect(
            results.singleWhere((p) => p.id == id).status, ProbeStatus.passed,
            reason: id.name);
      }
      final queries = (database.database.database as _Sql).queries;
      expect(queries, unorderedEquals(['SELECT 1', 'SELECT url FROM server']));
      expect(directory.listSync().where((e) => e.path.contains('.selfcheck-')),
          isEmpty);
      final data = results
          .singleWhere((p) => p.id == ProbeId.capabilities_snapshot)
          .data['capabilities'] as Map;
      expect(data.length, 28);
      final server = results
          .singleWhere((p) => p.id == ProbeId.servers_summary)
          .data
          .toString();
      for (final secret in [
        'alice',
        'secret',
        '10.3.4.5',
        'private?token',
        'hidden'
      ]) {
        expect(server, isNot(contains(secret)));
      }
    } finally {
      await diagnostics.clear();
      messenger.setMockMethodCallHandler(pathChannel, null);
      await directory.delete(recursive: true);
    }
  });
  testWidgets('startup fallback builds without registered app services',
      (tester) async {
    await tester.pumpWidget(
        const StartupFailureApp(failure: FailureKind.platform_exception));
    expect(find.text('Xlist 启动诊断'), findsOneWidget);
    expect(find.text('复制启动失败摘要'), findsOneWidget);
    expect(find.byType(GetMaterialApp), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('automatic check runs once after first frame plus two seconds',
      (tester) async {
    var calls = 0;
    final check = RuntimeSelfCheck(
        diagnostics: RuntimeDiagnostics(),
        foreground: () => true,
        probes: {
          ProbeId.database_ready: () async {
            calls++;
            return ProbeResult(ProbeId.database_ready, ProbeStatus.passed);
          }
        });
    check.scheduleAfterFirstFrame();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1900));
    expect(calls, 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, 1);
    check.scheduleAfterFirstFrame();
    await tester.pump(const Duration(seconds: 3));
    expect(calls, 1);
    await check.clear();
  });
  test('successful, failed and timed-out probes retain standardized status',
      () async {
    final diagnostics = RuntimeDiagnostics();
    final check = RuntimeSelfCheck(
        diagnostics: diagnostics,
        foreground: () => true,
        probeTimeout: const Duration(milliseconds: 20),
        probes: {
          ProbeId.database_ready: () async =>
              ProbeResult(ProbeId.database_ready, ProbeStatus.passed),
          ProbeId.device_info_ready: () async =>
              throw MissingPluginException('private filename'),
          ProbeId.storage_temporary: () => Completer<ProbeResult>().future,
        });
    final results = await check.run();
    expect(results[0].status, ProbeStatus.passed);
    expect(results[1].data['failure'], 'missing_plugin');
    expect(results[2].data['failure'], 'timeout');
    expect(check.checkedAt, isNotNull);
    await diagnostics.clear();
  });
  test('automatic and manual callers share one in-flight future', () async {
    final completer = Completer<ProbeResult>();
    var calls = 0;
    final check = RuntimeSelfCheck(
        diagnostics: RuntimeDiagnostics(),
        foreground: () => true,
        probes: {
          ProbeId.database_ready: () {
            calls++;
            return completer.future;
          }
        });
    final first = check.run(), second = check.run();
    expect(identical(first, second), isTrue);
    completer.complete(ProbeResult(ProbeId.database_ready, ProbeStatus.passed));
    await first;
    expect(calls, 1);
  });
  test('background checks run no probes and do not publish stale results',
      () async {
    var calls = 0;
    final check = RuntimeSelfCheck(foreground: () => false, probes: {
      ProbeId.database_ready: () async {
        calls++;
        return ProbeResult(ProbeId.database_ready, ProbeStatus.passed);
      }
    });
    expect(await check.run(), isEmpty);
    expect(calls, 0);
    expect(check.checkedAt, isNull);
  });
  test('clearing during an in-flight check cannot resurrect results', () async {
    final completer = Completer<ProbeResult>();
    final check = RuntimeSelfCheck(
        foreground: () => true,
        probes: {ProbeId.database_ready: () => completer.future});
    final running = check.run();
    final clearing = check.clear();
    completer.complete(ProbeResult(ProbeId.database_ready, ProbeStatus.passed));
    await clearing;
    expect(await running, isEmpty);
    expect(check.lastResults, isEmpty);
    expect(check.checkedAt, isNull);
  });
  test('download plugin failure preserves service and does not block startup',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('vn.hunghd/downloader');
    messenger.setMockMethodCallHandler(
        channel,
        (_) async =>
            throw PlatformException(code: 'private', message: 'secret'));
    try {
      await Global.initializeDownloads().timeout(const Duration(seconds: 4));
      final service = DownloadService.to;
      expect(service.available, isFalse);
      expect(service.initializationState, InitializationState.failed);
      expect(service.pluginState, InitializationState.failed);
      expect(service.failure, FailureKind.platform_exception);
      expect(IsolateNameServer.lookupPortByName(port), isNull);
      expect(await service.init(), same(service));
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
  final servers = <String, String>{
    'http://10.2.3.4:5244/path?token=private': 'private',
    'https://user:password@172.20.0.1/base': 'private',
    'https://192.168.1.1': 'private',
    'http://127.0.0.1': 'loopback',
    'http://localhost': 'loopback',
    'https://169.254.1.1': 'linkLocal',
    'http://8.8.8.8': 'public',
    'http://[::1]': 'loopback',
    'http://[fe80::1234]': 'linkLocal',
    'http://[fd00::1234]': 'private',
    'http://[::ffff:192.168.1.1]': 'private',
    'https://server.example/path': 'hostname',
    'file:///private/folder': 'invalid',
    'broken': 'invalid',
  };
  for (final entry in servers.entries) {
    test(
        'server classification ${entry.value} case ${servers.keys.toList().indexOf(entry.key)}',
        () {
      final result = RuntimeSelfCheck.classifyServer(entry.key);
      expect(result['address'], entry.value);
      expect(result.keys,
          unorderedEquals(['scheme', 'port', 'address', 'hasBasePath']));
      expect(result.values, isNot(contains(entry.key)));
    });
  }
  test('server summaries group categories and bound cardinality', () {
    final grouped = RuntimeSelfCheck.summarizeServers(
        ['https://a.example/base', 'https://b.example/base']);
    expect(grouped.single['count'], 2);
    expect(grouped.single['hasBasePath'], isTrue);
    expect(
        RuntimeSelfCheck.summarizeServers(
            List.generate(100, (i) => 'http://a.example:${1000 + i}')).length,
        lessThanOrEqualTo(32));
  });
  for (final fail in [false, true]) {
    test(
        'persistence ${fail ? 'failure' : 'timeout'} is bounded and reported honestly',
        () async {
      final dir = await Directory.systemTemp.createTemp('storage-budget-');
      final gate = Completer<void>();
      var block = false;
      final diagnostics = RuntimeDiagnostics(write: (file, content) async {
        if (block) {
          if (fail) throw FileSystemException('private path');
          await gate.future;
        }
        await file.writeAsString(content, flush: true);
      });
      try {
        await diagnostics.init(dir);
        block = true;
        final check = RuntimeSelfCheck(
            diagnostics: diagnostics,
            foreground: () => true,
            totalBudget: const Duration(milliseconds: 35),
            probes: {
              ProbeId.diagnostics_storage: () async =>
                  diagnostics.storageProbe(),
            });
        final first = check.run();
        expect(identical(first, check.run()), isTrue);
        final result = (await first.timeout(const Duration(seconds: 1))).single;
        expect(result.status, fail ? ProbeStatus.failed : ProbeStatus.degraded);
        expect(result.data['persistence'], fail ? 'failed' : 'timeout');
        expect(check.checkedAt, isNotNull);
        final next = check.run();
        expect(identical(first, next), isFalse);
        await next.timeout(const Duration(seconds: 1));
      } finally {
        if (!gate.isCompleted) gate.complete();
        await diagnostics.clear();
        await dir.delete(recursive: true);
      }
    });
  }

  testWidgets(
      'download page renders unavailable after native initialization failure without Obx exception',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('vn.hunghd/downloader');
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'test'));
    try {
      await tester.runAsync(() => Global.initializeDownloads());
      expect(DownloadService.to.available, isFalse);
      Get.put(DeviceInfoService());
      Get.put(DownloadController());
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (_, __) => const GetMaterialApp(home: DownloadPage())));
      await tester.pump();
      expect(find.text('下载服务暂不可用，请前往设置中的诊断日志运行自检。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}
