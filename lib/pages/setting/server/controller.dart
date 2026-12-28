import 'package:xlist/helper/diagnostic_share.dart';
import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/common/capability_channel.dart';
import 'package:sqflite/sqflite.dart' as sql;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:xlist/helper/server_backup.dart';
import 'package:get/get.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/models/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:xlist/pages/setting/index.dart';
import 'package:xlist/pages/homepage/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/components/bottom_sheet/add_server_bottom_sheet.dart';
import 'package:xlist/helper/bottom_sheet_helper.dart';

class ServerController extends GetxController {
  final serverList = <ServerEntity>[].obs;
  final isFirstLoading = true.obs; // 是否是第一次加载
  final serverId = Get.find<UserStorage>().serverId.val.obs;
  final _homepageController = Get.find<HomepageController>();
  final _settingController = Get.find<SettingController>();

  @override
  void onInit() async {
    super.onInit();

    // 获取服务器信息
    serverList.value =
        await DatabaseService.to.database.serverDao.findAllServer();

    // 加载完成
    isFirstLoading.value = false;
  }

  /// 获取服务器列表
  Future<void> getServerList() async {
    serverList.value =
        await DatabaseService.to.database.serverDao.findAllServer();
  }

  bool _transferring = false;
  bool _editing = false;

  Future<void> editServer(ServerEntity server) async {
    if (_editing) return;
    _editing = true;
    try {
      final result = await BottomSheetHelper.showBottomSheet(
          AddServerBottomSheet(server: server));
      if (result is! ServerEditResult) return;
      await getServerList();
      final user = Get.find<UserStorage>();
      if (user.serverId.val != result.server.id) return;

      // Reuse the session validated by the editor, including a completed OTP.
      user.serverUrl.val = result.server.url;
      user.token.val = result.token;
      user.id.val = result.user.id.toString();
      _homepageController.userInfo.value = result.user;
      _homepageController.objects.clear();
      _settingController.serverInfo.value = result.server;
      await _homepageController.getObjectList();
    } catch (_) {
      SmartDialog.showToast('无法刷新服务器信息，请重新连接');
    } finally {
      _editing = false;
    }
  }

  Future<void> exportServers(
      {ServerEntity? server, bool saveJson = false}) async {
    if (_transferring) return;
    _transferring = true;
    try {
      final servers = server == null
          ? await DatabaseService.to.database.serverDao.findAllServer()
          : [server];
      if (servers.isEmpty) {
        SmartDialog.showToast('没有可导出的服务器');
        return;
      }
      if (!saveJson) {
        await Clipboard.setData(ClipboardData(
            text:
                ServerBackup.encodeClipboard(servers, includePasswords: true)));
        SmartDialog.showToast('已复制 ${servers.length} 个服务器的完整配置（含密码）');
      } else {
        final text = ServerBackup.encode(servers, includePasswords: true);
        ServerBackup.decode(text);
        final fileName =
            'xlist-servers-${DateTime.now().millisecondsSinceEpoch}.json';
        if (supportsAndroidChannel(PlatformCapability.serverBackup)) {
          final saved = await const CapabilityMethodChannel('io.xlist/server_backup')
              .invokeMethod<bool>(
                  'saveJson', {'content': text, 'fileName': fileName});
          if (saved == true) SmartDialog.showToast('JSON 配置已保存（含密码）');
          return;
        }
        final directory = await getTemporaryDirectory();
        final file = File('${directory.path}/$fileName');
        await file.writeAsString(text, flush: true);
        await DiagnosticShare.shareXFiles(
            [XFile(file.path, mimeType: 'application/json')],
            subject: 'Xlist 服务器配置',
            sharePositionOrigin: sharePositionOrigin(Get.context));
      }
    } on FormatException catch (e) {
      SmartDialog.showToast(e.message);
    } catch (_) {
      SmartDialog.showToast('导出失败，请重试');
    } finally {
      _transferring = false;
    }
  }

  Future<void> importFromClipboard() async {
    if (_transferring) return;
    _transferring = true;
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
      if (text.trim().isEmpty) {
        SmartDialog.showToast('剪贴板为空，请先复制服务器配置');
        return;
      }
      final servers = ServerBackup.decodeClipboard(text);
      final preview = servers
          .take(5)
          .map((s) => '${s.url}\n账号：${s.username.isEmpty ? '匿名' : s.username}')
          .join('\n\n');
      final confirmed = await showOkCancelAlertDialog(
          context: Get.context!,
          title: '导入服务器配置？',
          message:
              '识别到 ${servers.length} 个服务器：\n\n$preview${servers.length > 5 ? '\n\n…' : ''}\n\n确认后保存配置，重复项会跳过；点击服务器可连接。',
          okLabel: '导入',
          cancelLabel: '取消');
      if (confirmed == OkCancelResult.ok) await _importDecoded(servers);
    } on FormatException catch (e) {
      SmartDialog.showToast(e.message);
    } catch (_) {
      SmartDialog.showToast('无法读取或导入剪贴板，请使用加号菜单手动粘贴');
    } finally {
      _transferring = false;
    }
  }

  Future<void> importServers() async {
    if (_transferring) return;
    _transferring = true;
    try {
      final source = await showModalActionSheet<String>(
          context: Get.context!,
          title: '导入服务器',
          cancelLabel: 'cancel'.tr,
          actions: [
            const SheetAction(key: 'paste', label: '粘贴编码信息或 JSON'),
            const SheetAction(key: 'file', label: '选择 JSON 文件'),
          ]);
      if (source == null) return;
      List<ServerEntity> servers;
      if (source == 'paste') {
        // Clipboard is read only after an explicit user action. The editable
        // preview also lets the user paste manually when system access fails.
        String initial = '';
        try {
          initial = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
          if (initial.length > 2800000) initial = '';
        } catch (_) {}
        final input = await showTextInputDialog(
            context: Get.context!,
            title: '粘贴服务器配置',
            message: '支持 Xlist 编码信息和 JSON；导入后点击服务器即可连接。',
            okLabel: '导入',
            cancelLabel: 'cancel'.tr,
            textFields: [
              DialogTextField(
                  initialText: initial,
                  hintText: 'xlist://servers/v1/… 或 JSON 配置',
                  maxLines: 5)
            ]);
        if (input == null || input.isEmpty) return;
        servers = ServerBackup.decodeClipboard(input.first);
      } else {
        final picked = await FilePicker.platform.pickFiles(
            type: FileType.custom, allowedExtensions: ['json'], withData: true);
        if (picked == null) return;
        final selected = picked.files.single;
        if (selected.size > ServerBackup.maxBytes)
          throw const FormatException('配置文件不能超过 2 MB');
        final bytes =
            selected.bytes ?? await File(selected.path!).readAsBytes();
        servers = ServerBackup.decode(utf8.decode(bytes));
      }
      await _importDecoded(servers);
    } on FormatException catch (e) {
      SmartDialog.showToast(e.message);
    } catch (_) {
      SmartDialog.showToast('导入失败，请检查配置内容');
    } finally {
      _transferring = false;
    }
  }

  Future<void> _importDecoded(List<ServerEntity> servers) async {
    final existing =
        await DatabaseService.to.database.serverDao.findAllServer();
    final known = existing.map(ServerBackup.identity).toSet();
    final additions =
        servers.where((s) => known.add(ServerBackup.identity(s))).toList();
    await (DatabaseService.to.database.database as sql.Database)
        .transaction((transaction) async {
      for (final s in additions) {
        await transaction.insert('server', {
          'url': s.url,
          'type': s.type,
          'username': s.username,
          'password': s.password
        });
      }
    });
    await getServerList();
    SmartDialog.showToast(
        '导入 ${additions.length} 个，跳过重复 ${servers.length - additions.length} 个。点击服务器即可连接。');
  }

  /// 切换服务器
  void switchServer(ServerEntity server) async {
    final ok = await showOkCancelAlertDialog(
      context: Get.context!,
      title: 'dialog_prompt_title'.tr,
      message: 'dialog_switch_message'.tr,
      okLabel: 'confirm'.tr,
      cancelLabel: 'cancel'.tr,
    );
    if (ok != OkCancelResult.ok) return;

    // 本地用户信息
    final userStorage = Get.find<UserStorage>();

    // 获取当前服务器信息
    final token = userStorage.token.val;
    final serverId = userStorage.serverId.val;
    final serverUrl = userStorage.serverUrl.val;

    try {
      SmartDialog.showLoading();
      _homepageController.stopFolderDragMode();
      userStorage.token.val = '';
      userStorage.serverId.val = server.id!;
      userStorage.serverUrl.val = server.url;

      // 重置首页信息
      _homepageController.serverId.value = server.id!;

      // 用户信息
      final userInfo =
          await _homepageController.resetUserToken(server, force: true);
      if (userInfo.id == null) throw 'toast_get_user_info_fail'.tr;

      final savedPassword = await DatabaseService.to.database.passwordManagerDao
          .findPasswordManagerByPath(server.id!, '/');
      _homepageController.password =
          savedPassword?.isNotEmpty == true ? savedPassword!.last.password : '';
      _homepageController.objects.clear();
      _homepageController.getObjectList();
      this.serverId.value = server.id!;
      _homepageController.tabIndex.value =
          _homepageController.navigationTabs.contains(0)
              ? 0
              : _homepageController.navigationTabs.first;
      Get.until((route) => Get.currentRoute == Routes.HOMEPAGE);

      // 重置设置页面信息
      _settingController.serverId.value = server.id!;
      _settingController.serverInfo.value = server;

      SmartDialog.dismiss();
      SmartDialog.showToast('toast_switch_success'.tr);
    } catch (e) {
      userStorage.token.val = token;
      userStorage.serverId.val = serverId;
      userStorage.serverUrl.val = serverUrl;
      _homepageController.serverId.value = serverId;
      SmartDialog.dismiss();
      SmartDialog.showToast(e.toString());
    }
  }

  /// 删除服务器
  void deleteServer(int id) async {
    final ok = await showOkCancelAlertDialog(
      context: Get.context!,
      title: 'dialog_prompt_title'.tr,
      message: 'dialog_remove_message'.tr,
      okLabel: 'confirm'.tr,
      cancelLabel: 'cancel'.tr,
    );
    if (ok != OkCancelResult.ok) return;

    // 删除数据
    await DatabaseService.to.database.serverDao.deleteServerById(id);
    await DatabaseService.to.database.recentDao.deleteRecentByServerId(id);
    await DatabaseService.to.database.progressDao.deleteProgressByServerId(id);
    await DatabaseService.to.database.passwordManagerDao
        .deletePasswordManagerByServerId(id);

    // 删除本地数据
    if (serverId.value == id) {
      Get.find<UserStorage>().id.val = '';
      Get.find<UserStorage>().token.val = '';
      Get.find<UserStorage>().serverId.val = 0;
      Get.find<UserStorage>().serverUrl.val = '';
      serverId.value = 0;
    }

    // 如果删除的是当前服务器
    if (_homepageController.serverId.value == id) {
      _homepageController.serverId.value = 0;
      _homepageController.userInfo.value = UserModel();
      _homepageController.objects.clear();
    }

    // 设置页面
    if (_settingController.serverId.value == id) {
      _settingController.serverId.value = 0;
      _settingController.serverInfo.value =
          ServerEntity(url: '', type: 0, username: '', password: '');
    }

    getServerList();
  }
}
