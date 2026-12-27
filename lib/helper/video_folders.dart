import 'package:get/get.dart';
import 'package:xlist/common/utils.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/helper/click_frequency.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/helper/folder_order.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/storages/index.dart';

ObjectModel localMediaObject(LocalEntry entry) => ObjectModel.fromJson({
      'name': entry.name,
      'raw_url': entry.uri,
      'size': entry.size,
      'is_dir': false,
      'type':
          entry.kind == LocalFileKind.video ? FileType.VIDEO : FileType.AUDIO,
      'provider': '本地存储',
      if (entry.modified > 0)
        'modified': DateTime.fromMillisecondsSinceEpoch(entry.modified)
            .toIso8601String(),
    });

class VideoFolder {
  const VideoFolder(this.path, this.videos, {this.uri});
  final String path;
  final String? uri;
  final List<ObjectModel> videos;
}

/// The parent order stays fixed for one player route. Read a sibling only
/// when crossing a boundary. Never derive a parent from an opaque SAF URI.
class VideoFolders {
  VideoFolders._(this._siblings, this._read, this.isCurrent);
  final Future<List<String>> Function() _siblings;
  final Future<VideoFolder> Function(String) _read;
  final bool Function() isCurrent;
  List<String>? _order;

  factory VideoFolders.local(List<LocalEntry> siblings, LocalFilesApi api) {
    final folders = {
      for (final entry in siblings)
        if (entry.isDirectory && entry.accessible) entry.uri: entry.name
    };
    return VideoFolders._(() async => folders.keys.toList(), (uri) async {
      final entries = await api.entries(uri);
      return VideoFolder(
          '${folders[uri]}/',
          entries
              .where((e) => e.accessible && e.kind == LocalFileKind.video)
              .map(localMediaObject)
              .toList(),
          uri: uri);
    }, () => true);
  }

  static bool isVideo(ObjectModel item) =>
      !FolderOrder.isFolder(item) && PreviewHelper.isVideo(item.name ?? '');

  static VideoFolders? remote(String path,
      {List<String>? siblingNames,
      Future<List<ObjectModel>> Function(String)? load}) {
    final current = DownloadHelper.passwordDirectoryKey(path);
    if (!current.startsWith('/') || current == '/') return null;
    final parent = current.substring(0, current.lastIndexOf('/') + 1);
    final user = Get.find<UserStorage>();
    final server = user.serverId.val,
        url = user.serverUrl.val,
        account = user.id.val;
    final sort = Get.find<PreferencesStorage>().sortType.val;
    bool active() =>
        user.serverId.val == server &&
        user.serverUrl.val == url &&
        user.id.val == account;

    Future<List<ObjectModel>> read(String directory) async {
      if (load != null) return load(directory);
      final password =
          await DownloadHelper.directoryPassword(server, directory);
      if (!active()) throw StateError('服务器已切换');
      final response = await ObjectRepository.getList(
          path: DownloadHelper.passwordDirectoryKey(directory),
          password: password);
      if (response['code'] == 403 || response['code'] == 404) return [];
      if (response['code'] != 200) throw StateError('读取目录失败');
      return FsListModel.fromJson(response['data']).content ?? [];
    }

    Future<List<ObjectModel>> ordered(String directory) async {
      final items = await read(directory);
      final scope = FolderOrder.scope(server, url, directory);
      if (sort == SortType.CLICK_DESC)
        return ClickFrequencyStore.instance.sort(items, scope);
      final sorted = CommonUtils.sortObjectList(items, sort);
      return FolderOrder.apply(sorted, FolderOrderStore().read(scope));
    }

    return VideoFolders._(() async {
      final names = siblingNames != null &&
              siblingNames.contains(current.substring(parent.length))
          ? siblingNames
          : (await ordered(parent))
              .where(FolderOrder.isFolder)
              .map((o) => o.name)
              .whereType<String>();
      return [
        for (final name in names.toSet())
          if (name.isNotEmpty &&
              name != '.' &&
              name != '..' &&
              !name.contains('/'))
            '$parent$name/'
      ];
    },
        (directory) async => VideoFolder(
            directory, (await ordered(directory)).where(isVideo).toList()),
        active);
  }

  Future<VideoFolder?> adjacent(String current, int direction,
      {required bool Function() cancelled}) async {
    if (direction.abs() != 1 || cancelled() || !isCurrent()) return null;
    final order = _order ??= await _siblings();
    if (cancelled() || !isCurrent()) return null;
    final index = order.indexOf(current);
    if (index < 0) return null;
    for (var i = index + direction;
        i >= 0 && i < order.length;
        i += direction) {
      if (cancelled() || !isCurrent()) return null;
      final folder = await _read(order[i]);
      if (cancelled() || !isCurrent()) return null;
      if (folder.videos.isNotEmpty) return folder;
    }
    return null;
  }
}
