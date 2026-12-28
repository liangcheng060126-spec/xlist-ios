import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('iOS 12 API gate requires the matching lexical availability scope',
      () async {
    final result = await Process.run('python', [
      '-c',
      r'''
import importlib.util
spec = importlib.util.spec_from_file_location('check', 'scripts/verify-ios-config.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
safe = 'if #available(iOS 13.0, *) { return response.value(forHTTPHeaderField: name) }'
m.check_ios12_apis(safe, 'safe.swift')
for bad in [
    'return response.value(forHTTPHeaderField: name)',
    safe + '\nresponse.value(forHTTPHeaderField: name)',
    'if #available(iOS 13.0, *) {} else { response.value(forHTTPHeaderField: name) }',
    'if #available(iOS 13.0, *) { AVURLAssetHTTPUserAgentKey }',
    'UIApplication.shared.connectedScenes',
]:
    try: m.check_ios12_apis(bad, 'bad.swift')
    except ValueError: pass
    else: raise SystemExit('unguarded API was accepted: ' + bad)
print('PASS')
'''
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
    expect(result.stdout, contains('PASS'));
  });
  for (final entry in <String, String>{
    'codemagic.yaml':
        "lambda s: s.replace('cocoapods: 1.17.0', 'cocoapods: default')",
    'docs/android-ios-adaptation.md':
        "lambda s: s.replace('**1.17.0**', '**1.16.2**')",
    'ios/Podfile.lock':
        "lambda s: s.replace('COCOAPODS: 1.17.0', 'COCOAPODS: 1.16.2')",
    '.github/workflows/ios.yml':
        "lambda s: s.replace('cocoapods -v 1.17.0', 'cocoapods -v 1.16.2')",
  }.entries) {
    test('static gate rejects CocoaPods drift in ${entry.key}', () async {
      final result = await Process.run('python', [
        '-c',
        '''
import importlib.util
spec = importlib.util.spec_from_file_location('check', 'scripts/verify-ios-config.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
original = m.read
mutate = ${entry.value}
m.read = lambda name: mutate(original(name)) if name == '${entry.key}' else original(name)
try:
    m.check()
except ValueError:
    print('rejected')
else:
    raise SystemExit('version drift was accepted')
'''
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
      expect(result.stdout, contains('rejected'));
    });
  }
  for (final version in ['1.16.2', '1.17.0']) {
    test('deployment gate checks exact pod version $version before install',
        () async {
      final directory = await Directory.systemTemp.createTemp('pods-version-');
      try {
        await Directory('${directory.path}/scripts').create();
        await Directory('${directory.path}/ios').create();
        await Directory('${directory.path}/bin').create();
        await File('scripts/verify-ios-pods.sh')
            .copy('${directory.path}/scripts/verify-ios-pods.sh');
        await File('ios/Podfile.lock')
            .copy('${directory.path}/ios/Podfile.lock');
        await File('${directory.path}/bin/pod')
            .writeAsString('''#!/usr/bin/env bash
if [[ "\${1:-}" == --version ]]; then echo '$version'; exit 0; fi
echo installed > ../install-called
exit 19
''');
        final bash = Platform.isWindows
            ? 'C:/Program Files/Git/bin/bash.exe'
            : '/bin/bash';
        final result = await Process.run(
            bash,
            [
              '-c',
              r'chmod +x bin/pod && export PATH="$PWD/bin:$PATH" && bash scripts/verify-ios-pods.sh'
            ],
            workingDirectory: directory.path);
        expect(await File('${directory.path}/install-called').exists(),
            version == '1.17.0');
        expect(result.exitCode, version == '1.17.0' ? 19 : 1,
            reason: '${result.stdout} ${result.stderr}');
        if (version != '1.17.0')
          expect(result.stderr, contains('CocoaPods version mismatch'));
      } finally {
        await directory.delete(recursive: true);
      }
    });
  }
  test('run and install-root use the same local-list/model device guard',
      () async {
    final source = await File('scripts/dev.ps1').readAsString();
    expect(RegExp(r'Assert-UnguardedDevice -Adb').allMatches(source),
        hasLength(2));
    expect(RegExp(r"'[A-Z0-9]{14}'").hasMatch(source), isFalse);
    if (!Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('device-guard-');
    try {
      final script = File('${dir.path}/test-guard.ps1');
      await script.writeAsString(r'''
param([string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$source = Get-Content -Raw -LiteralPath (Join-Path $SourceRoot 'scripts/dev.ps1')
$guard = [regex]::Match($source, '(?s)function Assert-UnguardedDevice.*?\n}\n').Value
if (!$guard) { throw 'Missing shared guard' }
$guardPath = Join-Path $PSScriptRoot 'guard.ps1'
[IO.File]::WriteAllText($guardPath, $guard)
. $guardPath
$global:LASTEXITCODE = 0
$script:stubModel = 'GenericModel'
function Stub-Adb { $script:stubModel }
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'guarded-devices.local.txt'), 'LOCAL-TEST-DEVICE')
$blocked = $false
try { Assert-UnguardedDevice -Adb Stub-Adb -Serial 'LOCAL-TEST-DEVICE' } catch { $blocked = $true }
if (!$blocked) { throw 'Local list guard did not block' }
$script:stubModel = 'V2547DA'
$blocked = $false
try { Assert-UnguardedDevice -Adb Stub-Adb -Serial 'OTHER-TEST-DEVICE' } catch { $blocked = $true }
if (!$blocked) { throw 'Model guard did not block' }
$script:stubModel = 'GenericModel'
Assert-UnguardedDevice -Adb Stub-Adb -Serial 'OTHER-TEST-DEVICE'
Write-Output 'PASS'
''');
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script.path,
        Directory.current.path
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
      expect(result.stdout, contains('PASS'));
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
