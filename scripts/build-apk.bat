@echo off
setlocal
cd /d "%~dp0.."
call flutter pub get
if errorlevel 1 exit /b 1
call flutter test --no-pub
if errorlevel 1 exit /b 1
call flutter build apk --release --no-pub --no-tree-shake-icons
if errorlevel 1 exit /b 1
echo APK: build\app\outputs\flutter-apk\app-release.apk
