param([string]$Device, [string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$adb = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
$selector = @()
if ($Device) { $selector = @('-s', $Device) }
if (!$OutputDirectory) {
    $OutputDirectory = Join-Path (Split-Path $PSScriptRoot -Parent) ('diagnostics\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
$destination = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $destination -Force | Out-Null
$rootIdentity = & $adb @selector shell su -c id
if ($LASTEXITCODE -ne 0 -or "$rootIdentity" -notmatch 'uid=0\(root\)') {
    throw 'Root ADB access is needed for private app logs. You can also share them from Settings > Diagnostics.'
}
foreach ($name in @('current.jsonl', 'previous.jsonl')) {
    $remotePath = "/data/user/0/io.xlist.rebuild/files/diagnostics/$name"
    $lines = & $adb @selector shell "su -c 'if [ -f $remotePath ]; then cat $remotePath; fi'"
    if ($LASTEXITCODE -ne 0) { throw "Could not read $name" }
    if ($lines) {
        [IO.File]::WriteAllLines((Join-Path $destination $name), [string[]]$lines,
            (New-Object Text.UTF8Encoding($false)))
    }
}
$package = & $adb @selector shell dumpsys package io.xlist.rebuild
$appUidMatch = [regex]::Match(($package -join "`n"), '(?:userId|appId)=(\d+)')
if ($appUidMatch.Success) {
    $appUid = $appUidMatch.Groups[1].Value
    $nativeLog = & $adb @selector logcat -d -v threadtime --uid=$appUid -t 2000
    if ($LASTEXITCODE -ne 0) { throw 'Could not collect app logcat.' }
    [IO.File]::WriteAllLines((Join-Path $destination 'app-logcat.txt'), [string[]]@($nativeLog),
        (New-Object Text.UTF8Encoding($false)))
}
[IO.File]::WriteAllText((Join-Path $destination 'capture.txt'),
    "Captured UTC: $([DateTime]::UtcNow.ToString('o'))`nPackage: io.xlist.rebuild`n", (New-Object Text.UTF8Encoding($false)))
Write-Output "Logs saved: $destination"
