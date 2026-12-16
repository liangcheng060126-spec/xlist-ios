import 'package:get/get.dart';
import 'package:xlist/components/file_browser_scroll_physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:easy_refresh/easy_refresh.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/components/index.dart';
import 'package:xlist/pages/detail/index.dart';
import 'package:xlist/components/folder_drag_mode_surface.dart';

class DetailPage extends StatefulWidget {
  final String? tag;
  final String? previousPageTitle;

  /// 构造函数
  const DetailPage({Key? key, this.tag, this.previousPageTitle})
      : super(key: key);

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  static int _nextRouteId = 0;
  late final String tag;
  late final DetailController controller;

  @override
  void initState() {
    super.initState();
    // A path can be opened again while its previous route is animating out.
    // Keep each route's controller alive until its widgets have unmounted.
    tag = '${widget.tag ?? 'detail'}#${_nextRouteId++}';
    controller = Get.put(DetailController(), tag: tag, permanent: true);
  }

  @override
  void dispose() {
    Get.delete<DetailController>(tag: tag, force: true);
    super.dispose();
  }

  // NavigationBar
  CupertinoNavigationBar _buildNavigationBar() {
    return CupertinoNavigationBar(
      backgroundColor: Get.theme.scaffoldBackgroundColor,
      border: Border.all(width: 0, color: Colors.transparent),
      leading: Obx(() => controller.isFolderDragMode.value
          ? CupertinoButton(
              padding: EdgeInsets.zero,
              onPressed: controller.stopFolderDragMode,
              child: const Text('完成'))
          : CommonUtils.backButton),
      middle: Text(
        controller.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Obx(
        () => ButtonHelper.createPullDownButton(
          controller: controller,
          path: '${controller.path}${controller.name}',
          source: PageSource.DETAIL,
          pageTag: tag,
        ),
      ),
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

    return controller.layoutType.value == LayoutType.GRID
        ? ObjectGridComponent(
            tag: tag,
            source: PageSource.DETAIL,
            userInfo: controller.userInfo.value,
            path: '${controller.path}${controller.name}/',
            objects: controller.objects.toList(),
            isShowPreview: controller.isShowPreview.value,
            folderOrderScope: controller.folderOrderScope,
            onFolderMove: controller.reorderFolders,
            dragMode: controller.isFolderDragMode.value,
          )
        : ObjectListComponent(
            tag: tag,
            source: PageSource.DETAIL,
            userInfo: controller.userInfo.value,
            path: '${controller.path}${controller.name}/',
            objects: controller.objects.toList(),
            isShowPreview: controller.isShowPreview.value,
            folderOrderScope: controller.folderOrderScope,
            onFolderMove: controller.reorderFolders,
            dragMode: controller.isFolderDragMode.value,
          );
  }

  // ScrollView
  // Replace to [NestedScrollView]
  Widget _buildCustomScrollView() {
    return CustomScrollView(
      shrinkWrap: false,
      physics: const FileBrowserScrollPhysics(),
      cacheExtent: FileBrowserScrollPhysics.cacheExtent,
      controller: controller.scrollController,
      slivers: <Widget>[
        HeaderLocator.sliver(),
        SliverPadding(
          padding: EdgeInsets.symmetric(
              horizontal: CommonUtils.isPad ? 20 : 50.r, vertical: 30.r),
          sliver: SliverToBoxAdapter(
            child: DragInteractionBlocker(
                child: SearchComponent(
              path: '${controller.path}${controller.name}',
            )),
          ),
        ),
        SliverPadding(
          padding:
              EdgeInsets.symmetric(horizontal: CommonUtils.isPad ? 15 : 30.r),
          sliver: Obx(() => _buildSliverList()),
        ),
        FooterLocator.sliver(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: _buildNavigationBar(),
      child: SafeArea(
        child: Obx(() => FolderDragModeSurface(
            active: controller.isFolderDragMode.value,
            onActivate: controller.startFolderDragMode,
            onDone: controller.stopFolderDragMode,
            child: EasyRefresh(
              controller: controller.easyRefreshController,
              header: CupertinoHeader(
                  position: IndicatorPosition.locator, safeArea: false),
              footer: CupertinoFooter(position: IndicatorPosition.locator),
              onRefresh: () async {
                await HapticFeedback.selectionClick();
                if (!mounted) return;
                await controller.getObjectList();
                if (!mounted) return;
                controller.easyRefreshController.finishRefresh();
                controller.easyRefreshController.resetFooter();
              },
              child: _buildCustomScrollView(),
            ))),
      ),
    );
  }
}
