import 'dart:async';
import 'dart:ui';
import 'dart:isolate';

import 'package:get/get.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'runtime_diagnostics.dart';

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
  InitializationState initializationState = InitializationState.notStarted;
  InitializationState pluginState = InitializationState.notStarted;
  InitializationState portState = InitializationState.notStarted;
  InitializationState callbackState = InitializationState.notStarted;
  FailureKind? failure;
  Future<DownloadService>? _initializing;
  bool get available => initializationState == InitializationState.ready;
  Map<String, Object?> get safeSummary => {
        'state': initializationState.name,
        'plugin': pluginState.name,
        'portState': portState.name,
        'callback': callbackState.name,
        if (failure != null) 'failure': failure!.name,
      };
  ReceivePort? _receivePort;
  final _updates = StreamController<DownloadUpdate>.broadcast();
  Stream<DownloadUpdate> get updates => _updates.stream;

  // Init
  Future<DownloadService> init() => _initializing ??= _init();

  Future<DownloadService> _init() async {
    initializationState = InitializationState.initializing;
    try {
      pluginState = InitializationState.initializing;
      await FlutterDownloader.initialize(debug: kDebugMode, ignoreSsl: true)
          .timeout(const Duration(seconds: 3));
      pluginState = InitializationState.ready;
      portState = InitializationState.initializing;
      final receivePort = ReceivePort();
      _receivePort = receivePort;
      IsolateNameServer.removePortNameMapping(port);
      if (!IsolateNameServer.registerPortWithName(receivePort.sendPort, port)) {
        receivePort.close();
        throw StateError('Unable to register download receiver');
      }
      portState = InitializationState.ready;
      receivePort.listen((dynamic data) {
        if (data is List && data.length == 3 && !_updates.isClosed) {
          _updates.add(DownloadUpdate(
              data[0] as String, data[1] as int, data[2] as int));
          if (DownloadTaskStatus.fromInt(data[1] as int) ==
              DownloadTaskStatus.complete) {
            RuntimeDiagnostics.instance.record(RuntimeEvent.download_completed);
          } else if (DownloadTaskStatus.fromInt(data[1] as int) ==
              DownloadTaskStatus.failed) {
            RuntimeDiagnostics.instance.record(RuntimeEvent.download_failed);
          }
        }
      });
      callbackState = InitializationState.initializing;
      await FlutterDownloader.registerCallback(downloadCallback, step: 1)
          .timeout(const Duration(seconds: 3));
      callbackState = InitializationState.ready;
      initializationState = InitializationState.ready;
    } catch (error) {
      failure = classifyFailure(error);
      initializationState = InitializationState.failed;
      if (pluginState == InitializationState.initializing)
        pluginState = InitializationState.failed;
      if (portState == InitializationState.initializing)
        portState = InitializationState.failed;
      if (callbackState == InitializationState.initializing)
        callbackState = InitializationState.failed;
      _receivePort?.close();
      _receivePort = null;
      IsolateNameServer.removePortNameMapping(port);
    }
    RuntimeDiagnostics.instance.record(RuntimeEvent.download_init, safeSummary);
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
