param(
    [ValidateSet('doctor', 'deps', 'test', 'verify-playback', 'analyze', 'devices', 'run', 'apk', 'install-root', 'logs')]
    [string]$Action = 'doctor',
    [string]$Device,
    [string]$NodePath = 'node.exe',
    [string]$ApkPath,
    [ValidateSet('arm64', 'universal')]
    [string]$ApkArchitecture = 'arm64'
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
Push-Location $projectRoot
try {
    switch ($Action) {
        doctor  { & $flutter doctor -v }
        deps    { & $flutter pub get --enforce-lockfile }
        test    { & $flutter test --no-pub }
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
            if ($Device) { & $flutter run -d $Device }
            else { & $flutter run }
        }
        apk {
            $apkPlatforms = if ($ApkArchitecture -eq 'universal') {
                'android-arm,android-arm64,android-x64'
            } else { 'android-arm64' }
            & $flutter build apk --release --no-pub --target-platform $apkPlatforms --tree-shake-icons
        }
        install-root {
            $adb = Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe'
            $selector = @()
            if ($Device) { $selector = @('-s', $Device) }
            $serial = & $adb @selector get-serialno
            if ($LASTEXITCODE -ne 0 -or !$serial -or $serial -eq 'unknown') { throw 'Select one connected device.' }
            $selector = @('-s', $serial)
            $model = & $adb @selector shell getprop ro.product.model
            if ($LASTEXITCODE -ne 0 -or !$model) { throw 'Cannot identify selected device.' }
            # Device-specific exceptions stay on the developer's machine.
            $guardFile = Join-Path $PSScriptRoot 'guarded-devices.local.txt'
            $guarded = (Test-Path -LiteralPath $guardFile) -and ([IO.File]::ReadAllLines($guardFile) -contains $serial)
            if ($guarded -or $model -eq 'V2547DA') {
                throw 'Use the adb_usb_guard safe_install.py helper on this phone.'
            }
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
