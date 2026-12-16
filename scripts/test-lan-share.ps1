$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$jdk = if ($env:JAVA_HOME) { $env:JAVA_HOME } else { 'C:\Program Files\Eclipse Adoptium\jdk-17.0.20.101-hotspot' }
$classes = Join-Path $project 'build\lan-share-tests'
New-Item -ItemType Directory -Force -Path $classes | Out-Null
Push-Location $project
try {
    & (Join-Path $jdk 'bin\javac.exe') -encoding UTF-8 -d $classes `
        android\app\src\main\java\io\xlist\share\LanMediaServer.java `
        android\app\src\main\java\io\xlist\share\RemoteMediaSource.java `
        android\app\src\main\java\io\xlist\share\CompatibilityPlan.java `
        android\app\src\main\java\io\xlist\share\ProbeOutput.java `
        android\app\src\main\java\io\xlist\share\BrowserMediaSource.java `
        android\app\src\main\java\io\xlist\share\FolderShareSource.java `
        android\app\src\main\java\io\xlist\share\LibraryFolderProvider.java `
        android\app\src\main\java\io\xlist\share\PlaylistMediaSource.java `
        android\app\src\main\java\io\xlist\share\DvdIsoSource.java `
        android\app\src\main\java\io\xlist\share\ThumbnailSource.java `
        test\native\ThumbnailSourceTest.java `
        test\native\DvdIsoSourceTest.java `
        test\native\FolderShareTest.java `
        test\native\LibraryShareTest.java `
        test\native\CompatibilityPlanTest.java `
        test\native\LanMediaServerTest.java `
        test\native\LanCloseTest.java `
        test\native\LanCloseNetworkCheck.java
    if ($LASTEXITCODE -ne 0) { throw 'LAN native test compilation failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes LanMediaServerTest
    if ($LASTEXITCODE -ne 0) { throw 'LAN native tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes LanCloseTest
    if ($LASTEXITCODE -ne 0) { throw 'LAN concurrent close tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes LanCloseNetworkCheck
    if ($LASTEXITCODE -ne 0) { throw 'LAN HTTP close stress checks failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes CompatibilityPlanTest
    if ($LASTEXITCODE -ne 0) { throw 'Compatibility tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes FolderShareTest
    if ($LASTEXITCODE -ne 0) { throw 'Folder share tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes LibraryShareTest
    if ($LASTEXITCODE -ne 0) { throw 'Library share tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes DvdIsoSourceTest
    if ($LASTEXITCODE -ne 0) { throw 'DVD ISO tests failed' }
    & (Join-Path $jdk 'bin\java.exe') -cp $classes ThumbnailSourceTest
    if ($LASTEXITCODE -ne 0) { throw 'Thumbnail source tests failed' }
} finally { Pop-Location }
