import 'package:get/get.dart';
import 'package:xlist/helper/driver_helper.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/lan_share_service.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/storages/user_storage.dart';

class FolderSharing {
  static Future<LanShareSource> remote(String parent, String name) async {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\')) {
      throw const FormatException('文件夹名称无效');
    }
    final path =
        '/${[...parent.split('/').where((s) => s.isNotEmpty), name].join('/')}';
    final config = await remoteDirectory(path);
    return LanShareSource(
        title: name,
        url: config['url'] as String,
        isFolder: true,
        headers: Map<String, String>.from(config['headers'] as Map),
        folderOptions: config);
  }

  static Future<Map<String, dynamic>> remoteDirectory(String value) async {
    final segments = value.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.any((s) =>
        s == '.' || s == '..' || s.contains('\\') || s.contains('\u0000'))) {
      throw const FormatException('目录路径无效');
    }
    final path = '/${segments.join('/')}';
    final user = Get.find<UserStorage>();
    final server = user.serverUrl.val,
        token = user.token.val,
        serverId = user.serverId.val;
    var current = path, password = '';
    while (true) {
      final saved = await DatabaseService.to.database.passwordManagerDao
          .findPasswordManagerByPath(serverId, current);
      if (saved != null && saved.isNotEmpty) {
        password = saved.last.password;
        break;
      }
      if (current == '/') break;
      final last = current.lastIndexOf('/');
      current = last <= 0 ? '/' : current.substring(0, last);
    }
    return {
      'title': segments.isEmpty ? '同目录文件' : segments.last,
      'url': server,
      'headers': DriverHelper.getHeaders(null, null),
      'path': path,
      'token': token,
      'password': password
    };
  }

  static LanShareSource local(LocalEntry entry) =>
      LanShareSource(title: entry.name, url: entry.uri, isFolder: true);
}
