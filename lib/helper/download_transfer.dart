import 'package:flutter_downloader/flutter_downloader.dart';

class DownloadTransfer {
  const DownloadTransfer(
      {required this.status,
      required this.progress,
      required this.totalBytes,
      this.receivedBytes,
      this.bytesPerSecond});
  final DownloadTaskStatus status;
  final int progress, totalBytes;
  final int? receivedBytes;
  final double? bytesPerSecond;
  double? get fraction => totalBytes > 0 && receivedBytes != null
      ? (receivedBytes! / totalBytes).clamp(0.0, 1.0)
      : progress >= 0
          ? progress.clamp(0, 100) / 100
          : null;
  String get percentLabel =>
      fraction == null ? '下载中' : '${(fraction! * 100).toStringAsFixed(1)}%';
  String get stateLabel {
    if (status == DownloadTaskStatus.complete) return '已完成';
    if (status == DownloadTaskStatus.paused) return '已暂停';
    if (status == DownloadTaskStatus.failed) return '下载失败';
    if (status == DownloadTaskStatus.canceled) return '已取消';
    if (status == DownloadTaskStatus.enqueued ||
        status == DownloadTaskStatus.undefined) return '等待下载';
    return percentLabel;
  }

  String get sizeLabel =>
      '${receivedBytes == null ? '读取中' : formatBytes(receivedBytes!)} / ${totalBytes > 0 ? formatBytes(totalBytes) : '大小未知'}';
  String get speedLabel => status != DownloadTaskStatus.running
      ? ''
      : bytesPerSecond == null
          ? '计算速率中…'
          : '${formatBytes(bytesPerSecond!.round())}/s';
  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

class _TransferSample {
  const _TransferSample(this.bytes, this.micros, this.running);
  final int bytes, micros;
  final bool running;
}

/// Measure actual on-disk byte changes, never infer speed from integer percent.
class DownloadTransferMeter {
  final _samples = <String, _TransferSample>{};
  void reset() => _samples.clear();
  void retain(Set<String> ids) =>
      _samples.removeWhere((id, _) => !ids.contains(id));
  DownloadTransfer sample(
      {required String id,
      required DownloadTaskStatus status,
      required int progress,
      required int totalBytes,
      required int? receivedBytes,
      required int timestampMicros}) {
    final before = _samples[id];
    final running = status == DownloadTaskStatus.running;
    double? speed;
    if (receivedBytes != null) {
      if (running &&
          before != null &&
          before.running &&
          timestampMicros > before.micros) {
        speed = receivedBytes >= before.bytes
            ? (receivedBytes - before.bytes) *
                1000000 /
                (timestampMicros - before.micros)
            : 0;
      }
      _samples[id] = _TransferSample(receivedBytes, timestampMicros, running);
    } else {
      _samples.remove(id);
    }
    return DownloadTransfer(
        status: status,
        progress: progress,
        totalBytes: totalBytes,
        receivedBytes: receivedBytes,
        bytesPerSecond: speed);
  }
}
