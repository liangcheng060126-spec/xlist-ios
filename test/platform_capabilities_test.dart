import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/common/capability_channel.dart';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await RuntimeDiagnostics.instance.clear();
  });
  test('Revision 6 registers PiP output and route diagnostics', () {
    expect(capabilityRevision, 6);
    final source = File('platform_capabilities.yaml').readAsStringSync();
    expect(source, contains('revision: 6'));
    final row = source
        .split('\n')
        .where((line) => line.contains('"id": "pictureInPicture"'))
        .map((line) => jsonDecode(line.trim().substring(2)) as Map)
        .single;
    expect(
        row['signals'],
        containsAll([
          'pip_attempt',
          'pip_started',
          'pip_failed',
          'pip_display_ready',
          'pip_health',
          'pip_recovery',
          'pip_end'
        ]));
    expect(row['implementation'], contains('isReadyForDisplay'));
    expect(row['implementation'], contains('clock anchoring'));
    for (final detail in [
      'AVPlayerLayer',
      'AList/OpenList',
      'Authorization/Referer/User-Agent',
      '420v NV12 + BT.709',
      'displayedPixelBuffer()',
      'route'
    ]) {
      expect(row['implementation'], contains(detail));
    }
    final guard = File('scripts/verify-ios-config.py').readAsStringSync();
    expect(guard, contains('revision: 6'));
    expect(guard, contains('const capabilityRevision = 6;'));
    for (final rule in [
      r"(r'\.preventsCapture\b', (13, 0))",
      r"(r'\.isOutputObscuredDueToInsufficientExternalProtection\b', (14, 5))",
      r"(r'\.displayedPixelBuffer\s*\(', (17, 4))"
    ]) {
      expect(guard, contains(rule));
    }
  });
  test('YAML and compile-time matrix exactly match all 28 capabilities', () {
    final rows = File('platform_capabilities.yaml')
        .readAsLinesSync()
        .where((line) => line.trim().startsWith('- {'))
        .map((line) => jsonDecode(line.trim().substring(2)) as Map)
        .toList();
    expect(rows.length, 28);
    expect(capabilityMatrix.length, rows.length);
    for (final row in rows) {
      final cap = PlatformCapability.values.byName(row['id'] as String);
      final entry = capabilityMatrix[cap]!;
      expect(entry.android.name, row['android'], reason: cap.name);
      expect(entry.ios.name, row['ios'], reason: cap.name);
      expect(entry.stage, row['stage']);
      expect(entry.channels, row['channels']);
      for (final key in [
        'implementation',
        'fallback',
        'validation',
        'signals'
      ]) {
        expect(row[key], isNotEmpty);
      }
    }
  });
  test('all 11 application channels have one owner and guarded constructors',
      () {
    final channels = capabilityMatrix.values.expand((e) => e.channels).toList();
    expect(channels.length, 11);
    expect(channels.toSet().length, 11);
    final found = <String>{};
    final pattern = RegExp(
        r'''(?:MethodChannel|EventChannel)\(\s*['"](io\.xlist/[^'"]+)''');
    for (final file in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final text = file.readAsStringSync();
      found.addAll(pattern.allMatches(text).map((m) => m[1]!));
      expect(
          RegExp(r'''(?<!Capability)(?:MethodChannel|EventChannel)\(\s*['"]io\.xlist/''')
              .hasMatch(text),
          isFalse,
          reason: file.path);
    }
    expect(found, channels.toSet());
  });
  test('host/profile cross product gates platform channels', () {
    for (final host in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = host;
      final names = capabilityMatrix.entries
          .where((e) => supportsPlatformChannel(e.key))
          .expand((e) => e.value.channels)
          .toSet();
      final profile = resolveCapabilityProfile(host, requestedCapabilityProfile,
          release: false);
      final expected =
          host == TargetPlatform.android && profile == CapabilityProfile.android
              ? capabilityMatrix.values.expand((e) => e.channels).toSet()
              : host == TargetPlatform.iOS && profile == CapabilityProfile.ios
                  ? {
                      'io.xlist/video_thumbnail',
                      'io.xlist/picture_in_picture',
                      'io.xlist/local_files'
                    }
                  : <String>{};
      expect(names, expected, reason: '$host / $profile');
      if (host != TargetPlatform.android ||
          profile != CapabilityProfile.android) {
        expect(supportsAndroidChannel(PlatformCapability.proxy), isFalse);
        expect(
            supportsAndroidChannel(PlatformCapability.cacheStorage), isFalse);
      }
    }
  });
  test('release always uses host and never accepts a simulated override', () {
    expect(
        resolveCapabilityProfile(TargetPlatform.android, 'ios', release: true),
        CapabilityProfile.android);
    expect(
        resolveCapabilityProfile(TargetPlatform.iOS, 'android', release: true),
        CapabilityProfile.ios);
    expect(
        resolveCapabilityProfile(TargetPlatform.android, 'ios', release: false),
        CapabilityProfile.ios);
    expect(resolveCapabilityProfile(TargetPlatform.iOS, 'auto', release: false),
        CapabilityProfile.ios);
  });
  test(
      'iOS permits exactly three native MethodChannels; simulated profile permits none',
      () async {
    debugDefaultTargetPlatformOverride = requestedCapabilityProfile == 'ios'
        ? TargetPlatform.android
        : TargetPlatform.iOS;
    expect(
        capabilityProfile,
        requestedCapabilityProfile == 'android'
            ? CapabilityProfile.android
            : CapabilityProfile.ios);
    if (requestedCapabilityProfile == 'ios') {
      expect(hostPlatform, TargetPlatform.android);
      expect(simulated, isTrue);
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    final called = <String>{};
    final channels = capabilityMatrix.values.expand((e) => e.channels);
    for (final name in channels) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (_) async {
        calls++;
        called.add(name);
        return null;
      });
      expect(await CapabilityMethodChannel(name).invokeMethod('probe'), isNull);
      expect(
          await CapabilityMethodChannel(name).invokeMapMethod('probe'), isNull);
      expect(await CapabilityMethodChannel(name).invokeListMethod('probe'),
          isNull);
      expect(
          await CapabilityEventChannel(name).receiveBroadcastStream().toList(),
          isEmpty);
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    expect(calls, simulated ? 0 : 9);
    expect(
        called,
        simulated
            ? <String>{}
            : {
                'io.xlist/video_thumbnail',
                'io.xlist/picture_in_picture',
                'io.xlist/local_files'
              });
    expect(supportsAndroidChannel(PlatformCapability.proxy), isFalse);
    expect(supportsCapability(PlatformCapability.discMedia),
        capabilityProfile == CapabilityProfile.android);
    expect(supportsCapability(PlatformCapability.videoPlayback), isTrue);
  });
}
