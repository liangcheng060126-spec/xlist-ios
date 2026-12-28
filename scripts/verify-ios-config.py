#!/usr/bin/env python3
"""Dependency-free Stage 0 checks. No network, device or CocoaPods required."""
from pathlib import Path
import hashlib
import json
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[1]

def read(name):
    return (ROOT / name).read_text(encoding='utf-8')

def require(condition, message):
    if not condition:
        raise ValueError(message)

def check():
    source = read('platform_capabilities.yaml')
    require(re.search(r'^schema_version: 1$', source, re.M), 'Capability schema must be 1')
    require(re.search(r'^revision: 1$', source, re.M), 'Capability revision must be 1')
    entries = [json.loads(line.strip()[2:]) for line in source.splitlines() if line.strip().startswith('- {')]
    dart = read('lib/common/platform_capabilities.dart')
    pattern = (r'PlatformCapability\.(\w+):\s*CapabilityStrategy\(\s*'
               r'CapabilityPolicy\.(\w+),\s*CapabilityPolicy\.(\w+),\s*(\d+),\s*\[([^\]]*)\],?\s*\)')
    matrix = {name: (android, ios, int(stage), re.findall(r"'([^']+)'", channels))
              for name, android, ios, stage, channels in re.findall(pattern, dart)}
    require(len(matrix) == len(entries) == 28, 'Expected 28 capabilities with unique IDs')
    channels = []
    for entry in entries:
        name = entry['id']
        require(matrix.get(name) == (entry['android'], entry['ios'], entry['stage'], entry['channels']), f'Capability mismatch: {name}')
        require(all(entry.get(k) for k in ['implementation','fallback','validation','signals']), f'Missing capability detail: {name}')
        channels.extend(entry['channels'])
    require(len(channels) == len(set(channels)) == 11, 'Expected exactly 11 unique Android channels')
    found = set()
    for path in (ROOT / 'lib').rglob('*.dart'):
        text = path.read_text(encoding='utf-8')
        found.update(re.findall(r"(?:MethodChannel|EventChannel)\(\s*['\"](io\.xlist/[^'\"]+)", text))
        require(not re.search(r"(?<!Capability)(?:MethodChannel|EventChannel)\(\s*['\"]io\.xlist/", text), f'Unguarded native channel: {path.relative_to(ROOT)}')
    require(found == set(channels), 'Channel registry differs from native call sites')
    lock = read('ios/Podfile.lock')
    require(all(value in lock for value in ['OrderedSet (6.0.3)', 'XIJKPlayer (0.7.18)']), 'Pod versions differ')
    require(not re.search(r'DKImagePickerController|DKPhotoGallery|SwiftyGif', lock), 'Forbidden legacy dependency')
    pods_version = re.search(r'^COCOAPODS: (.+)$', lock, re.M)
    require(pods_version and pods_version[1] == '1.17.0', 'Expected CocoaPods 1.17.0 lockfile')
    require(re.search(r'^\s+cocoapods: ' + re.escape(pods_version[1]) + r'$', read('codemagic.yaml'), re.M), 'Codemagic CocoaPods differs from lock')
    require(f'CocoaPods 锁文件记录版本 **{pods_version[1]}**' in read('docs/android-ios-adaptation.md'), 'Documented CocoaPods differs from lock')
    require('gem install cocoapods -v 1.17.0 --no-document' in read('.github/workflows/ios.yml'), 'GitHub CocoaPods must be pinned')
    require('actual_pods' in read('scripts/verify-ios-pods.sh') and 'locked_pods' in read('scripts/verify-ios-pods.sh'), 'Missing exact CocoaPods version guard')
    checksum = re.search(r'^PODFILE CHECKSUM: ([a-f0-9]{40})$', lock, re.M)
    require(checksum and checksum[1] == hashlib.sha1((ROOT/'ios/Podfile').read_bytes()).hexdigest(), 'Podfile checksum differs')
    require("platform :ios, '12.0'" in read('ios/Podfile'), 'Podfile minimum target must be 12.0')
    targets = re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);', read('ios/Runner.xcodeproj/project.pbxproj'))
    require(targets and set(targets) == {'12.0'}, 'Xcode target must be 12.0')
    plist = plistlib.loads((ROOT/'ios/Runner/Info.plist').read_bytes())
    for key in ['NSLocalNetworkUsageDescription', 'NSPhotoLibraryAddUsageDescription', 'NSPhotoLibraryUsageDescription', 'NSCameraUsageDescription']:
        require(isinstance(plist.get(key), str) and plist[key].strip(), f'Missing permission explanation: {key}')
    delegate = read('ios/Runner/AppDelegate.swift')
    require('@main' in delegate and 'FlutterDownloaderPlugin.setPluginRegistrantCallback' in delegate and 'FlutterDownloaderPlugin.register' in delegate, 'AppDelegate registration differs')
    shell = (ROOT/'scripts/verify-ios-pods.sh').read_bytes()
    require(b'\r' not in shell and b'set -euo pipefail' in shell and b'pod install --deployment' in shell, 'Pods script must use strict Bash/LF/deployment')
    for file, channel in [('codemagic.yaml','codemagic'), ('.github/workflows/ios.yml','github-actions')]:
        ci = read(file)
        require('bash scripts/verify-ios-pods.sh' in ci and 'bash scripts/verify-ios-pods.sh --post-build' in ci, f'Missing strict checks: {file}')
        require('--dart-define=APP_GIT_REVISION=' in ci and f'--dart-define=APP_BUILD_CHANNEL={channel}' in ci, f'Missing build metadata: {file}')
        require('pod update ' not in ci and not re.search(r'^\s+pod install\s*$',ci,re.M), f'Non-strict pods install: {file}')
    require('workflow_dispatch:' in read('.github/workflows/ios.yml') and 'inputs.runner' in read('.github/workflows/ios.yml'), 'Manual runner fallback required')
    codemagic = read('codemagic.yaml')
    require(all(x in codemagic for x in ['events: [push]', "pattern: 'release/*'", 'cancel_previous_builds: true', 'changeset:', "'platform_capabilities.yaml'", "'scripts/verify-ios-pods.sh'"]), 'Codemagic trigger/changeset incomplete')
    print('PASS: capability matrix, 11 channels, Pod checksum, iOS configuration and strict CI')

if __name__ == '__main__':
    try:
        check()
    except (ValueError, KeyError, json.JSONDecodeError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
