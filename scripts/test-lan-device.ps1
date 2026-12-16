param([Parameter(Mandatory = $true)][string]$Device)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$adb = Join-Path $sdk 'platform-tools\adb.exe'
$d8 = Join-Path $sdk 'build-tools\34.0.0\d8.bat'
$android = Join-Path $sdk 'platforms\android-34\android.jar'
$nonce = [guid]::NewGuid().ToString('N')
$out = Join-Path $root "build\device-check-$nonce"
$remote = "/data/local/tmp/xlist-check-$nonce.dex"
$state = & $adb -s $Device get-state
if ($LASTEXITCODE -ne 0 -or $state -ne 'device') { throw 'Selected device is not online' }
New-Item -ItemType Directory -Path "$out\classes" -Force | Out-Null
Push-Location $root
try {
    & javac.exe --release 8 -encoding UTF-8 -d "$out\classes" `
        android\app\src\main\java\io\xlist\share\LanMediaServer.java `
        android\app\src\main\java\io\xlist\share\RemoteMediaSource.java `
        test\native\LanCloseTest.java test\native\LanCloseNetworkCheck.java
    if ($LASTEXITCODE -ne 0) { throw 'Device test compilation failed' }
    & jar.exe cf "$out\tests.jar" -C "$out\classes" .
    if ($LASTEXITCODE -ne 0) { throw 'Test packaging failed' }
    & $d8 --min-api 24 --lib $android --output $out "$out\tests.jar"
    if ($LASTEXITCODE -ne 0) { throw 'DEX conversion failed' }
    try {
        & $adb -s $Device push "$out\classes.dex" $remote
        if ($LASTEXITCODE -ne 0) { throw 'Test transfer failed' }
        & $adb -s $Device shell chmod 444 $remote
        if ($LASTEXITCODE -ne 0) { throw 'Failed to set read-only DEX' }
        foreach ($check in @('LanCloseTest','LanCloseNetworkCheck')) {
            $lines = & $adb -s $Device shell "CLASSPATH=$remote timeout -s KILL 30 app_process /system/bin $check"
            $status = $LASTEXITCODE
            $lines | Write-Output
            $expected = if ($check -eq 'LanCloseTest') { 'LAN close checks passed: [1-9]' } else { 'network close passed: 24 streaming stops;' }
            if ($status -ne 0 -or ($lines -join "`n") -notmatch $expected) { throw "$check did not complete on the selected device" }
        }
    } finally {
        & $adb -s $Device shell rm -f $remote
        if ($LASTEXITCODE -ne 0) { Write-Warning "Device cleanup incomplete: $remote" }
    }
} finally { Pop-Location }
