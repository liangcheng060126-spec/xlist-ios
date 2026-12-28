import 'package:xlist/common/capability_channel.dart';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:flutter/services.dart';
import 'diagnostic_log.dart';

/// A lease keeps overlapping reader routes from restoring each other's display.
class ReaderDisplaySession {
  static const channel = CapabilityMethodChannel('io.xlist/reader_display');
  static int _next = 0;
  final String _id = '${DateTime.now().microsecondsSinceEpoch}:${_next++}';
  bool _open = false;

  Future<void> open() async {
    _open = true;
    await _send('enter');
  }

  Future<void> refresh() async {
    if (_open) await _send('enter');
  }

  Future<void> close() async {
    if (!_open) return;
    _open = false;
    await _send('leave');
  }

  Future<void> _send(String method) async {
    if (!supportsAndroidChannel(PlatformCapability.readerDisplay)) return;
    try {
      await channel.invokeMethod<void>(method, {'id': _id});
    } on MissingPluginException {
      // Desktop previews do not own an Android activity.
    } catch (error, stack) {
      DiagnosticLog.instance.error('comic.display_error', error, stack);
    }
  }
}
