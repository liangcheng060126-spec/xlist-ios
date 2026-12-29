import 'package:xlist/pages/setting/lan_library_page.dart';
import 'package:xlist/pages/setting/cache_storage_page.dart';
import 'package:xlist/pages/setting/gesture_page.dart';
import 'package:xlist/pages/setting/diagnostic_log_page.dart';
import 'package:xlist/pages/setting/navigation_page.dart';
import 'package:xlist/pages/setting/proxy_page.dart';
import 'package:xlist/pages/setting/lan_share_page.dart';
import 'package:xlist/services/proxy_service.dart';
import 'package:xlist/pages/setting/hidden_folders_page.dart';
import 'package:xlist/pages/local_files/view.dart';
import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:xlist/pages/setting/index.dart';
import 'package:xlist/pages/homepage/index.dart';

class SettingPage extends GetView<SettingController> {
  const SettingPage({Key? key, this.embedded = false}) : super(key: key);
  final bool embedded;

  // NavigationBar
  CupertinoNavigationBar _buildNavigationBar() {
    return CupertinoNavigationBar(
      backgroundColor: CommonUtils.backgroundColor,
      border: Border.all(width: 0, color: Colors.transparent),
      transitionBetweenRoutes: !embedded,
      automaticallyImplyLeading: !embedded,
      leading: embedded
          ? null
          : CupertinoButton(
              padding: EdgeInsets.zero,
              alignment: Alignment.centerLeft,
              child:
                  Icon(FontAwesomeIcons.xmark, size: CommonUtils.navIconSize),
              onPressed: () => Get.back(),
            ),
      middle: Text('setting'.tr),
    );
  }

  /// ListTile
  /// [title] 标题
  /// [icon] 图标
  /// [onTap] 点击事件
  /// [additionalInfo] 附加信息
  Widget _buildListTile({
    required String title,
    required IconData icon,
    double? iconSize,
    Color? iconColor,
    Function()? onTap,
    Widget trailing = const CupertinoListTileChevron(),
    String additionalInfo = '',
  }) {
    return CupertinoListTile(
      title: Row(
        children: [
          Expanded(
              child: Text(title,
                  style: Get.textTheme.bodyLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis)),
          SizedBox(width: 10),
        ],
      ),
      padding: EdgeInsets.only(left: 15, right: 10),
      leading: Icon(
        icon,
        size: iconSize ?? CommonUtils.navIconSize,
        color: iconColor ?? Get.theme.primaryColor,
      ),
      leadingToTitle: 5,
      additionalInfo: additionalInfo.isEmpty
          ? SizedBox()
          : Container(
              width: 82,
              alignment: Alignment.centerRight,
              child: Text(
                additionalInfo,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Get.textTheme.bodyLarge?.copyWith(color: Colors.grey),
              ),
            ),
      trailing: trailing,
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 通用高级功能列表项
    final favorite = [
      _buildListTile(
        title: 'favorite'.tr,
        icon: Icons.star_rounded,
        onTap: () => Get.toNamed(Routes.SETTING_FAVORITE),
      ),
    ];

    final recent = [
      _buildListTile(
        title: 'recent'.tr,
        icon: Icons.history_rounded,
        onTap: () => Get.toNamed(Routes.SETTING_RECENT),
      ),
    ];

    final mediaPreview = [
      _buildListTile(
          title: '手势设置',
          icon: Icons.swipe_rounded,
          onTap: () => Get.to(() => const GestureSettingsPage())),
      if (supportsAndroidChannel(PlatformCapability.cacheStorage))
        _buildListTile(
            title: '本地缩略图缓存',
            icon: Icons.storage_rounded,
            onTap: () => Get.to(() => const CacheStoragePage())),
      if (supportsPlatformChannel(PlatformCapability.videoThumbnails))
        _buildListTile(
            title: '局域网目录缩略图缓存',
            icon: Icons.folder_copy_outlined,
            onTap: () => showCupertinoDialog<void>(
                context: Get.context!,
                builder: (context) => CupertinoAlertDialog(
                        title: const Text('局域网目录缩略图缓存'),
                        content: const Text(
                            '仅对局域网服务器的 Local 本地挂载生效，默认关闭。开启后，浏览目录及查看图片时按需在 .xlist-thumbnails 隐藏文件夹读取、生成并复用小图与视频封面。手机图片缩略图默认可用，不受此开关影响。公网与网盘挂载不写入；需目录写入权限，失败时继续使用手机缓存。关闭不会删除已有缓存。'),
                        actions: [
                          CupertinoDialogAction(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('知道了'))
                        ])),
            trailing: Obx(() => CupertinoSwitch(
                value: controller.lanThumbnailStore.value,
                onChanged: (value) {
                  controller.lanThumbnailStore.value = value;
                  Get.find<PreferencesStorage>().lanThumbnailStore.val = value;
                }))),
      if (supportsIosChannel(PlatformCapability.videoThumbnails))
        Obx(() => _buildListTile(
            title: '清理手机缩略图与图片缓存',
            icon: Icons.cleaning_services_outlined,
            additionalInfo: controller.clearingImageCache.value
                ? '清理中'
                : controller.imageCacheError.value
                    ? '请重试'
                    : '${(controller.imageCacheBytes.value / (1024 * 1024)).toStringAsFixed(1)} MiB',
            onTap: () => controller.clearImageCache(context))),
      _buildListTile(
        title: 'setting_preview_image'.tr,
        icon: Icons.perm_media_rounded,
        trailing: Obx(
          () => CupertinoSwitch(
            value: controller.isShowPreview.value,
            onChanged: (value) {
              controller.isShowPreview.value = value;
              Get.find<PreferencesStorage>().isShowPreview.val = value;
              Get.find<HomepageController>().isShowPreview.value = value;
            },
          ),
        ),
      ),
    ];

    return CupertinoPageScaffold(
      navigationBar: _buildNavigationBar(),
      backgroundColor: CommonUtils.backgroundColor,
      child: Container(
        height: Get.height,
        padding: EdgeInsets.only(bottom: 20.h),
        child: SingleChildScrollView(
          physics: AlwaysScrollableScrollPhysics(),
          child: Column(
            children: [
              Obx(
                () => CupertinoListSection.insetGrouped(
                  backgroundColor: CommonUtils.backgroundColor,
                  dividerMargin: 20,
                  additionalDividerMargin: 30,
                  header: Container(
                    padding: EdgeInsets.only(left: 15),
                    alignment: Alignment.centerLeft,
                    child: Text('general'.tr, style: Get.textTheme.bodySmall),
                  ),
                  children: [
                    _buildListTile(
                      title: 'server'.tr,
                      icon: Icons.cloud,
                      additionalInfo: controller.serverInfo.value.username,
                      onTap: () => embedded &&
                              Get.find<HomepageController>()
                                  .navigationTabs
                                  .contains(1)
                          ? Get.find<HomepageController>().tabIndex.value = 1
                          : Get.toNamed(Routes.SETTING_SERVER),
                    ),
                    _buildListTile(
                      title: 'setting_theme'.tr,
                      icon: Icons.color_lens,
                      additionalInfo: controller.themeModeText.value,
                      onTap: () => controller.changeTheme(),
                    ),
                    ...favorite,
                    if (supportsAndroidChannel(PlatformCapability.proxy))
                      Obx(() => _buildListTile(
                            title: '内置代理',
                            icon: Icons.vpn_key_outlined,
                            additionalInfo:
                                ProxyService.to.enabled ? '已开启' : '已关闭',
                            onTap: () =>
                                Get.to(() => const ProxySettingsPage()),
                          )),
                    if (supportsAndroidChannel(PlatformCapability.lanShare))
                      _buildListTile(
                        title: '局域网网页端',
                        icon: Icons.devices_rounded,
                        onTap: () => Get.to(() => const LanLibraryPage()),
                      ),
                    if (supportsAndroidChannel(PlatformCapability.lanShare))
                      _buildListTile(
                        title: '局域网分享',
                        icon: Icons.connected_tv_rounded,
                        onTap: () => Get.to(() => const LanSharePage()),
                      ),
                    if (supportsPlatformChannel(PlatformCapability.localFiles))
                      _buildListTile(
                        title: '本地文件',
                        icon: Icons.phone_android_rounded,
                        onTap: () => Get.to(() => const LocalFilesPage()),
                      ),
                    _buildListTile(
                      title: '隐藏的文件夹',
                      icon: Icons.folder_off_outlined,
                      onTap: () => Get.to(() => const HiddenFoldersPage()),
                    ),
                    _buildListTile(
                      title: '自定义导航栏',
                      icon: Icons.dashboard_customize_outlined,
                      onTap: () => Get.to(() => const NavigationSettingsPage()),
                    ),
                    ...recent,
                    _buildListTile(
                      title: 'download_manager'.tr,
                      icon: Icons.download_rounded,
                      onTap: () => Get.toNamed(Routes.SETTING_DOWNLOAD),
                    ),
                  ],
                ),
              ),
              CupertinoListSection.insetGrouped(
                backgroundColor: CommonUtils.backgroundColor,
                dividerMargin: 20,
                additionalDividerMargin: 30,
                header: Container(
                  padding: EdgeInsets.only(left: 15),
                  alignment: Alignment.centerLeft,
                  child: Text('preview'.tr, style: Get.textTheme.bodySmall),
                ),
                children: [
                  _buildListTile(
                    title: 'document'.tr,
                    icon: Icons.description_rounded,
                    onTap: () => Get.toNamed(Routes.SETTING_PREVIEW_DOCUMENT),
                  ),
                  _buildListTile(
                    title: 'image'.tr,
                    icon: Icons.image_rounded,
                    onTap: () => Get.toNamed(Routes.SETTING_PREVIEW_IMAGE),
                  ),
                  _buildListTile(
                    title: 'video'.tr,
                    icon: Icons.video_collection_rounded,
                    onTap: () => Get.toNamed(Routes.SETTING_PREVIEW_VIDEO),
                  ),
                  _buildListTile(
                    title: 'audio'.tr,
                    icon: Icons.library_music,
                    onTap: () => Get.toNamed(Routes.SETTING_PREVIEW_AUDIO),
                  ),
                  _buildListTile(
                    title: 'setting_autoplay'.tr,
                    icon: Icons.play_circle_outline_rounded,
                    trailing: Obx(
                      () => CupertinoSwitch(
                        value: controller.isAutoPlay.value,
                        onChanged: (value) {
                          controller.isAutoPlay.value = value;
                          Get.find<PreferencesStorage>().isAutoPlay.val = value;
                        },
                      ),
                    ),
                  ),
                  _buildListTile(
                    title: 'setting_hardware'.tr,
                    icon: Icons.hardware_rounded,
                    trailing: Obx(
                      () => CupertinoSwitch(
                        value: controller.isHardwareDecode.value,
                        onChanged: (value) {
                          controller.isHardwareDecode.value = value;
                          Get.find<PreferencesStorage>().isHardwareDecode.val =
                              value;
                        },
                      ),
                    ),
                  ),
                  ...mediaPreview,
                  _buildListTile(
                    title: '音频后台播放',
                    icon: Icons.personal_video_rounded,
                    trailing: Obx(
                      () => CupertinoSwitch(
                        value: controller.isBackgroundPlay.value,
                        onChanged: (value) {
                          controller.isBackgroundPlay.value = value;
                          Get.find<PreferencesStorage>().isBackgroundPlay.val =
                              value;
                        },
                      ),
                    ),
                  ),
                ],
              ),
              CupertinoListSection.insetGrouped(
                backgroundColor: CommonUtils.backgroundColor,
                dividerMargin: 20,
                additionalDividerMargin: 30,
                children: [
                  _buildListTile(
                    title: 'feedback'.tr,
                    icon: Icons.feedback_rounded,
                    onTap: () => launchUrl(
                      Uri.parse(
                          'mailto:hello@gaozihang.com?subject=${'app_name'.tr}, v${controller.version.value}}'),
                    ),
                  ),
                  _buildListTile(
                    title: '诊断日志',
                    icon: Icons.bug_report_outlined,
                    onTap: () => Get.to(() => const DiagnosticLogPage()),
                  ),
                  _buildListTile(
                    title: 'setting_review'.tr,
                    icon: Icons.stars_rounded,
                    additionalInfo: 'setting_review_description'.tr,
                    onTap: () => controller.inAppReview.openStoreListing(
                      appStoreId: '6448833200',
                    ),
                  ),
                  _buildListTile(
                    title: 'about'.tr,
                    icon: Icons.info_rounded,
                    onTap: () => Get.toNamed(Routes.SETTING_ABOUT),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
