import 'package:xlist/helper/diagnostic_share.dart';
import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_downloader/flutter_downloader.dart';

import 'package:xlist/gen/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/pages/setting/download/index.dart';
import 'package:xlist/helper/download_transfer.dart';
import 'package:xlist/components/local_video_thumbnail.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/storages/preferences_storage.dart';

class DownloadPage extends GetView<DownloadController> {
  const DownloadPage({Key? key}) : super(key: key);

  // NavigationBar
  CupertinoNavigationBar _buildNavigationBar() {
    return CupertinoNavigationBar(
      backgroundColor: CommonUtils.backgroundColor,
      border: Border.all(width: 0, color: Colors.transparent),
      leading: CommonUtils.backButton,
      middle: Text('download_manager'.tr),
    );
  }

  /// 构建图标
  Widget _buildIcon(int type, String name,
      {String? uri, int fileSize = 0, int modified = 0}) {
    final size = CommonUtils.isPad ? 60.0 : 130.sp;
    final fallback = Icon(
      FileType.getIcon(type, name),
      size: size,
      color: Get.theme.primaryColor,
    );
    if (uri == null ||
        !Get.find<PreferencesStorage>().isShowPreview.val ||
        !PreviewHelper.isVideo(name) ||
        name.toLowerCase().endsWith('.iso')) return fallback;
    return LocalVideoThumbnail(
        uri: uri,
        name: name,
        fileSize: fileSize,
        modified: modified,
        size: size,
        fallback: fallback);
  }

  /// 列表项
  Widget _buildItem(int index) {
    final task = controller.tasks[index];
    final entity = controller.entities.firstWhereOrNull(
      (e) => e.taskId == task.taskId,
    );
    if (entity == null) return const SizedBox.shrink();
    final transfer = controller.transferFor(task, entity);

    String path = entity.path;
    if (entity.path.endsWith('/')) {
      path = entity.path.substring(0, entity.path.length - 1);
    }

    return CupertinoListSection.insetGrouped(
      backgroundColor: CommonUtils.backgroundColor,
      margin: CommonUtils.isPad
          ? EdgeInsets.symmetric(horizontal: 20).copyWith(bottom: 5)
          : EdgeInsets.symmetric(horizontal: 50.w).copyWith(bottom: 30.h),
      children: [
        Container(
          width: double.infinity,
          child: Slidable(
            startActionPane: task.status == DownloadTaskStatus.complete
                ? ActionPane(
                    motion: ScrollMotion(),
                    children: [
                      SlidableAction(
                        onPressed: (context) => DiagnosticShare.shareXFiles(
                            [XFile(controller.filePath(task, entity))],
                            sharePositionOrigin: sharePositionOrigin(context)),
                        backgroundColor: CupertinoColors.systemBlue,
                        foregroundColor: Colors.white,
                        icon: CupertinoIcons.share,
                        label: 'setting_other_app_open'.tr,
                      )
                    ],
                  )
                : null,
            endActionPane: ActionPane(
              motion: ScrollMotion(),
              children: [
                task.status == DownloadTaskStatus.running
                    ? SlidableAction(
                        onPressed: (context) => controller.pause(task.taskId),
                        backgroundColor: Colors.grey,
                        icon: CupertinoIcons.pause_circle,
                        foregroundColor: Colors.white,
                        label: 'paused'.tr,
                      )
                    : SizedBox(),
                task.status == DownloadTaskStatus.paused
                    ? SlidableAction(
                        onPressed: (context) =>
                            controller.resume(entity.id!, task.taskId),
                        backgroundColor: Get.theme.primaryColor,
                        icon: CupertinoIcons.play_circle,
                        foregroundColor: Colors.white,
                        label: 'resume'.tr,
                      )
                    : SizedBox(),
                SlidableAction(
                  onPressed: (context) =>
                      controller.delete(entity.id!, task.taskId),
                  backgroundColor: Colors.red,
                  icon: CupertinoIcons.delete,
                  label: 'delete'.tr,
                ),
              ],
            ),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => controller.open(task, entity),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  child: Row(
                    children: [
                      _buildIcon(entity.type, entity.name,
                          uri: task.status == DownloadTaskStatus.complete
                              ? Uri.file(
                                      '${task.savedDir}/${task.filename ?? entity.name}')
                                  .toString()
                              : null,
                          fileSize: entity.size,
                          modified: task.timeCreated),
                      SizedBox(width: 20.w),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entity.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Get.textTheme.bodyLarge,
                            ),
                            SizedBox(height: 7.h),
                            Text(
                              path.isNotEmpty ? path : '下载文件',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Get.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 8),
                            DownloadTransferDetails(transfer: transfer),
                          ],
                        ),
                      ),
                    ],
                  )),
            ),
          ),
        ),
      ],
    );
  }

  /// SliverList
  Widget _buildSliverList() {
    if (controller.isFirstLoading.isTrue) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.only(top: 500.h),
          child: CupertinoActivityIndicator(),
        ),
      );
    }

    if (controller.tasks.isEmpty) {
      return SliverToBoxAdapter(
        child: Column(
          children: [
            SizedBox(height: 500.h),
            Assets.images.empty.image(width: 600.r),
            SizedBox(height: 30.h),
            Text('setting_download_empty'.tr, style: Get.textTheme.bodyLarge),
          ],
        ),
      );
    }

    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (BuildContext context, int index) => Obx(() =>
            index < controller.tasks.length
                ? _buildItem(index)
                : const SizedBox.shrink()),
        childCount: controller.tasks.length,
      ),
    );
  }

  // ScrollView
  // Replace to [NestedScrollView]
  Widget _buildCustomScrollView() {
    return CustomScrollView(
      shrinkWrap: false,
      controller: controller.scrollController,
      physics: AlwaysScrollableScrollPhysics(),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: controller.tasks.isNotEmpty
              ? Container(
                  padding: CommonUtils.isPad
                      ? EdgeInsets.only(left: 40, top: 30.h, bottom: 10.h)
                      : EdgeInsets.only(left: 80.w, top: 30.h, bottom: 10.h),
                  child: Obx(
                    () => Text(
                        '${'setting_download_used'.tr} ${CommonUtils.formatFileSize(controller.totalSize.value)}, ${'setting_download_manager_file'.tr}',
                        style: Get.textTheme.bodySmall),
                  ),
                )
              : SizedBox(),
        ),
        Obx(() => _buildSliverList()),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: _buildNavigationBar(),
      backgroundColor: CommonUtils.backgroundColor,
      child: !controller.serviceAvailable
          ? const Center(child: Text('下载服务暂不可用，请前往设置中的诊断日志运行自检。'))
          : Obx(
              () => controller.isFirstLoading.isTrue
                  ? Center(child: CupertinoActivityIndicator())
                  : _buildCustomScrollView(),
            ),
    );
  }
}

class DownloadTransferDetails extends StatelessWidget {
  const DownloadTransferDetails({super.key, required this.transfer});
  final DownloadTransfer transfer;
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(transfer.stateLabel,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: transfer.status == DownloadTaskStatus.failed
                          ? Colors.red
                          : Theme.of(context).primaryColor))),
          if (transfer.speedLabel.isNotEmpty)
            Text(transfer.speedLabel, style: const TextStyle(fontSize: 12)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
                value: transfer.fraction,
                minHeight: 5,
                backgroundColor:
                    Theme.of(context).primaryColor.withOpacity(.12))),
        const SizedBox(height: 5),
        Text(transfer.sizeLabel,
            style: TextStyle(
                fontSize: 12,
                color:
                    Theme.of(context).colorScheme.onSurface.withOpacity(.6))),
      ]);
}
