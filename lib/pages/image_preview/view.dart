import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/components/comic_reader.dart';
import 'controller.dart';
import 'package:xlist/helper/comic_folder_scales.dart';
import 'package:xlist/storages/user_storage.dart';

class ImagePreviewPage extends GetView<ImagePreviewController> {
  const ImagePreviewPage({super.key});
  @override
  Widget build(BuildContext context) => Obx(() {
        controller.shareContext = context;
        if (controller.ready.value) {
          return ComicReader(
            folderKey: ComicFolderScales.remote(
                controller.serverUrl,
                '${Get.find<UserStorage>().serverId.val}:${Get.find<UserStorage>().id.val}',
                controller.path),
            pictures: controller.pictures,
            initialId: '${controller.currentIndex.value}',
            continuous: controller.continuous.value,
            onModeChanged: controller.setContinuous,
            onPictureChanged: (id) =>
                controller.currentIndex.value = int.parse(id),
            onBack: () => Get.back(),
          );
        }
        return Material(
            color: Colors.black,
            child: SafeArea(
                child: Stack(children: [
              Center(
                  child: controller.loadError.isEmpty
                      ? const CircularProgressIndicator()
                      : Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(controller.loadError.value,
                              style: const TextStyle(color: Colors.white)),
                          TextButton(
                              onPressed: controller.loadImages,
                              child: const Text('重试')),
                        ])),
              IconButton(
                  onPressed: () => Get.back(),
                  icon: const Icon(Icons.arrow_back, color: Colors.white)),
            ])));
      });
}
