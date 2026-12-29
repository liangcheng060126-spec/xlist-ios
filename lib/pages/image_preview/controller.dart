import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:xlist/helper/diagnostic_share.dart';
import 'package:xlist/helper/share_origin.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:get/get.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:xlist/services/local_files.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/repositorys/index.dart';

/// Re-evaluated immediately before presenting the system activity popover.
Rect imageShareOrigin(BuildContext? current, {BuildContext? captured}) {
  final active = current != null && current.mounted ? current : null;
  final views = WidgetsBinding.instance.platformDispatcher.views;
  final view = active == null
      ? (views.isEmpty ? null : views.first)
      : View.maybeOf(active);
  final media = view == null
      ? const MediaQueryData(size: Size(2, 2))
      : MediaQueryData.fromView(view);
  final visible = Rect.fromLTRB(
      media.padding.left,
      media.padding.top,
      media.size.width - media.padding.right,
      media.size.height - media.padding.bottom - media.viewInsets.bottom);
  final fallback = Rect.fromCenter(center: visible.center, width: 1, height: 1);
  if (active == null || (captured != null && !identical(active, captured))) {
    return fallback;
  }
  final origin = sharePositionOrigin(active);
  return origin.isFinite &&
          !origin.isEmpty &&
          origin.intersect(visible) == origin
      ? origin
      : fallback;
}

class ImagePreviewController extends GetxController {
  final loadError = ''.obs;
  final ready = false.obs;
  final continuous = Get.find<PreferencesStorage>().comicReaderEnabled.val.obs;
  final currentIndex = 0.obs;
  final serverUrl = Get.find<UserStorage>().serverUrl.val;
  final _token = Get.find<UserStorage>().token.val;
  final _account =
      '${Get.find<UserStorage>().serverId.val}:${Get.find<UserStorage>().id.val}';
  bool get _sameAccount {
    final user = Get.find<UserStorage>();
    return serverUrl == user.serverUrl.val &&
        _token == user.token.val &&
        _account == '${user.serverId.val}:${user.id.val}';
  }

  final String path = Get.arguments['path'] ?? '';
  final String name = Get.arguments['name'] ?? '';
  List<ObjectModel> objects =
      List<ObjectModel>.from(Get.arguments['objects'] ?? []);
  List<ComicPicture> pictures = [];
  UserModel _userInfo = UserModel();
  String? _provider;
  // Cache URL requests, never eagerly resolve an entire cloud directory.
  final _requests = <int, Future<MediaRequest>>{};
  final _originals = ImagePreviewFiles();
  final _viewedTasks = <LocalThumbnailRequest>{};
  BuildContext? shareContext;
  @override
  void onClose() {
    shareContext = null;
    for (final task in _viewedTasks) {
      task.cancel();
    }
    _viewedTasks.clear();
    unawaited(_originals.close().catchError((_) {}));
    super.onClose();
  }

  Future<void> _viewed(int index) async {
    if (!VideoThumbnailCache.instance.imageGenerationEnabled ||
        isClosed ||
        !_sameAccount) return;
    try {
      final item = objects[index];
      final task = VideoThumbnailCache.instance.requestViewedImage(path, item,
          (generate) async {
        if (!_sameAccount || isClosed) return null;
        final request = await requestAt(index);
        if (!_sameAccount || isClosed) return null;
        return _originals.withFile<String?>(request, item.name ?? '', (file) {
          if (!_sameAccount || isClosed) return Future.value(null);
          return generate(file.path);
        });
      });
      _viewedTasks.add(task);
      String? thumbnail;
      try {
        thumbnail = await task.future;
      } finally {
        _viewedTasks.remove(task);
        task.cancel();
      }
      if (thumbnail != null && _sameAccount && !isClosed) {
        await VideoThumbnailCache.instance
            .saveViewedImage(path, item, thumbnail);
      }
    } catch (_) {}
  }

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
                  return FileImage(
                      await _originals.file(request, objects[i].name ?? ''));
                },
                retry: () async {
                  _requests.remove(i);
                  await _originals
                      .evict(i < objects.length ? objects[i].name ?? '' : '');
                },
                onLoaded: () => unawaited(_viewed(i)),
                onLongPress: () {
                  moreActionSheet(index: i);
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
    if (!_sameAccount) throw StateError('Account changed');
    final request = MediaRequest.resolve(url,
        serverUrl: serverUrl,
        token: _token,
        account: _account,
        provider: _provider);
    if (request == null) throw StateError('Invalid image URL');
    return request;
  }

  Future<MediaRequest> requestAt(int index) =>
      _requests.putIfAbsent(index, () => _requestFor(objects[index]));
  Future<MediaRequest> _requestFor(ObjectModel item) async {
    if (_provider?.startsWith(Provider.Cloud115) ?? false) {
      final detail = await DownloadHelper.getDownloadUrl(path, item.name ?? '');
      return _resolve(detail.rawUrl);
    }
    return _resolve(
        CommonUtils.getDownloadLink(path, object: item, userInfo: _userInfo));
  }

  Future<void> moreActionSheet({int? index}) async {
    final capturedIndex = index ?? currentIndex.value;
    final capturedObject =
        ObjectModel.fromJson(objects[capturedIndex].toJson());
    final cachedRequest = _requests[capturedIndex];
    final context = shareContext ?? Get.overlayContext;
    if (context == null || !context.mounted) return;
    final value = await showModalActionSheet<String>(
        context: context,
        actions: const [
          SheetAction(label: '快捷分享', key: 'share'),
          SheetAction(label: '保存到相册', key: 'save'),
          SheetAction(label: '复制链接', key: 'copy'),
        ],
        cancelLabel: '取消');
    if (value == null) return;
    try {
      final source = await (cachedRequest ?? _requestFor(capturedObject));
      if (!_sameAccount) throw StateError('Account changed');
      if (value == 'copy') {
        await Clipboard.setData(ClipboardData(text: source.url));
        SmartDialog.showToast('toast_copy_success'.tr);
      } else if (value == 'save') {
        await _save(source, capturedObject.name ?? '');
      } else if (value == 'share') {
        await _originals.share(
            source, capturedObject.name ?? '', imageShareOrigin(context),
            originAtShare: () => imageShareOrigin(
                shareContext ?? Get.overlayContext,
                captured: context));
      }
    } catch (_) {
      SmartDialog.showToast('操作失败，请重试');
    }
  }

  Future<void> saveImage(int index) async {
    final item = objects[index];
    await _save(await requestAt(index), item.name ?? '');
  }

  Future<void> _save(MediaRequest request, String name) async {
    try {
      SmartDialog.showLoading();
      await _originals.withTemporaryFile(request, name, (file) async {
        final result = await const LocalFilesApi().saveManagedImage(file.path);
        if (result['isSuccess'] != true) throw StateError('Save failed');
      });
      RuntimeDiagnostics.instance
          .record(RuntimeEvent.image_save, {'status': 'success'});
      SmartDialog.showToast('toast_save_success'.tr);
    } catch (error) {
      RuntimeDiagnostics.instance.failure(RuntimeEvent.image_save, error);
      SmartDialog.showToast('toast_save_image_fail'.tr);
    } finally {
      SmartDialog.dismiss();
    }
  }
}

/// Original images stay on disk; duplicate downloads and active share/save reads
/// share one file. Only the managed temporary directory is ever removed.
class ImagePreviewFiles {
  final _files = <String, Future<File>>{};
  final _ready = LinkedHashMap<String, File>();
  Future<void> _maintenance = Future.value();
  final _names = <String, String>{};
  final _users = <String, int>{};
  Future<Directory>? _directory;
  bool _closed = false;
  Future<File> file(MediaRequest request, String name) async {
    if (_closed) throw StateError('Reader closed');
    final key = request.cacheKey;
    final existing = _files[key];
    if (existing != null) {
      try {
        final cached = await existing;
        if (await cached.exists()) {
          _ready.remove(key);
          _ready[key] = cached;
          return cached;
        }
      } catch (_) {
        _directory = null;
      }
      _files.remove(key);
      _ready.remove(key);
    }
    _names[key] = name;
    return _files.putIfAbsent(key, () async {
      _directory ??= getTemporaryDirectory().then((root) async {
        final base = await Directory('${root.path}/xlist_image_previews')
            .create(recursive: true);
        return base.createTemp('reader-');
      });
      final directory = await _directory!;
      final extension = p.extension(name).toLowerCase();
      final safeExtension =
          RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(extension) ? extension : '.jpg';
      final output = File(
          '${directory.path}/${_files.length}-${DateTime.now().microsecondsSinceEpoch}$safeExtension');
      try {
        await DioService.to.dio.download(request.url, '${output.path}.part',
            options: Options(headers: request.headers));
        await File('${output.path}.part').rename(output.path);
        _ready[key] = output;
        final trim = _maintenance.then((_) => _trim(except: key));
        _maintenance = trim.catchError((_) {});
        await trim;
        return output;
      } catch (_) {
        final partial = File('${output.path}.part');
        if (await partial.exists()) await partial.delete();
        _files.remove(key);
        rethrow;
      }
    });
  }

  Future<T> withFile<T>(
      MediaRequest request, String name, Future<T> Function(File) use) async {
    final key = request.cacheKey;
    _users[key] = (_users[key] ?? 0) + 1;
    try {
      return await use(await file(request, name));
    } finally {
      final count = (_users[key] ?? 1) - 1;
      if (count == 0) {
        _users.remove(key);
        final trim = _maintenance.then((_) => _trim());
        _maintenance = trim.catchError((_) {});
        await trim;
      } else {
        _users[key] = count;
      }
      if (_closed && _users.isEmpty) {
        await close();
      }
    }
  }

  Future<T> withTemporaryFile<T>(
      MediaRequest request, String name, Future<T> Function(File) use) async {
    final reused = _files.containsKey(request.cacheKey);
    try {
      return await withFile(request, name, use);
    } finally {
      // Viewed pages own their disk originals. Only a share/save-only temporary
      // file is removed here, including when the native activity is dismissed.
      if (!reused) await evict(name);
    }
  }

  Future<ShareResult> share(MediaRequest request, String name, Rect origin,
          {Rect Function()? originAtShare}) =>
      withTemporaryFile(
          request,
          name,
          (file) => DiagnosticShare.shareXFiles([XFile(file.path)],
              sharePositionOrigin: originAtShare?.call() ?? origin));

  Future<void> _trim({String? except}) async {
    var bytes = 0;
    for (final file in _ready.values.toList()) {
      if (await file.exists()) bytes += await file.length();
    }
    for (final entry in _ready.entries.toList()) {
      if (_ready.length <= 6 && bytes <= 24 * 1024 * 1024) break;
      if (entry.key == except || _users.containsKey(entry.key)) continue;
      if (await entry.value.exists()) {
        bytes -= await entry.value.length();
        await entry.value.delete();
      }
      _ready.remove(entry.key);
      _files.remove(entry.key);
      _names.remove(entry.key);
    }
  }

  Future<void> evict(String name) async {
    for (final key
        in _names.keys.where((key) => _names[key] == name).toList()) {
      if (_users.containsKey(key)) continue;
      _ready.remove(key);
      final file = await _files.remove(key);
      if (file != null && await file.exists()) await file.delete();
    }
  }

  Future<void> close() async {
    _closed = true;
    if (_users.isNotEmpty) return;
    for (final future in _files.values.toList()) {
      try {
        await future;
      } catch (_) {}
    }
    if (_directory != null) {
      final directory = await _directory!;
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    _files.clear();
    _ready.clear();
    _names.clear();
  }
}
