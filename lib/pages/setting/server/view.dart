import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import 'package:xlist/gen/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/pages/setting/index.dart';
import 'package:xlist/pages/homepage/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/helper/bottom_sheet_helper.dart';
import 'package:xlist/pages/setting/server/index.dart';
import 'package:xlist/components/bottom_sheet/add_server_bottom_sheet.dart';
import 'package:xlist/components/server_export_action.dart';

class ServerPage extends GetView<ServerController> {
  const ServerPage({Key? key, this.embedded = false}) : super(key: key);
  final bool embedded;

  // NavigationBar
  CupertinoNavigationBar _buildNavigationBar() {
    return CupertinoNavigationBar(
      backgroundColor: CommonUtils.backgroundColor,
      border: Border.all(width: 0, color: Colors.transparent),
      transitionBetweenRoutes: !embedded,
      automaticallyImplyLeading: !embedded,
      leading: embedded ? null : CommonUtils.backButton,
      middle: Text('server'.tr),
      trailing: CupertinoButton(
        padding: EdgeInsets.zero,
        alignment: Alignment.centerRight,
        child: Text('setting_server_new'.tr),
        onPressed: _newServer,
      ),
    );
  }

  Future<void> _newServer() async {
    final result =
        await BottomSheetHelper.showBottomSheet(AddServerBottomSheet());

    if (result == null) return;
    if (!(result is ServerEntity)) return;

    // 重置首页信息
    if (controller.serverList.isEmpty) {
      Get.find<UserStorage>().serverId.val = result.id!;
      Get.find<UserStorage>().serverUrl.val = result.url;

      // 重置首页信息
      final _homepageController = Get.find<HomepageController>();
      _homepageController.serverId.value = result.id!;
      await _homepageController.resetUserToken(result);
      _homepageController.getObjectList();

      // 重置设置页面信息
      final _settingController = Get.find<SettingController>();
      _settingController.serverId.value = result.id!;
      _settingController.serverInfo.value = result;

      // 重置服务器信息
      controller.serverId.value = result.id!;
    }
    controller.getServerList();
  }

  Future<void> _showActions() async {
    await showModalBottomSheet<void>(
      context: Get.context!,
      builder: (sheetContext) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
            leading: const Icon(CupertinoIcons.plus),
            title: const Text('新建服务器'),
            onTap: () {
              Navigator.pop(sheetContext);
              _newServer();
            }),
        ListTile(
            leading: const Icon(CupertinoIcons.square_arrow_down),
            title: const Text('导入服务器'),
            onTap: () {
              Navigator.pop(sheetContext);
              controller.importServers();
            }),
        ListTile(
            leading: const Icon(CupertinoIcons.square_arrow_up),
            title: const Text('导出全部服务器'),
            subtitle: const Text('点击复制完整配置 · 长按保存 JSON（含密码）'),
            onTap: () {
              Navigator.pop(sheetContext);
              controller.exportServers();
            },
            onLongPress: () {
              Navigator.pop(sheetContext);
              controller.exportServers(saveJson: true);
            }),
      ])),
    );
  }

  /// 列表项
  Widget _buildItem(int index) {
    final server = controller.serverList[index];
    return CupertinoListSection.insetGrouped(
      backgroundColor: CommonUtils.backgroundColor,
      margin: CommonUtils.isPad
          ? EdgeInsets.symmetric(horizontal: 20, vertical: 5)
          : EdgeInsets.symmetric(horizontal: 50.w, vertical: 15.h),
      children: [
        Container(
          height: CommonUtils.isPad ? 75 : 150.h,
          width: double.infinity,
          child: Slidable(
            endActionPane: ActionPane(
              motion: ScrollMotion(),
              extentRatio: 0.92,
              children: [
                SlidableAction(
                  onPressed: (_) => controller.editServer(server),
                  backgroundColor: Colors.teal,
                  icon: CupertinoIcons.pencil,
                  label: '编辑',
                ),
                ServerExportAction(
                    onCopy: () => controller.exportServers(server: server),
                    onSave: () => controller.exportServers(
                        server: server, saveJson: true)),
                SlidableAction(
                  onPressed: (context) => controller.switchServer(server),
                  backgroundColor: Get.theme.primaryColor,
                  icon: CupertinoIcons.arrow_right_arrow_left,
                  label: 'switch'.tr,
                ),
                SlidableAction(
                  onPressed: (context) => controller.deleteServer(server.id!),
                  backgroundColor: Colors.red,
                  icon: CupertinoIcons.delete,
                  label: 'delete'.tr,
                ),
              ],
            ),
            child: Semantics(
              button: true,
              label: '连接服务器 ${server.url}，长按编辑',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => controller.switchServer(server),
                onLongPress: () => controller.editServer(server),
                child: Row(
                  children: [
                    SizedBox(width: CommonUtils.isPad ? 20 : 50.w),
                    Icon(
                      FontAwesomeIcons.server,
                      size: CommonUtils.navIconSize,
                      color: server.id == controller.serverId.value
                          ? Get.theme.primaryColor
                          : Colors.grey,
                    ),
                    SizedBox(width: CommonUtils.isPad ? 20 : 50.w),
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(height: CommonUtils.isPad ? 15 : 30.h),
                        Text(
                          server.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Get.textTheme.titleMedium,
                        ),
                        SizedBox(height: 5.h),
                        Obx(() => Text(
                              '${server.username} · ${server.id == controller.serverId.value ? '当前服务器，点击重连' : '点击连接'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Get.textTheme.bodySmall,
                            )),
                      ],
                    )),
                    const Icon(CupertinoIcons.chevron_forward, size: 16),
                    SizedBox(width: CommonUtils.isPad ? 20 : 50.w),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildListView() {
    if (controller.serverList.isEmpty) {
      return Center(
        child: Column(
          children: [
            SizedBox(height: 490.h),
            Assets.images.empty.image(width: 700.r),
            SizedBox(height: 30.h),
            Text('no_data'.tr, style: Get.textTheme.bodyMedium),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 110),
      itemCount: controller.serverList.length,
      itemBuilder: (context, index) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          index == 0
              ? Container(
                  padding: CommonUtils.isPad
                      ? EdgeInsets.only(left: 40, top: 30.h, bottom: 10.h)
                      : EdgeInsets.only(left: 80.w, top: 30.h, bottom: 10.h),
                  child: Text(
                    'setting_server_title'.tr,
                    style: Get.textTheme.bodySmall,
                  ),
                )
              : SizedBox(),
          _buildItem(index),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: _buildNavigationBar(),
      backgroundColor: CommonUtils.backgroundColor,
      child: SafeArea(
          top: true,
          bottom: false,
          child: Stack(children: [
            Positioned.fill(
                child: Obx(() => controller.isFirstLoading.isTrue
                    ? const Center(child: CupertinoActivityIndicator())
                    : _buildListView())),
            Positioned(
                right: 24,
                bottom: 24,
                child: SafeArea(
                    top: false,
                    child: Semantics(
                        label: '服务器管理，长按识别剪贴板并导入',
                        button: true,
                        child: Material(
                            color: Get.theme.primaryColor,
                            elevation: 6,
                            shape: const CircleBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                                onTap: _showActions,
                                onLongPress: controller.importFromClipboard,
                                child: const SizedBox(
                                    width: 58,
                                    height: 58,
                                    child: Icon(CupertinoIcons.plus,
                                        color: Colors.white, size: 28))))))),
          ])),
    );
  }
}
