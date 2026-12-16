import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:get/get.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/download_dao.dart';
import 'package:xlist/database/entity/download_entity.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/download_service.dart';
import 'package:xlist/pages/setting/download/controller.dart';

class _Dao extends Fake implements DownloadDao {
  _Dao(this.entity);
  DownloadEntity entity;
  @override
  Future<List<DownloadEntity>> findAllDownload() async => [entity];
  @override
  Future<int> updateDownload(DownloadEntity updated) async {
    entity = updated;
    return 1;
  }
}

class _Db extends Fake implements XlistDatabase {
  _Db(this.downloadDao);
  @override
  final DownloadDao downloadDao;
}

class _Database extends DatabaseService {
  _Database(this._db);
  final XlistDatabase _db;
  @override
  XlistDatabase get database => _db;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'global receiver survives page disposal and disk progress refreshes before percent changes',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-download-test-');
    final file = File('${directory.path}/actual.bin');
    await file.writeAsBytes(List.filled(100, 0));
    final methods = <MethodCall>[];
    var taskId = 'task';
    late DownloadController controller;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vn.hunghd/downloader'),
            (call) async {
      methods.add(call);
      if (call.method == 'loadTasks')
        return [
          {
            'task_id': taskId,
            'status': 2,
            'progress': 1,
            'url': 'https://unused.invalid/file',
            'file_name': 'actual.bin',
            'saved_dir': directory.path,
            'time_created': 0,
            'allow_cellular': true
          }
        ];
      if (call.method == 'resume') {
        // Reproduce a poll completing while native replaces the task ID.
        controller.tasks.clear();
        controller.entities.clear();
        taskId = 'resumed';
        return taskId;
      }
      return null;
    });
    Get.testMode = true;
    final service = await DownloadService().init();
    Get.put<DownloadService>(service);
    Get.put<DatabaseService>(_Database(_Db(_Dao(DownloadEntity(
        id: 1,
        taskId: 'task',
        serverId: 1,
        type: 0,
        path: '/',
        name: 'display.bin',
        size: 10000)))));
    final watcher = <DownloadUpdate>[];
    final subscription = service.updates.listen(watcher.add);
    controller = Get.put(DownloadController());
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (controller.isFirstLoading.value &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.isFirstLoading.value, isFalse);
      expect(controller.transfers['task']!.receivedBytes, 100);
      await file.writeAsBytes(List.filled(140, 0));
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(controller.transfers['task']!.receivedBytes, 140);
      expect(controller.transfers['task']!.bytesPerSecond, greaterThan(0));
      expect(controller.totalSize.value, 140);
      downloadCallback('task', 6, 1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.tasks.single.status, DownloadTaskStatus.paused);
      expect(controller.transfers['task']!.speedLabel, isEmpty);
      await controller.resume(1, 'task');
      expect(controller.entities.single.taskId, 'resumed');
      expect(controller.tasks.single.taskId, 'resumed');
      await Get.delete<DownloadController>();
      downloadCallback('task', 2, 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(watcher, hasLength(2));
      expect(methods.where((call) => call.method == 'registerCallback'),
          hasLength(1));
      expect(
          (methods
                  .firstWhere((call) => call.method == 'registerCallback')
                  .arguments as List)
              .last,
          1);
    } finally {
      await Get.delete<DownloadController>();
      await subscription.cancel();
      Get.reset();
      await directory.delete(recursive: true);
    }
  });
}
