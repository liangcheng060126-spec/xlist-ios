import 'dart:typed_data';
import 'package:get/get.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:image_gallery_saver/image_gallery_saver.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/repositorys/index.dart';

class ImagePreviewController extends GetxController {
  final loadError = ''.obs;
  final ready = false.obs;
  final continuous = Get.find<PreferencesStorage>().comicReaderEnabled.val.obs;
  final currentIndex = 0.obs;
  final serverUrl = Get.find<UserStorage>().serverUrl.val;
  final String path = Get.arguments['path'] ?? '';
  final String name = Get.arguments['name'] ?? '';
  List<ObjectModel> objects =
      List<ObjectModel>.from(Get.arguments['objects'] ?? []);
  List<ComicPicture> pictures = [];
  UserModel _userInfo = UserModel();
  String? _provider;
  // Cache URL requests, never eagerly resolve an entire cloud directory.
  final _requests = <int, Future<MediaRequest>>{};

  @override
  void onInit() {
    super.onInit();
    objects = objects
        .where((o) => o.isDir != true && PreviewHelper.isImage(o.name ?? ''))
        .toList();
    loadImages();
  }

  void setContinuous(bool enabled) {
    continuous.value = enabled;
    Get.find<PreferencesStorage>().comicReaderEnabled.val = enabled;
  }

  Future<void> loadImages() async {
    ready.value = false;
    loadError.value = '';
    _requests.clear();
    try {
      _userInfo = await UserRepository.me();
      final object = await DownloadHelper.getDownloadUrl(path, name);
      if (isClosed) return;
      _provider = object.provider;
      final found = objects.indexWhere((o) => o.name == name);
      if (found < 0) {
        objects.add(object);
        currentIndex.value = objects.length - 1;
      } else {
        objects[found] = object;
        currentIndex.value = found;
      }
      if (_provider?.startsWith(Provider.Cloud115) ?? false) {
        _requests[currentIndex.value] = Future.value(_resolve(object.rawUrl));
      }
      pictures = List.generate(
          objects.length,
          (i) => ComicPicture(
                id: '$i',
                name: objects[i].name ?? '',
                load: (_) async {
                  final request = await requestAt(i);
                  return CachedNetworkImageProvider(request.url,
                      cacheKey: request.cacheKey, headers: request.headers);
                },
                retry: () async {
                  final old = _requests.remove(i);
                  if (old != null) {
                    try {
                      final request = await old;
                      await CachedNetworkImage.evictFromCache(request.url,
                          cacheKey: request.cacheKey);
                    } catch (_) {}
                  }
                },
                onLongPress: () {
                  currentIndex.value = i;
                  moreActionSheet();
                },
              ));
      ready.value = true;
      try {
        await CommonUtils.addRecent(object, path, name);
      } catch (_) {}
    } catch (_) {
      if (!isClosed) loadError.value = 'toast_get_download_url_fail'.tr;
    }
  }

  MediaRequest _resolve(String? url) {
    final user = Get.find<UserStorage>();
    final request = MediaRequest.resolve(url,
        serverUrl: serverUrl,
        token: user.token.val,
        account: '${user.serverId.val}:${user.id.val}',
        provider: _provider);
    if (request == null) throw StateError('Invalid image URL');
    return request;
  }

  Future<MediaRequest> requestAt(int index) =>
      _requests.putIfAbsent(index, () async {
        final item = objects[index];
        if (_provider?.startsWith(Provider.Cloud115) ?? false) {
          final detail =
              await DownloadHelper.getDownloadUrl(path, item.name ?? '');
          return _resolve(detail.rawUrl);
        }
        return _resolve(CommonUtils.getDownloadLink(path,
            object: item, userInfo: _userInfo));
      });

  Future<void> moreActionSheet() async {
    final index = currentIndex.value;
    final value = await showModalActionSheet(
      context: Get.overlayContext!,
      actions: [
        SheetAction(label: 'pull_down_copy_link'.tr, key: 'copy'),
        SheetAction(label: 'pull_down_save_image'.tr, key: 'save')
      ],
      cancelLabel: 'cancel'.tr,
    );
    if (value == 'save') await saveImage(index);
    if (value == 'copy') {
      try {
        final request = await requestAt(index);
        await Clipboard.setData(ClipboardData(text: request.url));
        SmartDialog.showToast('toast_copy_success'.tr);
      } catch (_) {
        SmartDialog.showToast('toast_get_download_url_fail'.tr);
      }
    }
  }

  Future<void> saveImage(int index) async {
    try {
      SmartDialog.showLoading();
      final request = await requestAt(index);
      final response = await DioService.to.dio.get(request.url,
          options: Options(
              responseType: ResponseType.bytes, headers: request.headers));
      final result =
          await ImageGallerySaver.saveImage(Uint8List.fromList(response.data));
      if (result['isSuccess'] == false) throw StateError('Save image failed');
      SmartDialog.showToast('toast_save_success'.tr);
    } catch (_) {
      SmartDialog.showToast('toast_save_image_fail'.tr);
    } finally {
      SmartDialog.dismiss();
    }
  }
}
