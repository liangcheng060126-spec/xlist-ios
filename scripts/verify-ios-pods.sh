#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --post-build ]]; then
  git diff --exit-code -- ios/Podfile ios/Podfile.lock pubspec.lock
  cmp ios/Podfile.lock ios/Pods/Manifest.lock
  exit 0
fi
[[ $# == 0 ]] || { echo 'Unsupported argument'; exit 1; }
cd ios
test -s Podfile.lock
grep -Fq 'OrderedSet (6.0.3)' Podfile.lock
grep -Fq 'XIJKPlayer (0.7.18)' Podfile.lock
if grep -Eq 'DKImagePickerController|DKPhotoGallery|SwiftyGif' Podfile.lock; then
  echo 'Legacy media dependencies are forbidden'; exit 1
fi
locked_pods="$(awk '/^COCOAPODS: / {print $2}' Podfile.lock)"
actual_pods="$(pod --version)"
if [[ -z "$locked_pods" || "$actual_pods" != "$locked_pods" ]]; then
  echo "CocoaPods version mismatch: lock=$locked_pods installed=$actual_pods. Install CocoaPods $locked_pods before deployment." >&2
  exit 1
fi
pod install --deployment
cmp Podfile.lock Pods/Manifest.lock
git diff --exit-code -- Podfile.lock
test -d 'Pods/Target Support Files'
test -s Pods/Pods.xcodeproj/project.pbxproj
if grep -R -n -E 'stdc\+\+' 'Pods/Target Support Files' Pods/Pods.xcodeproj/project.pbxproj; then
  echo 'Removed libstdc++ references are forbidden'; exit 1
fi
python3 - <<'PY'
from pathlib import Path
import plistlib
import subprocess

valid = False
for framework in Path('Pods/XIJKPlayer').rglob('*.framework'):
    info = framework / 'Info.plist'
    metadata = plistlib.loads(info.read_bytes()) if info.exists() else {}
    binary = framework / metadata.get('CFBundleExecutable', framework.stem)
    archs = subprocess.check_output(['xcrun', 'lipo', '-archs', str(binary)], text=True).split()
    # Build platform metadata is stronger than a directory name (arm64 simulators exist).
    commands = subprocess.check_output(['xcrun', 'otool', '-l', '-arch', 'arm64', str(binary)], text=True) if 'arm64' in archs else ''
    device = ('platform 2' in commands or 'LC_VERSION_MIN_IPHONEOS' in commands)
    if 'arm64' in archs and device and 'simulator' not in str(framework).lower():
        valid = True
if not valid:
    raise SystemExit('XIJKPlayer requires a verified device arm64 framework')
PY
