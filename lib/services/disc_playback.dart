import 'package:xlist/common/capability_channel.dart';
import 'package:xlist/common/platform_features.dart';

/// A DVD's original URI stays on the object for sharing and history. Only the
/// existing native player receives this short-lived loopback movie view.
class DiscPlaybackSession {
  static const channel = CapabilityMethodChannel('io.xlist/disc_media');
  static bool handles(String name) => name.toLowerCase().endsWith('.iso');
  String? url, _session;
  int missingBytes = 0;
  int _generation = 0;
  bool _disposed = false;

  Future<void> prepare(
      String name, String original, Map<String, String> headers,
      {bool allowPartial = false}) async {
    final generation = ++_generation;
    if (_disposed) return;
    if (!handles(name)) {
      await _release();
      return;
    }
    if (!supportsAndroidChannel(PlatformCapability.discMedia)) {
      throw UnsupportedError('DVD ISO 播放仅支持 Android');
    }
    final row = await channel.invokeMapMethod<String, dynamic>('open',
        {'url': original, 'headers': headers, 'allowPartial': allowPartial});
    final id = row?['session'] as String?;
    final address = row?['url'] as String?;
    final uri = Uri.tryParse(address ?? '');
    if (id == null || uri?.scheme != 'http' || uri?.host != '127.0.0.1') {
      if (id != null) await _close(id);
      throw const FormatException('无法打开 DVD ISO 播放通道');
    }
    if (_disposed || generation != _generation) {
      await _close(id);
      return;
    }
    await _release();
    // A close can arrive while releasing the previous native session.
    if (_disposed || generation != _generation) {
      await _close(id);
      return;
    }
    _session = id;
    url = address;
    missingBytes = (row?['missingBytes'] as num?)?.toInt() ?? 0;
  }

  Future<void> _close(String id) async {
    if (!supportsAndroidChannel(PlatformCapability.discMedia)) return;
    try {
      await channel.invokeMethod('close', {'session': id});
    } catch (_) {}
  }

  Future<void> _release() async {
    final id = _session;
    _session = null;
    url = null;
    missingBytes = 0;
    if (id != null) await _close(id);
  }

  Future<void> suspend() async {
    ++_generation;
    await _release();
  }

  Future<void> dispose() async {
    _disposed = true;
    await suspend();
  }
}
