import 'package:flutter/foundation.dart';

/// Native channels implemented by the Android app, independent of the host OS.
bool get supportsAndroidNativeFeatures =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
