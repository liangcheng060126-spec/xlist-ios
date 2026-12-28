import 'package:flutter/services.dart';
import 'platform_capabilities.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

bool _allowed(String name, {bool events = false}) {
  final capability = capabilityForChannel(name);
  final allowed = capability != null &&
      (events
          ? supportsAndroidChannel(capability)
          : supportsPlatformChannel(capability));
  if (!allowed) {
    RuntimeDiagnostics.instance.record(capability != null &&
            capabilityPolicy(capability) == CapabilityPolicy.fallback
        ? RuntimeEvent.capability_fallback_used
        : RuntimeEvent.capability_blocked_attempt);
  }
  return allowed;
}

/// Last line of defense for every application-owned Android channel.
class CapabilityMethodChannel extends MethodChannel {
  const CapabilityMethodChannel(super.name);
  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (!_allowed(name)) return null;
    return super.invokeMethod<T>(method, arguments);
  }
}

class CapabilityEventChannel extends EventChannel {
  const CapabilityEventChannel(super.name);
  @override
  Stream<dynamic> receiveBroadcastStream([dynamic arguments]) =>
      _allowed(name, events: true)
          ? super.receiveBroadcastStream(arguments)
          : const Stream.empty();
}
