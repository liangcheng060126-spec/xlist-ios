import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:easy_refresh/easy_refresh.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/pages/homepage/index.dart';
import 'package:xlist/database/entity/index.dart';

class DetailController extends GetxController with FolderOrdering {
  @override
  String get folderOrderScope => FolderOrder.scope(
      serverId, Get.find<UserStorage>().serverUrl.val, '${path}${name}/');

  final userInfo = UserModel().obs; // 用户信息
  final objects = <ObjectModel>[].obs; // Object 数据
  final isFirstLoading = true.obs; // 是否是第一次加载
  final serverId = Get.find<UserStorage>().serverId.val;
  final sortType = Get.find<PreferencesStorage>().sortType.val.obs; // 排序方式
  final layoutType = Get.find<PreferencesStorage>().layoutType.val.obs; // 布局方式

  // 显示预览图
  final isShowPreview = Get.find<PreferencesStorage>().isShowPreview.val.obs;

  // 获取参数
  final String path = Get.arguments['path'];
  final String name = Get.arguments['name'];

  // ScrollController
  final ScrollController scrollController = ScrollController();
  EasyRefreshController easyRefreshController = EasyRefreshController(
    controlFinishRefresh: true,
    controlFinishLoad: true,
  );

  // 目录密码
  String password = '';

  @override
  void onInit() async {
    super.onInit();
    try {
      // 获取目录密码
      final passwordManager = await DatabaseService
          .to.database.passwordManagerDao
          .findPasswordManagerByPath(serverId, '${path}${name}');
      if (isClosed) return;
      if (passwordManager != null && passwordManager.isNotEmpty) {
        password = passwordManager.last.password;
      }

      // 获取用户信息
      try {
        final user = await UserRepository.me();
        if (isClosed) return;
        userInfo.value = user;
      } catch (e) {}
      if (isClosed) return;

      // 加载完成
      await getObjectList();
      if (isClosed) return;
      isFirstLoading.value = false;

      // 绑定进度监听
    } catch (e, stack) {
      if (isClosed) return;
      isFirstLoading.value = false;
      DiagnosticLog.instance.error('directory.init_error', e, stack);
      SmartDialog.showToast('目录加载失败，请返回后重试');
    }
  }

  /// 获取对象列表
  Future<void> getObjectList(
      {bool refresh = false, bool retryAuth = true}) async {
    if (isClosed) return;
    final elapsed = Stopwatch()..start();
    DiagnosticLog.instance.record(
        'directory.load_start', {'source': 'detail', 'refresh': refresh});
    try {
      final response = await ObjectRepository.getList(
        path: '${path}${name}',
        password: password,
        refresh: refresh,
      );
      if (isClosed) return;

      // 未登录, 强制刷新 token
      if (response['code'] == 401 && retryAuth) {
        final server = await DatabaseService.to.database.serverDao
            .findServerById(serverId);
        if (isClosed) return;
        if (server != null) {
          final user = await Get.find<HomepageController>()
              .resetUserToken(server, force: true);
          if (isClosed) return;
          userInfo.value = user;
          await getObjectList(refresh: refresh, retryAuth: false);
          return;
        }
      }

      // 权限校验
      if (response['code'] == 403) {
        final text = await showTextInputDialog(
          context: Get.context!,
          title: 'detail_dialog_password_title'.tr,
          message: 'detail_dialog_password_message'.tr,
          okLabel: 'confirm'.tr,
          cancelLabel: 'cancel'.tr,
          textFields: [
            DialogTextField(hintText: 'detail_dialog_password_hint'.tr),
          ],
        );
        if (isClosed) return;
        if (text == null) {
          Get.back();
          return;
        }

        // 更新本地数据库密码
        await DatabaseService.to.database.passwordManagerDao
            .insertPasswordManager(
          PasswordManagerEntity(
              serverId: serverId, path: '${path}${name}', password: text.first),
        );

        if (isClosed) return;
        password = text.first;
        await getObjectList(refresh: refresh);
        return;
      }

      // 格式化数据
      if (response['code'] != 200) {
        throw Exception(response['message'] ?? 'Failed to list files');
      }
      final data = FsListModel.fromJson(response['data']);

      // 排序
      final _list =
          CommonUtils.sortObjectList(data.content ?? [], sortType.value);

      objects.clear(); // 清空数据
      objects.addAll(applyFolderOrder(_list));
      objects.refresh(); // 刷新数据
      DiagnosticLog.instance.record('directory.loaded', {
        'source': 'detail',
        'count': objects.length,
        'elapsed_ms': elapsed.elapsedMilliseconds
      });
    } catch (e) {
      if (isClosed) return;
      DiagnosticLog.instance.error('directory.error', e, StackTrace.current);
      SmartDialog.showToast(e.toString());
    }
  }

  @override
  void onClose() {
    scrollController.dispose();
    easyRefreshController.dispose();

    // 解绑进度监听
    super.onClose();
  }
}
