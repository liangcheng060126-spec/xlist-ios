import 'package:xlist/components/favorite_shortcut.dart';
import 'package:xlist/components/local_files_shortcut.dart';
import 'package:xlist/components/folder_drag_mode_surface.dart';
import 'package:xlist/pages/homepage/favorites_tab.dart';
import 'package:xlist/pages/setting/navigation_page.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:get/get.dart';
import 'package:xlist/components/file_browser_scroll_physics.dart';
import 'package:xlist/components/main_tab_scaffold.dart';
import 'package:xlist/pages/setting/view.dart';
import 'package:xlist/pages/setting/controller.dart';
import 'package:xlist/pages/setting/server/view.dart';
import 'package:xlist/pages/setting/server/controller.dart';
import 'package:xlist/pages/homepage/playlist_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:easy_refresh/easy_refresh.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/components/index.dart';
import 'package:xlist/pages/homepage/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/services/browser_service.dart';

class Homepage extends GetView<HomepageController> {
  const Homepage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => Obx(() {
        final currentTab = controller.tabIndex.value;
        final currentServer = controller.serverId.value;
        return MainTabScaffold(
            currentIndex: currentTab,
            tabIds: controller.navigationTabs.toList(),
            onCustomize: () => Get.to(() => const NavigationSettingsPage()),
            onChanged: (index) {
              if (index != 0) controller.stopFolderDragMode();
              controller.tabIndex.value = index;
              if (index == 1) Get.find<ServerController>().getServerList();
            },
            builders: [
              () => const HomeFilesPage(),
              () => const ServerPage(embedded: true),
              () => PlaylistPage(active: currentTab == 2),
              () => const SettingPage(embedded: true),
              () => FavoritesTab(
                  key: ValueKey(currentServer), active: currentTab == 4),
            ]);
      });
}

class HomeFilesPage extends GetView<HomepageController> {
  const HomeFilesPage({Key? key}) : super(key: key);

  /// NavigationBar
  Widget _buildSliverNavigationBar() {
    return CupertinoSliverNavigationBar(
      backgroundColor:
          Get.isDarkMode ? Color.fromARGB(255, 18, 18, 18) : Colors.white,
      border: Border.all(width: 0, color: Colors.transparent),
      leading: DragInteractionBlocker(
          child: CupertinoButton(
        padding: EdgeInsets.zero,
        alignment: Alignment.centerLeft,
        child: Container(
          width: 190.w,
          child: Row(
            children: [
              Icon(CupertinoIcons.umbrella_fill, size: CommonUtils.navIconSize),
              SizedBox(width: 15.w),
              // Text('设置', style: TextStyle(fontSize: 50.sp)),
            ],
          ),
        ),
        onPressed: () {
          controller.stopFolderDragMode();
          if (controller.navigationTabs.contains(3)) {
            controller.tabIndex.value = 3;
          } else {
            Get.toNamed(Routes.SETTING);
          }
        },
      )),
      largeTitle: DragInteractionBlocker(
          child: Text(
        'homepage_title'.tr,
        style: TextStyle(color: Get.theme.textTheme.bodyLarge?.color),
      )),
      trailing: DragInteractionBlocker(
          child: Obx(
        () => ButtonHelper.createPullDownButton(
          controller: controller,
          path: '/',
          source: PageSource.HOMEPAGE,
          pageTag: tag ?? '',
        ),
      )),
    );
  }

  /// 无设置服务器
  Widget _buildEmptyServer() {
    return Column(
      children: [
        if (supportsPlatformChannel(PlatformCapability.localFiles)) const LocalFilesShortcut(list: true),
        SizedBox(height: 160.h),
        Text(
          'homepage_empty_server_title'.tr,
          style: Get.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold),
        ),
        CupertinoButton(
          padding: EdgeInsets.zero,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.help_outline_rounded,
                size: CommonUtils.isPad ? 20 : 50.sp,
              ),
              SizedBox(width: 5.w),
              Text('homepage_empty_server_help'.tr),
            ],
          ),
          onPressed: () => BrowserService.to.open('https://alist.nn.ci'),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 100.r),
          child: ButtonHelper.createElevatedButton(
            'homepage_empty_server_button'.tr,
            onPressed: () async {
              final result = await BottomSheetHelper.showBottomSheet(
                AddServerBottomSheet(),
              );
              if (result == null) return;
              if (!(result is ServerEntity)) return;

              // 重置本地信息
              Get.find<UserStorage>().serverId.val = result.id!;
              Get.find<UserStorage>().serverUrl.val = result.url;

              // 重置首页信息
              controller.serverId.value = result.id!;
              Get.find<ServerController>().serverId.value = result.id!;
              Get.find<ServerController>().getServerList();
              await controller.resetUserToken(result);
              controller.getObjectList();
              final setting = Get.find<SettingController>();
              setting.serverId.value = result.id!;
              setting.serverInfo.value = result;
            },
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

    return controller.layoutType.value == LayoutType.GRID
        ? ObjectGridComponent(
            leading: const FavoriteShortcut(),
            shortcuts: [
              if (supportsPlatformChannel(PlatformCapability.localFiles)) const LocalFilesShortcut(),
            ],
            tag: '',
            source: PageSource.HOMEPAGE,
            userInfo: controller.userInfo.value,
            path: '/',
            objects: controller.visibleObjects,
            isShowPreview: controller.isShowPreview.value,
            folderOrderScope: controller.folderOrderScope,
            onFolderMove: controller.reorderFolders,
            dragMode: controller.isFolderDragMode.value,
          )
        : ObjectListComponent(
            leading: const FavoriteShortcut(list: true),
            shortcuts: [
              if (supportsPlatformChannel(PlatformCapability.localFiles))
                const LocalFilesShortcut(list: true),
            ],
            tag: '',
            source: PageSource.HOMEPAGE,
            userInfo: controller.userInfo.value,
            path: '/',
            objects: controller.visibleObjects,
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
        _buildSliverNavigationBar(),
        HeaderLocator.sliver(),
        SliverPadding(
          padding:
              EdgeInsets.symmetric(horizontal: CommonUtils.isPad ? 20 : 50.r)
                  .copyWith(bottom: 30.h),
          sliver: SliverToBoxAdapter(
              child: DragInteractionBlocker(child: SearchComponent(path: '/'))),
        ),
        Obx(
          () => SliverPadding(
            padding:
                EdgeInsets.symmetric(horizontal: CommonUtils.isPad ? 15 : 30.r),
            sliver: controller.serverId.value == 0 &&
                    controller.isFirstLoading.isFalse
                ? SliverToBoxAdapter(child: _buildEmptyServer())
                : _buildSliverList(),
          ),
        ),
        FooterLocator.sliver(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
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
                await controller.getObjectList();
                controller.easyRefreshController.finishRefresh();
                controller.easyRefreshController.resetFooter();
              },
              child: _buildCustomScrollView(),
            ))),
      ),
    );
  }
}
