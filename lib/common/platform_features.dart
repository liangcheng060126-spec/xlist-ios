import 'platform_capabilities.dart';
export 'platform_capabilities.dart';

/// Compatibility forwarding for older grouped UI guards.
bool get supportsAndroidNativeFeatures =>
    supportsAndroidChannel(PlatformCapability.localFiles);
