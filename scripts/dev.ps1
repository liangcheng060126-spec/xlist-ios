param(
    [ValidateSet('doctor', 'deps', 'test', 'verify-ios', 'verify-playback', 'analyze', 'devices', 'run', 'apk', 'install-root', 'logs')]
    [string]$Action = 'doctor',
    [string]$Device,
    [string]$NodePath = 'node.exe',
    [string]$ApkPath,
    [ValidateSet('arm64', 'universal')]
    [string]$ApkArchitecture = 'arm64',
    [ValidateSet('auto', 'android', 'ios')]
    [string]$CapabilityProfile = 'auto'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$flutterSdk = Join-Path (Split-Path $projectRoot -Parent) 'tools\flutter'
$flutter = Join-Path $flutterSdk 'bin\flutter.bat'
if (!(Test-Path -LiteralPath $flutter)) {
    throw "Flutter SDK not found: $flutterSdk"
}
$env:Path = "$flutterSdk\bin;$env:Path"
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
if (!$env:ANDROID_HOME) {
    $env:ANDROID_HOME = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
}
function Assert-UnguardedDevice {
    param([string]$Adb, [string]$Serial)
    $guardFile = Join-Path $PSScriptRoot 'guarded-devices.local.txt'
    $guardedSerials = @()
    if (Test-Path -LiteralPath $guardFile) { $guardedSerials = [IO.File]::ReadAllLines($guardFile) }
    if ($guardedSerials -contains $Serial) { throw 'Use adb_usb_guard safe_install.py on this protected phone.' }
    $model = & $Adb -s $Serial shell getprop ro.product.model
    if ($LASTEXITCODE -ne 0 -or !$model) { throw 'Cannot identify selected phone safely.' }
    if ("$model".Trim() -eq 'V2547DA') { throw 'Use adb_usb_guard safe_install.py on this protected phone.' }
}
Push-Location $projectRoot
try {
    switch ($Action) {
        doctor  { & $flutter doctor -v }
        deps    { & $flutter pub get --enforce-lockfile }
        test    { & $flutter test --no-pub }
        'verify-ios' {
            $versionJson = & $flutter --version --machine
            if ($LASTEXITCODE -ne 0) { throw 'Flutter version check failed' }
            $versions = ($versionJson -join "`n") | ConvertFrom-Json
            if ($versions.frameworkVersion -ne '3.24.5' -or $versions.dartSdkVersion -notlike '3.5.4*') {
                throw 'Expected local Flutter 3.24.5 / Dart 3.5.4'
            }
            Write-Output 'Flutter 3.24.5 / Dart 3.5.4 verified'
            & $flutter pub get --enforce-lockfile
            if ($LASTEXITCODE -ne 0) { throw 'Locked package installation failed' }
            & python (Join-Path $PSScriptRoot 'verify-ios-config.py')
            if ($LASTEXITCODE -ne 0) { throw 'iOS configuration verification failed' }
            # Existing repository warnings/info remain visible; errors fail the gate.
            & $flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings
            if ($LASTEXITCODE -ne 0) { throw 'Flutter analyzer errors' }
            & $flutter test --no-pub
            if ($LASTEXITCODE -ne 0) { throw 'iOS and Android regression tests failed' }
            & $flutter test --no-pub --dart-define=CAPABILITY_PROFILE=ios test/platform_capabilities_test.dart
            if ($LASTEXITCODE -ne 0) { throw 'Simulated iOS channel isolation failed' }
            Write-Output 'LOCAL PASS / 本机已通过: locked dependencies, matrix/config checks, analyzer (0 errors), full regressions and simulated iOS guards.'
            Write-Output 'CLOUD PENDING / 待云端验证: deployment CocoaPods, device arm64 framework, unsigned iOS application and IPA.'
            Write-Output 'DEVICE PENDING / 待真机验收: iPhone/iPad playback, background audio, downloads, Photos, share sheet and safe report.'
        }
        'verify-playback' {
            $node = (Get-Command $NodePath -CommandType Application -ErrorAction Stop).Source
            & $flutter test --no-pub --reporter expanded --timeout 35s `
                test/foreground_video_player_test.dart test/playback_crash_regression_test.dart `
                test/local_shared_player_test.dart test/player_notification_lifecycle_test.dart `
                test/disc_playback_test.dart test/lan_share_test.dart test/detail_lifecycle_test.dart `
                test/picture_in_picture_test.dart test/video_gesture_test.dart test/diagnostic_log_test.dart
            if ($LASTEXITCODE -ne 0) { throw 'Flutter playback tests failed' }
            & (Join-Path $PSScriptRoot 'test-lan-share.ps1')
            $webTests = @(Get-ChildItem -LiteralPath 'test/native' -Filter '*-test.cjs' -File)
            if (!$webTests.Count) { throw 'Missing web player tests' }
            foreach ($suite in $webTests) {
                & $node $suite.FullName
                if ($LASTEXITCODE -ne 0) { throw "Web test failed: $($suite.Name)" }
            }
            if ($Device) { & (Join-Path $PSScriptRoot 'test-lan-device.ps1') -Device $Device }
            else { Write-Output 'Host checks only. Device checks skipped (no -Device).' }
        }
        analyze { & $flutter analyze --no-pub }
        devices { & $flutter devices }
        logs { & (Join-Path $PSScriptRoot 'collect-logs.ps1') -Device $Device }
        run {
            $adb = Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe'
            if (Test-Path -LiteralPath $adb) {
                $connected = & $adb devices
                if ($LASTEXITCODE -ne 0) { throw 'Unable to verify protected devices before flutter run.' }
                $serials = @($connected | ForEach-Object {
                    if ($_ -match '^(\S+)\s+(device|offline|unauthorized)\b') { $Matches[1] }
                })
                foreach ($serial in $serials) {
                    # A missing explicit selection could route Flutter to any phone.
                    if ($Device -in @('windows', 'chrome', 'edge', 'web-server')) { continue }
                    if ($Device -and $serials -contains $Device -and $Device -ne $serial) { continue }
                    Assert-UnguardedDevice -Adb $adb -Serial $serial
                }
            } elseif (!$Device -or $Device -notin @('windows', 'chrome', 'edge', 'web-server')) {
                throw 'ADB unavailable: cannot verify the selected phone before flutter run.'
            }
            if ($Device) { & $flutter run -d $Device "--dart-define=CAPABILITY_PROFILE=$CapabilityProfile" }
            else { & $flutter run "--dart-define=CAPABILITY_PROFILE=$CapabilityProfile" }
        }
        apk {
            $apkPlatforms = if ($ApkArchitecture -eq 'universal') {
                'android-arm,android-arm64,android-x64'
            } else { 'android-arm64' }
            & $flutter build apk --release --no-pub --target-platform $apkPlatforms --tree-shake-icons "--dart-define=CAPABILITY_PROFILE=$CapabilityProfile"
        }
        install-root {
            $adb = Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe'
            $selector = @()
            if ($Device) { $selector = @('-s', $Device) }
            $serial = & $adb @selector get-serialno
            if ($LASTEXITCODE -ne 0 -or !$serial -or $serial -eq 'unknown') { throw 'Select one connected device.' }
            $selector = @('-s', $serial)
            Assert-UnguardedDevice -Adb $adb -Serial $serial
            if ($ApkPath) {
                $apk = (Resolve-Path -LiteralPath $ApkPath).Path
                if (![IO.File]::Exists($apk) -or [IO.Path]::GetExtension($apk) -ne '.apk') { throw 'Expected a release APK file.' }
            }
            $rootIdentity = & $adb @selector shell su -c id
            if ($LASTEXITCODE -ne 0 -or "$rootIdentity" -notmatch 'uid=0\(root\)') {
                throw 'Root authorization is required on the selected phone.'
            }
            if (!$ApkPath) {
                Write-Output 'Building a DEBUG package. To install an existing release, specify -ApkPath.'
                & $flutter build apk --debug --no-pub
                if ($LASTEXITCODE -ne 0) { throw 'Debug APK build failed.' }
                $apk = Join-Path $projectRoot 'build\app\outputs\flutter-apk\app-debug.apk'
            }
            $digest = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash
            $remoteApk = '/data/local/tmp/xlist-' + [guid]::NewGuid().ToString('N') + '.apk'
            try {
                & $adb @selector push $apk $remoteApk
                if ($LASTEXITCODE -ne 0) { throw 'APK transfer failed.' }
                $received = & $adb @selector shell sha256sum $remoteApk
                if ($LASTEXITCODE -ne 0 -or "$received" -notmatch "^$digest\s") { throw 'APK checksum mismatch.' }
                Write-Output "Verified SHA-256 $digest"
                $installOutput = & $adb @selector shell su -c "pm install -r -t $remoteApk"
                $installExit = $LASTEXITCODE
                Write-Output $installOutput
                if ($installExit -ne 0 -or "$installOutput" -notmatch '\bSuccess\b') {
                    throw 'Root installation failed.'
                }
            } finally {
                & $adb @selector shell rm -f $remoteApk
            }
        }
    }
    $result = $LASTEXITCODE
} finally {
    Pop-Location
}
exit $result
