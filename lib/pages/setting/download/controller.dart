import 'package:xlist/helper/diagnostic_share.dart';
import 'dart:async';
import 'dart:io';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/helper/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/helper/local_media_playback.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/helper/download_transfer.dart';
import 'package:xlist/services/diagnostic_log.dart';

class DownloadController extends GetxController with WidgetsBindingObserver {
  final entities = <DownloadEntity>[].obs; // 下载列表
  final tasks = <DownloadTask>[].obs; // 任务列表
  final isFirstLoading = true.obs; // 是否是第一次加载
  final totalSize = 0.obs; // 总大小
  final transfers = <String, DownloadTransfer>{}.obs;
  final _meter = DownloadTransferMeter();
  final _clock = Stopwatch()..start();
  final _versions = <String, int>{};
  Timer? _timer;
  StreamSubscription<DownloadUpdate>? _subscription;
  bool get serviceAvailable => Get.isRegistered<DownloadService>() && DownloadService.to.available;
  bool _sampling = false;
  bool _foreground = true;
  int _ticks = 0;

  // ScrollController
  final ScrollController scrollController = ScrollController();

  @override
  void onInit() async {
    super.onInit();

    WidgetsBinding.instance.addObserver(this);
    if (!serviceAvailable) { isFirstLoading.value = false; return; }
    _subscription = DownloadService.to.updates.listen((event) {
      if (!isClosed)
        updateDownloadStatus(
            event.id, DownloadTaskStatus.fromInt(event.status), event.progress);
    });
    await sample(refreshTasks: true);
    if (!isClosed) {
      isFirstLoading.value = false;
      if (_foreground) _startSampling();
    }
  }

  Future<void> pause(String taskId) async {
    if (serviceAvailable) await FlutterDownloader.pause(taskId: taskId);
  }

  void _startSampling() {
    if (!serviceAvailable) return;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1),
        (_) => sample(refreshTasks: ++_ticks % 3 == 0));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _timer?.cancel();
      _meter.reset();
    } else if (state == AppLifecycleState.resumed && !isClosed) {
      _foreground = true;
      sample(refreshTasks: true);
      _startSampling();
    }
  }

  String filePath(DownloadTask task, DownloadEntity entity) =>
      p.join(task.savedDir, task.filename ?? entity.name);

  DownloadTransfer transferFor(DownloadTask task, DownloadEntity entity) =>
      transfers[task.taskId] ??
      DownloadTransfer(
          status: task.status,
          progress: task.progress,
          totalBytes: entity.size);

  Future<void> sample({bool refreshTasks = false}) async {
    if (!serviceAvailable || _sampling || isClosed || !_foreground) return;
    _sampling = true;
    try {
      if (refreshTasks) {
        final versions = Map<String, int>.from(_versions);
        final loaded = await FlutterDownloader.loadTasks() ?? [];
        final stored =
            await DatabaseService.to.database.downloadDao.findAllDownload();
        if (isClosed || !_foreground) return;
        final current = {for (final task in tasks) task.taskId: task};
        entities.assignAll(stored);
        final ids = stored.map((e) => e.taskId).toSet();
        tasks.assignAll(loaded.reversed
            .where((t) => ids.contains(t.taskId))
            .map((task) => _versions[task.taskId] != versions[task.taskId] &&
                    current.containsKey(task.taskId)
                ? current[task.taskId]!
                : task));
      }
      final byId = {for (final entity in entities) entity.taskId: entity};
      final snapshot = tasks.toList();
      final next = <String, DownloadTransfer>{};
      for (final task in snapshot) {
        final entity = byId[task.taskId];
        if (entity == null) continue;
        int? bytes;
        try {
          final file = File(filePath(task, entity));
          bytes = await file.exists() ? await file.length() : 0;
        } on FileSystemException {
          bytes = null;
        }
        if (isClosed || !_foreground) return;
        final latest = tasks.firstWhereOrNull((t) => t.taskId == task.taskId);
        if (latest == null) continue;
        next[task.taskId] = _meter.sample(
            id: task.taskId,
            status: latest.status,
            progress: latest.progress,
            totalBytes: entity.size,
            receivedBytes: bytes,
            timestampMicros: _clock.elapsedMicroseconds);
      }
      if (isClosed) return;
      transfers.assignAll(next);
      _meter.retain(next.keys.toSet());
      resetTotalSize();
      if (refreshTasks)
        DiagnosticLog.instance.record('downloads.snapshot', {
          'tasks': tasks.length,
          'running':
              tasks.where((t) => t.status == DownloadTaskStatus.running).length,
          'received_bytes': totalSize.value,
          'bytes_per_second': transfers.values
              .fold<double>(0, (sum, t) => sum + (t.bytesPerSecond ?? 0)),
        });
    } catch (error, stack) {
      DiagnosticLog.instance.error('downloads.sample_error', error, stack);
    } finally {
      _sampling = false;
    }
  }

  /// 重新获取总大小
  void resetTotalSize() {
    totalSize.value =
        transfers.values.fold<int>(0, (sum, t) => sum + (t.receivedBytes ?? 0));
  }

  /// 更新下载状态
  /// [id] 任务 id
  /// [status] 下载状态
  /// [progress] 下载进度
  void updateDownloadStatus(
    String id,
    DownloadTaskStatus status,
    int progress,
  ) {
    final index = tasks.indexWhere((t) => t.taskId == id);
    if (index < 0) return;
    _versions[id] = (_versions[id] ?? 0) + 1;
    final task = tasks[index];
    tasks[index] = DownloadTask(
      taskId: id,
      status: status,
      progress: progress,
      url: task.url,
      filename: task.filename,
      savedDir: task.savedDir,
      timeCreated: task.timeCreated,
      allowCellular: task.allowCellular,
    );

    // 刷新数据
    tasks.refresh();
    final transfer = transfers[id];
    if (transfer != null)
      transfers[id] = DownloadTransfer(
          status: status,
          progress: progress,
          totalBytes: transfer.totalBytes,
          receivedBytes: transfer.receivedBytes,
          bytesPerSecond: status == DownloadTaskStatus.running
              ? transfer.bytesPerSecond
              : null);
  }

  /// 打开文件
  /// [task] 任务
  /// [entity] 下载实体
  void open(DownloadTask task, DownloadEntity entity) async {
    if (!serviceAvailable) return;
    if (task.status != DownloadTaskStatus.complete) {
      SmartDialog.showToast('toast_download_unfinished'.tr);
      return;
    }

    // 允许播放的视频 & 音频
    if (!await File(filePath(task, entity)).exists()) {
      SmartDialog.showToast('本地文件不存在，可能已移动或删除');
      return;
    }

    final _arguments = {
      'name': entity.name,
      'path': entity.path,
      'serverId': entity.serverId,
      'downloadId': entity.id,
      'file': filePath(task, entity),
      'objects': [
        ObjectModel.fromJson({
          'name': entity.name,
          'type': entity.type,
          'is_dir': false,
          'size': entity.size,
        }),
      ],
    };

    if (PreviewHelper.isVideo(entity.name)) {
      await LocalMediaPlayback.openDownloaded(
          video: true, arguments: _arguments);
      return;
    }

    if (PreviewHelper.isAudio(entity.name)) {
      await LocalMediaPlayback.openDownloaded(
          video: false, arguments: _arguments);
      return;
    }

    // 打开文件
    if (!await FlutterDownloader.open(taskId: task.taskId)) {
      await DiagnosticShare.shareXFiles([XFile(filePath(task, entity))],
          sharePositionOrigin: sharePositionOrigin(Get.context));
    }
  }

  /// 恢复下载
  /// [id] 下载 id
  /// [taskId] 任务 id
  Future<void> resume(int id, String taskId) async {
    if (!serviceAvailable) return;
    // Keep metadata before awaiting native resume: periodic reconciliation can
    // temporarily remove the old task ID once native has replaced it.
    final task = tasks.firstWhereOrNull((t) => t.taskId == taskId);
    final entity = entities.firstWhereOrNull((e) => e.id == id);
    if (task == null || entity == null) return;
    final newTaskId = await FlutterDownloader.resume(taskId: taskId);
    if (newTaskId == null || isClosed) return;

    // 更新任务
    final index = tasks.indexWhere((t) => t.taskId == taskId);
    final updatedTask = DownloadTask(
      taskId: newTaskId,
      status: DownloadTaskStatus.enqueued,
      progress: task.progress,
      url: task.url,
      filename: task.filename,
      savedDir: task.savedDir,
      timeCreated: task.timeCreated,
      allowCellular: task.allowCellular,
    );
    if (index < 0) {
      tasks.insert(0, updatedTask);
    } else {
      tasks[index] = updatedTask;
    }

    // 更新数据库
    final downloadIndex = entities.indexWhere((e) => e.id == id);
    final updatedEntity = DownloadEntity(
      id: id,
      taskId: newTaskId,
      serverId: entity.serverId,
      type: entity.type,
      path: entity.path,
      name: entity.name,
      size: entity.size,
    );
    if (downloadIndex < 0) {
      entities.add(updatedEntity);
    } else {
      entities[downloadIndex] = updatedEntity;
    }
    await DatabaseService.to.database.downloadDao.updateDownload(
      updatedEntity,
    );
    transfers.remove(taskId);
    _versions[newTaskId] = (_versions[newTaskId] ?? 0) + 1;
    await sample(refreshTasks: true);
  }

  /// 删除下载
  /// [id] 下载 id
  /// [taskId] 任务 id
  void delete(int id, String taskId) async {
    if (!serviceAvailable) return;
    final ok = await showOkCancelAlertDialog(
      context: Get.context!,
      title: 'dialog_prompt_title'.tr,
      message: 'dialog_remove_message'.tr,
      okLabel: 'confirm'.tr,
      cancelLabel: 'cancel'.tr,
    );
    if (ok != OkCancelResult.ok) return;

    SmartDialog.showLoading();
    await FlutterDownloader.cancel(taskId: taskId);
    await DatabaseService.to.database.downloadDao.deleteDownloadById(id);
    await FlutterDownloader.remove(taskId: taskId, shouldDeleteContent: true);
    entities.removeWhere((element) => element.id == id);
    tasks.removeWhere((element) => element.taskId == taskId);
    transfers.remove(taskId);
    resetTotalSize();

    SmartDialog.dismiss();
    SmartDialog.showToast('toast_remove_success'.tr);
  }

  @override
  void onClose() {
    _timer?.cancel();
    _subscription?.cancel();
    _clock.stop();
    WidgetsBinding.instance.removeObserver(this);
    scrollController.dispose();
    super.onClose();
  }
}
