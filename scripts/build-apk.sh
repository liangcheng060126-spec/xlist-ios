#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get
flutter test --no-pub
flutter build apk --release --no-pub --no-tree-shake-icons
printf '\nAPK: build/app/outputs/flutter-apk/app-release.apk\n'
