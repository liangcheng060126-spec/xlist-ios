import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:get/get.dart';
import 'package:fijkplayer/fijkplayer.dart';

import 'package:xlist/storages/index.dart';
import 'package:flutter/foundation.dart';
import 'package:xlist/common/platform_features.dart';

/// FijkPlayer Helper
/// [FijkHelper]
class FijkHelper {
  /// setFijkOption
  /// [player]
  static Future<void> setFijkOption(
    FijkPlayer player, {
    bool isAudioOnly = false,
    bool? hardwareDecode,
    Map<String, String>? headers,
  }) async {
    // Apply the privacy threshold before passing headers or media URLs.
    await FijkLog.applyNativeLevel();
    final hardware =
        hardwareDecode ?? Get.find<PreferencesStorage>().isHardwareDecode.val;
    RuntimeDiagnostics.instance.record(RuntimeEvent.decoder_request,
        {'decoder': hardware ? 'hardware' : 'software'});
    // Finish every native option before prepareAsync / setDataSource can start.
    final options = <String, dynamic>{
      'framedrop': 5,
      if (!kIsWeb && hostPlatform == TargetPlatform.android) ...{
        'mediacodec': hardware ? 1 : 0,
        'mediacodec-hevc': hardware ? 1 : 0,
      },
      if (!kIsWeb && hostPlatform == TargetPlatform.iOS)
        'videotoolbox': hardware ? 1 : 0,
      'enable-accurate-seek': 1,
      'soundtouch': 1,
      'subtitle': 1,
      'vn': isAudioOnly ? 1 : 0,
    };
    for (final entry in options.entries) {
      await player.setOption(FijkOption.playerCategory, entry.key, entry.value);
    }
    await player.setOption(FijkOption.formatCategory, 'reconnect', 1);
    await player.setOption(
        FijkOption.formatCategory, 'timeout', 30 * 1000 * 1000);
    await player.setOption(FijkOption.formatCategory, 'fflags', 'fastseek');
    await player.setOption(FijkOption.formatCategory, 'rtsp_transport', 'tcp');
    await player.setOption(FijkOption.playerCategory, 'packet-buffering', 1);
    await player.setOption(FijkOption.hostCategory, 'request-audio-focus', 1);
    await player.setOption(FijkOption.hostCategory, 'release-audio-focus', 1);
    var requestHeaders = '';
    for (final entry in (headers ?? <String, String>{}).entries) {
      if (entry.key.toLowerCase() == 'user-agent') {
        await player.setOption(
            FijkOption.formatCategory, 'user_agent', entry.value);
      } else {
        requestHeaders += '${entry.key}: ${entry.value}\r\n';
      }
    }
    await player.setOption(
        FijkOption.formatCategory, 'headers', requestHeaders);
  }

  /// 播放器时间转字符串
  /// [duration]
  static String formatDuration(Duration duration) {
    if (duration.inMilliseconds < 0) return "-: negtive";

    String twoDigits(int n) {
      if (n >= 10) return '$n';
      return '0$n';
    }

    String twoDigitMinutes = twoDigits(duration.inMinutes.remainder(60));
    String twoDigitSeconds = twoDigits(duration.inSeconds.remainder(60));
    int inHours = duration.inHours;
    return inHours > 0
        ? '$inHours:$twoDigitMinutes:$twoDigitSeconds'
        : '$twoDigitMinutes:$twoDigitSeconds';
  }
}
