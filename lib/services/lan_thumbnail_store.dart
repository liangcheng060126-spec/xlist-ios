import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/storages/index.dart';

class LanThumbnailPolicy {
  static const folder = '.xlist-thumbnails';
  static bool privateAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (b.length == 4)
      return b[0] == 10 ||
          b[0] == 127 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168);
    if (b.length == 16) {
      if (b.take(10).every((v) => v == 0) && b[10] == 255 && b[11] == 255) {
        return privateAddress(InternetAddress(b.skip(12).join('.')));
      }
      return (b[0] & 254) == 252 ||
          (b.take(15).every((v) => v == 0) && b[15] == 1);
    }
    return false;
  }

  static Future<bool> privateUrl(String url,
      {Future<List<InternetAddress>> Function(String)? lookup}) async {
    try {
      final uri = Uri.parse(url);
      if (!['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) return false;
      final literal = InternetAddress.tryParse(uri.host);
      final addresses = literal != null
          ? [literal]
          : await (lookup ?? InternetAddress.lookup)(uri.host);
      return addresses.isNotEmpty && addresses.every(privateAddress);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> eligible(String server, ObjectModel object) async =>
      object.provider?.toLowerCase() == 'local' &&
      await privateUrl(server) &&
      object.rawUrl != null &&
      await privateUrl(object.rawUrl!);
  static String key(ObjectModel object) => sha256
      .convert(utf8.encode(
          '${object.name}|${object.size}|${object.modified?.toIso8601String()}|frame-v1'))
      .toString();
  static String directory(String parent) =>
      '${parent.replaceAll(RegExp(r'/+$'), '')}/$folder';
}

class LanThumbnailStore {
  final String server, token, account, parent;
  final int serverId;
  final Future<ObjectModel> Function() detail;
  static Future<void> _writes = Future.value();
  static final _pending = <String>{};
  LanThumbnailStore(
      {required this.server,
      required this.token,
      required this.account,
      required this.serverId,
      required this.parent,
      required this.detail});
  bool get enabled {
    final user = Get.find<UserStorage>();
    return Get.find<PreferencesStorage>().lanThumbnailStore.val &&
        user.serverUrl.val == server &&
        user.token.val == token &&
        user.serverId.val == serverId;
  }

  Future<bool> allowed() async =>
      enabled &&
      await LanThumbnailPolicy.eligible(server, await detail()) &&
      enabled;
  Future<String> password() async {
    final entries = await DatabaseService.to.database.passwordManagerDao
        .findPasswordManagerByPath(
            serverId, DownloadHelper.passwordDirectoryKey(parent));
    return entries?.isNotEmpty == true ? entries!.last.password : '';
  }

  Future<String?> read(String directory, String localKey) async {
    try {
      if (!await allowed()) return null;
      final path =
          '${LanThumbnailPolicy.directory(parent)}/${LanThumbnailPolicy.key(await detail())}.jpg';
      final dio = DioService.to.dio;
      final response = await dio.post('$server/api/fs/get',
          data: {'path': path, 'password': await password()},
          options: Options(receiveTimeout: const Duration(seconds: 5)));
      if (response.data['code'] != 200) return null;
      final request = MediaRequest.resolve(response.data['data']['raw_url'],
          serverUrl: server, token: token, account: account, provider: 'Local');
      if (request == null ||
          !await LanThumbnailPolicy.privateUrl(request.url) ||
          !enabled) return null;
      final cancel = CancelToken();
      final image = await dio.get<List<int>>(request.url,
          options: Options(
              responseType: ResponseType.bytes,
              headers: request.headers,
              receiveTimeout: const Duration(seconds: 5),
              followRedirects: false),
          cancelToken: cancel, onReceiveProgress: (received, total) {
        if (received > 512 * 1024 || total > 512 * 1024) cancel.cancel();
      });
      final bytes = image.data;
      if (bytes == null ||
          bytes.length < 4 ||
          bytes.length > 512 * 1024 ||
          bytes[0] != 255 ||
          bytes[1] != 216 ||
          !enabled) return null;
      final output = File('$directory/$localKey.jpg');
      await output.writeAsBytes(bytes, flush: true);
      return output.path;
    } catch (_) {
      return null;
    }
  }

  void save(String file) {
    if (!enabled) return;
    final identity = '$server|$account|$parent|$file';
    if (!_pending.add(identity)) return;
    _writes = _writes.then((_) async {
      try {
        if (!await allowed()) return;
        final directory = LanThumbnailPolicy.directory(parent);
        final filename = '${LanThumbnailPolicy.key(await detail())}.jpg';
        final dio = DioService.to.dio;
        final pass = await password();
        final existing = await dio.post('$server/api/fs/get',
            data: {'path': '$directory/$filename', 'password': pass},
            options: Options(receiveTimeout: const Duration(seconds: 5)));
        if (existing.data['code'] == 200 || !enabled) return;
        final bytes = await File(file).readAsBytes();
        if (bytes.length > 512 * 1024 || !await allowed()) return;
        await dio.post('$server/api/fs/mkdir',
            data: {'path': directory},
            options: Options(
                receiveTimeout: const Duration(seconds: 5),
                followRedirects: false));
        if (!await allowed()) return;
        await dio.put('$server/api/fs/put',
            data: Stream.value(bytes),
            options: Options(
                contentType: 'application/octet-stream',
                followRedirects: false,
                sendTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 10),
                headers: {
                  'File-Path': Uri.encodeComponent('$directory/$filename'),
                  'Password': pass,
                  'Content-Length': bytes.length
                }));
      } catch (_) {
        /* A read-only mount keeps the working mobile cache. */
      } finally {
        _pending.remove(identity);
      }
    });
  }
}
