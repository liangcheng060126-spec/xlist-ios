import 'dart:async';
import 'dart:ui';
import 'dart:isolate';

import 'package:get/get.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_downloader/flutter_downloader.dart';

// Download Isolate
const port = 'downloader_port';

class DownloadUpdate {
  const DownloadUpdate(this.id, this.status, this.progress);
  final String id;
  final int status, progress;
}

// Download used https://pub.dev/packages/flutter_downloader
class DownloadService extends GetxService {
  static DownloadService get to => Get.find();
  ReceivePort? _receivePort;
  final _updates = StreamController<DownloadUpdate>.broadcast();
  Stream<DownloadUpdate> get updates => _updates.stream;

  // Init
  Future<DownloadService> init() async {
    await FlutterDownloader.initialize(debug: kDebugMode, ignoreSsl: true);
    final receivePort = ReceivePort();
    _receivePort = receivePort;
    IsolateNameServer.removePortNameMapping(port);
    if (!IsolateNameServer.registerPortWithName(receivePort.sendPort, port)) {
      receivePort.close();
      throw StateError('Unable to register download receiver');
    }
    receivePort.listen((dynamic data) {
      if (data is List && data.length == 3 && !_updates.isClosed) {
        _updates.add(
            DownloadUpdate(data[0] as String, data[1] as int, data[2] as int));
      }
    });
    await FlutterDownloader.registerCallback(downloadCallback, step: 1);
    return this;
  }

  @override
  void onClose() {
    _receivePort?.close();
    IsolateNameServer.removePortNameMapping(port);
    unawaited(_updates.close());
    super.onClose();
  }
}

// 下载回调
@pragma('vm:entry-point')
void downloadCallback(String id, int status, int progress) {
  final SendPort? send = IsolateNameServer.lookupPortByName(port);
  send?.send([id, status, progress]);
}
