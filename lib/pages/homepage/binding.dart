import 'package:get/get.dart';
import 'package:xlist/pages/setting/controller.dart';
import 'package:xlist/pages/setting/server/controller.dart';

import 'package:xlist/pages/homepage/index.dart';

class HomepageBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut<HomepageController>(() => HomepageController());
    Get.lazyPut<SettingController>(() => SettingController());
    Get.lazyPut<ServerController>(() => ServerController());
  }
}
