import 'package:get/get.dart';

import 'package:xlist/storages/index.dart';

class SettingImageController extends GetxController {
  final comicReaderEnabled =
      Get.find<PreferencesStorage>().comicReaderEnabled.val.obs;
  void setComicReaderEnabled(bool enabled) {
    comicReaderEnabled.value = enabled;
    Get.find<PreferencesStorage>().comicReaderEnabled.val = enabled;
  }

  // 用户自定义的图片支持类型
  final imageSupportTypes =
      Get.find<PreferencesStorage>().imageSupportTypes.val.obs;

  /// 切换图片支持类型
  /// [type] 图片类型
  void toggleImageSupportType(String type) {
    final types = imageSupportTypes.toList();
    types.contains(type) ? types.remove(type) : types.add(type);

    // 更新偏好设置
    imageSupportTypes.assignAll(types);
    Get.find<PreferencesStorage>().imageSupportTypes.val = types;
  }
}
