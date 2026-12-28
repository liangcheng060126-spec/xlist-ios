import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:image_gallery_saver/image_gallery_saver.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/helper/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/common.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

class DownloadHelper {
  static String passwordDirectoryKey(String path) {
    final key = path.replaceAll(RegExp(r'/+$'), '');
    return key.isEmpty ? '/' : key;
  }

  /// 保存文件
  /// [path] 文件路径
  /// [name] 文件名
  /// [type] 文件类型
  static file(String path, String name, int type, int size) async {
    if (type != FileType.IMAGE &&
        (!Get.isRegistered<DownloadService>() || !DownloadService.to.available)) {
      RuntimeDiagnostics.instance.record(RuntimeEvent.capability_blocked_attempt);
      SmartDialog.showToast('下载服务暂不可用，请查看诊断日志');
      return;
    }
    bool isStorage = await checkPermissionStorage();
    if (!isStorage) {
      SmartDialog.showToast('toast_no_storage_permission'.tr);
      return;
    }

    // 当前服务器 id
    final serverId = Get.find<UserStorage>().serverId.val;

    // 检查是否已经在下载列表中
    final download = await DatabaseService.to.database.downloadDao
        .findDownloadByServerIdAndPath(serverId, path, name);
    if (download != null) {
      SmartDialog.showToast('toast_download_exist'.tr);
      return;
    }

    // 获取下载地址
    try {
      SmartDialog.showLoading();
      final object = await getDownloadUrl(path, name);

      // 校验下载地址
      if (object.rawUrl == null || object.rawUrl!.isEmpty) {
        SmartDialog.dismiss();
        SmartDialog.showToast('toast_get_download_url_fail'.tr);
        return;
      }

      // 图片类型单独处理
      if (type == FileType.IMAGE) {
        final response = await DioService.to.dio.get(
          object.rawUrl!,
          options: Options(
            responseType: ResponseType.bytes,
            headers: DriverHelper.getHeaders(object.provider, object.rawUrl),
          ),
        );

        final result = await ImageGallerySaver.saveImage(
          Uint8List.fromList(response.data),
        );

        SmartDialog.dismiss();
        RuntimeDiagnostics.instance.record(RuntimeEvent.image_save, {'status': result['isSuccess'] == true ? 'success' : 'failed'});
        if (result['isSuccess'] == false) throw 'toast_save_image_fail'.tr;
        SmartDialog.showToast('toast_save_success'.tr);
        return;
      }

      // 添加到下载列表
      final taskId = await FlutterDownloader.enqueue(
        url: object.rawUrl ?? '',
        headers: DriverHelper.getHeaders(object.provider, object.rawUrl),
        savedDir: await getDownloadPath(path),
        fileName: name,
        showNotification: false,
      );

      // 添加到数据库
      RuntimeDiagnostics.instance.record(RuntimeEvent.download_enqueued, {'status': taskId == null ? 'failed' : 'success'});
      if (taskId == null) throw StateError('Unable to enqueue download');
      await DatabaseService.to.database.downloadDao.insertDownload(
        DownloadEntity(
          serverId: serverId,
          path: path,
          name: name,
          taskId: taskId,
          type: type,
          size: size,
        ),
      );

      SmartDialog.showToast('toast_download_add_success'.tr);
      SmartDialog.dismiss();
    } catch (e) {
      SmartDialog.dismiss();
      SmartDialog.showToast('toast_download_fail'.tr);
      return;
    }
  }

  static Future<String> directoryPassword(int serverId, String path) async {
    // 获取目录密码
    final directoryKey = passwordDirectoryKey(path);
    var passwordManager = await DatabaseService.to.database.passwordManagerDao
        .findPasswordManagerByPath(serverId, directoryKey);
    if ((passwordManager == null || passwordManager.isEmpty) &&
        directoryKey != path) {
      passwordManager = await DatabaseService.to.database.passwordManagerDao
          .findPasswordManagerByPath(serverId, path);
    }
    return passwordManager != null && passwordManager.isNotEmpty
        ? passwordManager.last.password
        : '';
  }

  /// 获取下载地址
  static Future<ObjectModel> getDownloadUrl(String path, String name) async {
    final serverId = Get.find<UserStorage>().serverId.val;
    final password = await directoryPassword(serverId, path);
    if (Get.find<UserStorage>().serverId.val != serverId) {
      throw StateError('服务器已切换');
    }
    // 请求服务器获取下载地址
    final object = await ObjectRepository.get(
      path: '${path.endsWith('/') ? path : '$path/'}$name',
      password: password,
    );

    return object;
  }

  /// 检查存储权限
  static Future<bool> checkPermissionStorage() async {
    // Downloads go to the application's sandbox; Photos has its own permission.
    if (capabilityProfile == CapabilityProfile.ios) return true;
    // Android 12 以上不需要申请存储权限
    if (GetPlatform.isAndroid &&
        DeviceInfoService.to.androidInfo.version.sdkInt >= 33) {
      return true;
    }

    // 检查存储权限
    var status = await Permission.storage.status;
    if (!status.isGranted) {
      status = await Permission.storage.request();
      if (status.isGranted) {
        return true;
      }
    } else {
      return true;
    }
    return false;
  }

  /// 获取下载目录
  static Future<String> getDownloadPath(String path) async {
    final directory = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : await getApplicationDocumentsDirectory();
    String p = directory!.path + '/Downloads' + path;

    // 如果目录不存在则创建
    final savedDir = Directory(p);
    bool hasExisted = await savedDir.exists();
    if (!hasExisted) await savedDir.create(recursive: true);
    return p;
  }
}
