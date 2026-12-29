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
    require(re.search(r'^revision: 6$', source, re.M), 'Capability revision must be 6')
    entries = [json.loads(line.strip()[2:]) for line in source.splitlines() if line.strip().startswith('- {')]
    dart = read('lib/common/platform_capabilities.dart')
    pattern = (r'PlatformCapability\.(\w+):\s*CapabilityStrategy\(\s*'
               r'CapabilityPolicy\.(\w+),\s*CapabilityPolicy\.(\w+),\s*(\d+),\s*\[([^\]]*)\],?\s*\)')
    matrix = {name: (android, ios, int(stage), re.findall(r"'([^']+)'", channels))
              for name, android, ios, stage, channels in re.findall(pattern, dart)}
    require(len(matrix) == len(entries) == 28, 'Expected 28 capabilities with unique IDs')
    require('const capabilityRevision = 6;' in dart, 'Dart capability revision must be 6')
    require({e['id'] for e in entries if e['ios'] == 'native' and e['channels']} == {'videoThumbnails', 'pictureInPicture', 'localFiles'}, 'Unexpected native iOS channel owner')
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
    require(not plist.get('UIFileSharingEnabled') and not plist.get('LSSupportsOpeningDocumentsInPlace'), 'Credential-bearing Documents must not be exposed')
    check_swift()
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

def check_ios12_apis(text, name):
    # Track lexical availability scopes, rather than accepting an unrelated guard
    # elsewhere in a file. Strings/comments retain newlines for useful errors.
    clean = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/',
                   lambda match: '\n' * match[0].count('\n'), text, flags=re.S)
    apis = [
        (r'\.value\s*\(\s*forHTTPHeaderField\s*:', (13, 0)),
        (r'\b(?:UIScene|UIWindowScene|UISceneSession)\b|\.(?:connectedScenes|windowScene|isModalInPresentation)\b', (13, 0)),
        (r'\.withTintColor\s*\(|UIImage\s*\(\s*systemName\s*:', (13, 0)),
        (r'\bAVURLAssetHTTPUserAgentKey\b', (16, 0)),
        (r'\bUTType\b|forOpeningContentTypes\s*:', (14, 0)),
        (r'\.read\s*\(\s*upToCount\s*:', (14, 0)), # introduced in 13.4: conservatively require 14
        (r'\.readToEnd\s*\(\s*\)|\.write\s*\(\s*contentsOf\s*:', (14, 0)),
        (r'\.seek\s*\(\s*toOffset\s*:', (13, 0)),
        (r'UIColor\.(?:systemBackground|secondarySystemBackground|label|secondaryLabel)\b', (13, 0)),
        (r'\.seekToEnd\s*\(\s*\)|\.offset\s*\(\s*\)', (13, 0)),
        (r'\bPHPhotoLibrary\.(?:requestAuthorization|authorizationStatus)\s*\(\s*for\s*:', (14, 0)),
        (r'\.canStartPictureInPictureAutomaticallyFromInline\b', (14, 2)),
        (r'\bAVPictureInPictureSampleBufferPlaybackDelegate\b|AVPictureInPictureController\.ContentSource\b', (15, 0)),
        (r'\.preventsCapture\b', (13, 0)),
        (r'\.isOutputObscuredDueToInsufficientExternalProtection\b', (14, 5)),
        (r'\.displayedPixelBuffer\s*\(', (17, 4)),
        (r'\.sampleBufferRenderer\b', (17, 0)),
        (r'\bAVSampleBufferDisplayLayerReadyForDisplayDidChange(?:Notification)?\b', (17, 4)),
        (r'\.loadVideoPerformanceMetrics\b', (17, 4)),
    ]
    scopes = [(12, 0)]
    pending_attr = None
    position = 0
    for token in re.finditer(r'[@#]available\s*\(\s*iOS\s+(\d+)(?:\.(\d+))?(?:\.\d+)*\s*,\s*\*\s*\)\s*(\{)?|[{}]', clean):
        segment = clean[position:token.start()]
        for pattern, minimum in apis:
            effective = max(scopes[-1], pending_attr or (12, 0))
            require(not re.search(pattern, segment) or effective >= minimum,
                    f'Unguarded iOS {minimum[0]}.{minimum[1]}+ API in {name}: {pattern}')
        raw = token[0]
        if raw.startswith('#available'):
            ver = (int(token[1]), int(token[2] or 0))
            if token[3] == '{':
                scopes.append(max(scopes[-1], ver))
            else:
                pending_attr = max(pending_attr or (12, 0), ver)
        elif raw.startswith('@available'):
            ver = (int(token[1]), int(token[2] or 0))
            pending_attr = max(pending_attr or (12, 0), ver)
        elif raw == '{':
            scopes.append(max(scopes[-1], pending_attr or (12, 0)))
            pending_attr = None
        elif len(scopes) > 1:
            scopes.pop()
            pending_attr = None
        position = token.end()
    for pattern, minimum in apis:
        require(not re.search(pattern, clean[position:]) or max(scopes) >= minimum,
                f'Unguarded iOS {minimum[0]}.{minimum[1]}+ API in {name}: {pattern}')

def check_swift():
    project = read('ios/Runner.xcodeproj/project.pbxproj')
    objects = re.findall(r'^\t\t([A-F0-9]{24}) /\*.*?\*/ = \{', project, re.M)
    require(len(objects) == len(set(objects)), 'Duplicate PBX object UUID')
    def section(kind):
        return project.split(f'/* Begin {kind} section */')[1].split(f'/* End {kind} section */')[0]
    refs, builds = section('PBXFileReference'), section('PBXBuildFile')
    groups, sources = section('PBXGroup'), section('PBXSourcesBuildPhase')
    runner_group = re.search(r'97C146F01CF9000F007C117D /\* Runner \*/ = \{(.*?)\n\t\t\};', groups, re.S)[1]
    runner_sources = re.search(r'97C146EA1CF9000F007C117D /\* Sources \*/ = \{(.*?)\n\t\t\};', sources, re.S)[1]
    for file in sorted((ROOT/'ios/Runner').glob('*.swift')):
        name = re.escape(file.name)
        references = re.findall(r'([A-F0-9]{24}) /\* '+name+r' \*/ = \{isa = PBXFileReference;', refs)
        require(len(references) == 1, f'Expected one file reference: {file.name}')
        ref = references[0]
        build_ids = re.findall(r'([A-F0-9]{24}) /\* '+name+r' in Sources \*/ = \{isa = PBXBuildFile; fileRef = '+ref, builds)
        require(len(build_ids) == 1, f'Expected one build reference: {file.name}')
        require(len(re.findall(ref+r' /\* '+name+r' \*/,', runner_group)) == 1, f'Runner group registration: {file.name}')
        require(len(re.findall(build_ids[0]+r' /\* '+name+r' in Sources \*/,', runner_sources)) == 1, f'Runner sources registration: {file.name}')
        text = file.read_text(encoding='utf-8-sig')
        check_ios12_apis(text, file.name)
        require(not re.search(r'\bFileHandle\s*\(|\.readData\s*\(', text), f'Exception-unsafe file reading: {file.name}')
        require('AVURLAsset'+'HTTPHeaderFieldsKey' not in text, f'Unsupported header API: {file.name}')
        # Lex strings/comments before balancing. Escaped quotes and Swift interpolation
        # are inside strings, so their delimiters do not affect the outer grammar.
        tokens = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/', '', text, flags=re.S)
        stack = []
        pairs = {')':'(', ']':'[', '}':'{'}
        for token in tokens:
            if token in '([{': stack.append(token)
            elif token in ')]}':
                require(stack and stack.pop() == pairs[token], f'Unbalanced Swift delimiters: {file.name}')
        require(not stack, f'Unclosed Swift delimiters: {file.name}')
    frameworks = section('PBXFrameworksBuildPhase')
    runner_frameworks = re.search(r'97C146EB1CF9000F007C117D /\* Frameworks \*/ = \{(.*?)\n\t\t\};', frameworks, re.S)[1]
    sqlite = re.findall(r'([A-F0-9]{24}) /\* libsqlite3.tbd in Frameworks \*/ = \{isa = PBXBuildFile; fileRef = BBD6A7E12B82FC3B00625EEC', builds)
    require(len(sqlite) == 1 and runner_frameworks.count(sqlite[0]) == 1, 'SQLite must be linked in Runner Frameworks')
    targets = re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);', project)
    require(targets and set(targets) == {'12.0'}, 'iOS target must stay 12.0')
    plist = plistlib.loads((ROOT/'ios/Runner/Info.plist').read_bytes())
    require(not plist.get('UIFileSharingEnabled') and not plist.get('LSSupportsOpeningDocumentsInPlace'), 'Documents sharing is deferred')
    bridging = read('ios/Runner/Runner-Bridging-Header.h')
    require('#import <fijkplayer/FijkPlugin.h>' in bridging, 'Runner bridging header must import FijkPlugin.h for SampleBuffer PiP')
    for objc_file in sorted((ROOT/'packages/fijkplayer/ios/Classes').glob('Fijk*.[hm]')):
        objc_text = objc_file.read_text(encoding='utf-8-sig')
        objc_tokens = re.sub(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|//[^\n]*|/\*.*?\*/', '', objc_text, flags=re.S)
        objc_stack = []
        pairs = {')':'(', ']':'[', '}':'{'}
        for token in objc_tokens:
            if token in '([{': objc_stack.append(token)
            elif token in ')]}':
                require(objc_stack and objc_stack.pop() == pairs[token], f'Unbalanced ObjC delimiters: {objc_file.name}')
        require(not objc_stack, f'Unclosed ObjC delimiters: {objc_file.name}')
    print('PASS: Swift/PBX registration, SQLite linking, iOS 12 API compatibility, safe I/O, privacy and delimiters')

if __name__ == '__main__':
    try:
        check_swift() if '--swift-only' in sys.argv else check()
    except (ValueError, KeyError, json.JSONDecodeError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
