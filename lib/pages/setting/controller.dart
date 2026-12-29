import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:xlist/common/platform_features.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:get/get.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/services/database_service.dart';

class SettingController extends GetxController {
  final imageCacheBytes = 0.obs;
  final clearingImageCache = false.obs;
  final imageCacheError = false.obs;
  final version = ''.obs; // 版本号
  final serverId = Get.find<UserStorage>().serverId.val.obs;
  final serverInfo =
      ServerEntity(url: '', type: 0, username: '', password: '').obs;

  // 自动播放
  final isAutoPlay = Get.find<PreferencesStorage>().isAutoPlay.val.obs;

  // 后台播放
  final isBackgroundPlay =
      Get.find<PreferencesStorage>().isBackgroundPlay.val.obs;

  // 硬件解码
  final isHardwareDecode =
      Get.find<PreferencesStorage>().isHardwareDecode.val.obs;

  // 显示预览图
  final isShowPreview = Get.find<PreferencesStorage>().isShowPreview.val.obs;

  final lanThumbnailStore =
      Get.find<PreferencesStorage>().lanThumbnailStore.val.obs;

  // 主题
  final themeModeText = ''.obs;
  final InAppReview inAppReview = InAppReview.instance;

  @override
  void onInit() async {
    super.onInit();
    if (supportsIosChannel(PlatformCapability.videoThumbnails))
      unawaited(refreshImageCache());

    // 获取当前版本号
    final packageInfo = await PackageInfo.fromPlatform();
    version.value = packageInfo.version;

    // 获取当前服务器信息
    serverInfo.value = (await DatabaseService.to.database.serverDao
            .findServerById(serverId.value)) ??
        ServerEntity(url: '', type: 0, username: '无', password: '');

    // 获取当前主题模式
    themeModeText.value =
        ThemeModeTextMap[Get.find<CommonStorage>().themeMode.val]!;
  }

  Future<void> refreshImageCache() async {
    try {
      imageCacheBytes.value =
          (await VideoThumbnailCache.instance.cacheStats())['bytes'] ?? 0;
      imageCacheError.value = false;
    } catch (_) {
      imageCacheError.value = true;
    }
  }

  Future<void> clearImageCache(BuildContext context) async {
    if (clearingImageCache.value) return;
    final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
                title: const Text('清理手机缩略图与图片缓存'),
                content: const Text('清理应用生成的缩略图和浏览图片缓存。下载文件和数据库会保留。'),
                actions: [
                  CupertinoDialogAction(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  CupertinoDialogAction(
                      isDestructiveAction: true,
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('清理')),
                ]));
    if (confirmed != true) return;
    clearingImageCache.value = true;
    try {
      await VideoThumbnailCache.instance.clearCache();
      await refreshImageCache();
    } catch (_) {
      imageCacheError.value = true;
    } finally {
      clearingImageCache.value = false;
    }
  }

  /// 更换主题
  void changeTheme() async {
    final value = await showModalActionSheet(
      context: Get.overlayContext!,
      actions: [
        SheetAction(label: '跟随系统', key: 'system'),
        SheetAction(label: '明亮', key: 'light'),
        SheetAction(label: '深邃', key: 'dark'),
      ],
      cancelLabel: '取消',
    );

    if (value != null) {
      Get.changeThemeMode(ThemeModeMap[value]!);
      themeModeText.value = ThemeModeTextMap[value]!;
      Get.find<CommonStorage>().themeMode.val = value;
      Future.delayed(Duration(milliseconds: 200), () {
        Get.forceAppUpdate();
      });
    }
  }
}
