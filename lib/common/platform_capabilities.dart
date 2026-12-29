import 'package:flutter/foundation.dart';

enum CapabilityPolicy { shared, native, fallback, disabled }

enum CapabilityProfile { android, ios, other }

enum PlatformCapability {
  remoteBrowse,
  authentication,
  database,
  preferences,
  videoPlayback,
  audioPlayback,
  hardwareDecoder,
  audioTracks,
  subtitles,
  backgroundAudio,
  downloads,
  imageSave,
  systemShare,
  filePicker,
  serverBackup,
  serverThumbnails,
  videoThumbnails,
  cacheStorage,
  readerDisplay,
  proxy,
  discMedia,
  pictureInPicture,
  localFiles,
  processDiagnostics,
  lanShare,
  storage,
  deviceInfo,
  runtimeDiagnostics,
}

class CapabilityStrategy {
  const CapabilityStrategy(this.android, this.ios, this.stage, this.channels);
  final CapabilityPolicy android, ios;
  final int stage;
  final List<String> channels;
}

const capabilitySchemaVersion = 1;
const capabilityRevision = 3;
const capabilityMatrix = <PlatformCapability, CapabilityStrategy>{
  PlatformCapability.remoteBrowse: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 0, []),
  PlatformCapability.authentication: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 0, []),
  PlatformCapability.database: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 0, []),
  PlatformCapability.preferences: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 0, []),
  PlatformCapability.videoPlayback: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 1, []),
  PlatformCapability.audioPlayback: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 1, []),
  PlatformCapability.hardwareDecoder: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 1, []),
  PlatformCapability.audioTracks: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 1, []),
  PlatformCapability.subtitles: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 1, []),
  PlatformCapability.backgroundAudio: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 2, []),
  PlatformCapability.downloads: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 2, []),
  PlatformCapability.imageSave: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 2, []),
  PlatformCapability.systemShare: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 0, []),
  PlatformCapability.filePicker: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 2, []),
  PlatformCapability.serverBackup: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.fallback, 0, ['io.xlist/server_backup']),
  PlatformCapability.serverThumbnails: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 1, []),
  PlatformCapability.videoThumbnails: CapabilityStrategy(
      CapabilityPolicy.native,
      CapabilityPolicy.native,
      3,
      ['io.xlist/video_thumbnail']),
  PlatformCapability.cacheStorage: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.disabled, 3, ['io.xlist/cache_storage']),
  PlatformCapability.readerDisplay: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.fallback, 1, ['io.xlist/reader_display']),
  PlatformCapability.proxy: CapabilityStrategy(
      CapabilityPolicy.native,
      CapabilityPolicy.disabled,
      4,
      ['io.xlist/proxy', 'io.xlist/proxy_events']),
  PlatformCapability.discMedia: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.disabled, 4, ['io.xlist/disc_media']),
  PlatformCapability.pictureInPicture: CapabilityStrategy(
      CapabilityPolicy.native,
      CapabilityPolicy.native,
      3,
      ['io.xlist/picture_in_picture']),
  PlatformCapability.localFiles: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.native, 3, ['io.xlist/local_files']),
  PlatformCapability.processDiagnostics: CapabilityStrategy(
      CapabilityPolicy.native,
      CapabilityPolicy.fallback,
      0,
      ['io.xlist/diagnostics']),
  PlatformCapability.lanShare: CapabilityStrategy(CapabilityPolicy.native,
      CapabilityPolicy.disabled, 4, ['io.xlist/lan_share']),
  PlatformCapability.storage: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 0, []),
  PlatformCapability.deviceInfo: CapabilityStrategy(
      CapabilityPolicy.native, CapabilityPolicy.native, 0, []),
  PlatformCapability.runtimeDiagnostics: CapabilityStrategy(
      CapabilityPolicy.shared, CapabilityPolicy.shared, 0, []),
};

/// Host identity drives native decoder options. A debug profile never changes it.
TargetPlatform get hostPlatform => defaultTargetPlatform;
const requestedCapabilityProfile =
    String.fromEnvironment('CAPABILITY_PROFILE', defaultValue: 'auto');

CapabilityProfile resolveCapabilityProfile(
    TargetPlatform host, String requested,
    {required bool release}) {
  if (!release) {
    if (requested == 'ios') return CapabilityProfile.ios;
    if (requested == 'android') return CapabilityProfile.android;
  }
  if (host == TargetPlatform.android) return CapabilityProfile.android;
  if (host == TargetPlatform.iOS) return CapabilityProfile.ios;
  return CapabilityProfile.other;
}

CapabilityProfile get capabilityProfile =>
    resolveCapabilityProfile(hostPlatform, requestedCapabilityProfile,
        release: kReleaseMode);
bool get simulated =>
    capabilityProfile !=
    resolveCapabilityProfile(hostPlatform, 'auto', release: true);
CapabilityPolicy capabilityPolicy(PlatformCapability capability) {
  final entry = capabilityMatrix[capability]!;
  switch (capabilityProfile) {
    case CapabilityProfile.android:
      return entry.android;
    case CapabilityProfile.ios:
      return entry.ios;
    case CapabilityProfile.other:
      return entry.android == CapabilityPolicy.shared &&
              entry.ios == CapabilityPolicy.shared
          ? CapabilityPolicy.shared
          : CapabilityPolicy.disabled;
  }
}

bool supportsCapability(PlatformCapability capability) =>
    !kIsWeb && capabilityPolicy(capability) != CapabilityPolicy.disabled;
bool supportsAndroidChannel(PlatformCapability capability) =>
    !kIsWeb &&
    hostPlatform == TargetPlatform.android &&
    capabilityProfile == CapabilityProfile.android &&
    capabilityMatrix[capability]!.channels.isNotEmpty;
PlatformCapability? capabilityForChannel(String channel) {
  for (final entry in capabilityMatrix.entries) {
    if (entry.value.channels.contains(channel)) return entry.key;
  }
  return null;
}

/// Only these three adapters are registered on the main iOS engine.
bool supportsIosChannel(PlatformCapability capability) =>
    !kIsWeb &&
    hostPlatform == TargetPlatform.iOS &&
    capabilityProfile == CapabilityProfile.ios &&
    const {
      PlatformCapability.videoThumbnails,
      PlatformCapability.pictureInPicture,
      PlatformCapability.localFiles
    }.contains(capability) &&
    capabilityMatrix[capability]!.ios == CapabilityPolicy.native &&
    capabilityMatrix[capability]!.channels.isNotEmpty;
bool supportsPlatformChannel(PlatformCapability capability) =>
    supportsAndroidChannel(capability) || supportsIosChannel(capability);
