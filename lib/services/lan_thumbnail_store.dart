import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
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
  static String imageKey(ObjectModel object) => sha256
      .convert(utf8.encode(
          '${object.name}|${object.size}|${object.modified?.toIso8601String()}|image-v1'))
      .toString();
  static String directory(String parent) =>
      '${parent.replaceAll(RegExp(r'/+$'), '')}/$folder';
}

/// A cache epoch and its cancellation signal travel with every NAS read.
class LanThumbnailReadTask {
  LanThumbnailReadTask({required this.generation, required this.isCurrent});
  final int generation;
  final bool Function() isCurrent;
  final cancelToken = CancelToken();
  bool get valid => !cancelToken.isCancelled && isCurrent();
  void cancel() => cancelToken.cancel('Thumbnail request retired');
}

class LanThumbnailStore {
  final String server, token, account, parent;
  final int serverId;
  final bool Function()? isCurrent;
  final Future<ObjectModel> Function() _resolveDetail;
  Future<ObjectModel>? _metadata;
  Future<ObjectModel> detail() => _metadata ??=
          _resolveDetail().catchError((Object error, StackTrace stack) {
        _metadata = null;
        Error.throwWithStackTrace(error, stack);
      });
  static Future<void> _writes = Future.value();
  static final _pending = <String>{};
  static final _denied = <String, DateTime>{};
  static const maxPending = 16;
  late final Dio _dio = _client();

  /// Resolve again at connection time, then connect to the checked IP itself.
  /// A DNS change between the policy check and the socket cannot escape LAN.
  static Dio _client() {
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 5)));
    final injected = DioService.to.dio.httpClientAdapter;
    if (injected is! IOHttpClientAdapter) {
      dio.httpClientAdapter = injected;
    } else {
      dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
        final client = HttpClient()..findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, proxyHost, proxyPort) async {
          if (proxyHost != null) throw StateError('NAS proxies are disabled');
          final literal = InternetAddress.tryParse(uri.host);
          final addresses = literal == null
              ? await InternetAddress.lookup(uri.host)
              : [literal];
          if (addresses.isEmpty ||
              !addresses.every(LanThumbnailPolicy.privateAddress)) {
            throw StateError('Not a private NAS connection');
          }
          return Socket.startConnect(addresses.first, uri.port);
        };
        return client;
      });
    }
    return dio;
  }

  LanThumbnailStore(
      {required this.server,
      required this.token,
      required this.account,
      required this.serverId,
      required this.parent,
      this.isCurrent,
      required Future<ObjectModel> Function() detail})
      : _resolveDetail = detail;
  bool get enabled => (isCurrent?.call() ?? true) && _accountEnabled;
  bool get _accountEnabled {
    final user = Get.find<UserStorage>();
    return Get.find<PreferencesStorage>().lanThumbnailStore.val &&
        user.serverUrl.val == server &&
        user.token.val == token &&
        user.serverId.val == serverId &&
        '${user.serverId.val}:${user.id.val}' == account;
  }

  Future<bool> allowed() async =>
      enabled &&
      await LanThumbnailPolicy.privateUrl(server) &&
      enabled &&
      await LanThumbnailPolicy.eligible(server, await detail()) &&
      enabled;

  /// NAS metadata also uses a no-redirect request. Do not route this through
  /// general playback URL resolution, whose redirect policy serves other uses.
  static Future<ObjectModel> localDetail(
      {required String server,
      required int serverId,
      required String parent,
      required ObjectModel object}) async {
    if (object.rawUrl?.isNotEmpty == true && object.provider != null)
      return object;
    if (!await LanThumbnailPolicy.privateUrl(server))
      throw StateError('Not a LAN server');
    final user = Get.find<UserStorage>();
    final token = user.token.val;
    bool current() =>
        user.serverUrl.val == server &&
        user.serverId.val == serverId &&
        user.token.val == token;
    if (!current()) throw StateError('Account changed');
    final passwords = await DatabaseService.to.database.passwordManagerDao
        .findPasswordManagerByPath(
            serverId, DownloadHelper.passwordDirectoryKey(parent));
    if (!current()) throw StateError('Account changed');
    final response = await _client().post('$server/api/fs/get',
        data: {
          'path': '${parent.replaceAll(RegExp(r'/+$'), '')}/${object.name}',
          'password':
              passwords?.isNotEmpty == true ? passwords!.last.password : ''
        },
        options: Options(
            headers: {'Authorization': token},
            followRedirects: false,
            receiveTimeout: const Duration(seconds: 5)));
    if (response.data['code'] != 200 || response.data['data'] is! Map)
      throw StateError('No LAN metadata');
    return ObjectModel.fromJson(
        Map<String, dynamic>.from(response.data['data']));
  }

  Future<String> password() async {
    final entries = await DatabaseService.to.database.passwordManagerDao
        .findPasswordManagerByPath(
            serverId, DownloadHelper.passwordDirectoryKey(parent));
    return entries?.isNotEmpty == true ? entries!.last.password : '';
  }

  static bool jpeg(List<int> bytes) =>
      bytes.length >= 4 &&
      bytes.length <= 512 * 1024 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[bytes.length - 2] == 255 &&
      bytes.last == 217;
  static Future<bool> decodableJpeg(List<int> bytes) async {
    if (!jpeg(bytes)) return false;
    try {
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes),
          targetWidth: 16, targetHeight: 16);
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Options _options() => Options(
      headers: {'Authorization': token},
      followRedirects: false,
      receiveTimeout: const Duration(seconds: 5));
  String get _scope => '$server|$account|$parent';
  bool get _backoff {
    final until = _denied[_scope];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _denied.remove(_scope);
    return false;
  }

  void _deny() {
    if (_denied.length >= 128) _denied.remove(_denied.keys.first);
    _denied[_scope] = DateTime.now().add(const Duration(minutes: 2));
  }

  Future<String?> read(String directory, String localKey,
          [LanThumbnailReadTask? task]) =>
      _read(directory, localKey, image: false, task: task);
  Future<String?> readImage(String directory, String localKey,
          [LanThumbnailReadTask? task]) =>
      _read(directory, localKey, image: true, task: task);
  Future<String?> _read(String directory, String localKey,
      {required bool image, LanThumbnailReadTask? task}) async {
    final readTask =
        task ?? LanThumbnailReadTask(generation: 0, isCurrent: () => true);
    bool valid() => readTask.valid && enabled;
    File? temporary;
    try {
      if (!valid() ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(localKey) ||
          _backoff ||
          !await allowed()) return null;
      final item = await detail();
      final key = image
          ? LanThumbnailPolicy.imageKey(item)
          : LanThumbnailPolicy.key(item);
      final path = '${LanThumbnailPolicy.directory(parent)}/$key.jpg';
      final dio = _dio;
      final response = await dio.post('$server/api/fs/get',
          data: {'path': path, 'password': await password()},
          options: _options(),
          cancelToken: readTask.cancelToken);
      if (response.data['code'] != 200) {
        if ([401, 403].contains(response.data['code'])) _deny();
        return null;
      }
      final data = response.data['data'];
      if (data is! Map || data['provider'] != 'Local' || !valid()) return null;
      final request = MediaRequest.resolve(data['raw_url'],
          serverUrl: server,
          token: token,
          account: account,
          provider: data['provider']);
      if (request == null ||
          !await LanThumbnailPolicy.privateUrl(request.url) ||
          !await allowed()) return null;
      final cancel = CancelToken();
      unawaited(readTask.cancelToken.whenCancel.then((reason) {
        cancel.cancel(reason);
      }));
      final result = await dio.get<List<int>>(request.url,
          options: Options(
              responseType: ResponseType.bytes,
              headers: request.headers,
              receiveTimeout: const Duration(seconds: 5),
              followRedirects: false),
          cancelToken: cancel, onReceiveProgress: (received, total) {
        if (received > 512 * 1024 || total > 512 * 1024) cancel.cancel();
      });
      final bytes = result.data;
      if (bytes == null || !valid()) return null;
      if (!await decodableJpeg(bytes)) {
        _deny();
        return null;
      }
      if (!valid() || !await allowed() || !valid()) return null;
      await Directory(directory).create(recursive: true);
      if (!valid()) return null;
      final output = File('$directory/$localKey.jpg');
      temporary = File(
          '$directory/.$localKey-${DateTime.now().microsecondsSinceEpoch}.tmp');
      if (!valid()) return null;
      await temporary.writeAsBytes(bytes, flush: true);
      if (!valid()) return null;
      await temporary.rename(output.path);
      return output.path;
    } catch (_) {
      return null;
    } finally {
      try {
        if (temporary != null && await temporary.exists())
          await temporary.delete();
      } catch (_) {}
    }
  }

  Future<void> save(String file) => _save(file, image: false);
  Future<void> saveImage(String file) => _save(file, image: true);
  Future<void> _save(String file, {required bool image}) {
    if (!enabled || _backoff || _pending.length >= maxPending)
      return Future.value();
    final identity = '$_scope|$image|$file';
    if (!_pending.add(identity)) return _writes;
    final task = _writes.then((_) async {
      String? staging;
      try {
        if (_backoff || !await allowed()) return;
        final source = File(file);
        if (await source.length() > 512 * 1024) return;
        final bytes = await source.readAsBytes();
        if (!await decodableJpeg(bytes)) return;
        final item = await detail();
        final directory = LanThumbnailPolicy.directory(parent);
        final filename =
            '${image ? LanThumbnailPolicy.imageKey(item) : LanThumbnailPolicy.key(item)}.jpg';
        final dio = _dio;
        final pass = await password();
        Future<bool> absent() async {
          if (!await allowed()) return false;
          final response = await dio.post('$server/api/fs/get',
              data: {'path': '$directory/$filename', 'password': pass},
              options: _options());
          final data = response.data;
          if ([401, 403].contains(data['code'])) _deny();
          // AList uses code 500 for a missing object; fail closed on all other errors.
          final message = (data['message'] ?? '').toString().toLowerCase();
          return data['code'] == 404 ||
              (data['code'] == 500 &&
                  (message.contains('not found') ||
                      message.contains('no such file')));
        }

        if (!await absent() || !await allowed()) return;
        final mkdir = await dio.post('$server/api/fs/mkdir',
            data: {'path': directory}, options: _options());
        if (mkdir.data['code'] != 200 &&
            !(mkdir.data['message'] ?? '')
                .toString()
                .toLowerCase()
                .contains('exist')) {
          _deny();
          return;
        }
        if (!await allowed()) return;
        // The thumbnail subdirectory may be a separately mounted cloud drive.
        final mounted = await dio.post('$server/api/fs/get',
            data: {'path': directory, 'password': pass}, options: _options());
        if (mounted.data['code'] != 200 ||
            mounted.data['data'] is! Map ||
            mounted.data['data']['provider'] != 'Local') {
          _deny();
          return;
        }
        if (!await allowed()) return;
        staging =
            '$directory/.$filename-${DateTime.now().microsecondsSinceEpoch}.tmp';
        final uploaded = await dio.put('$server/api/fs/put',
            data: Stream.value(bytes),
            options: Options(
                contentType: 'application/octet-stream',
                followRedirects: false,
                sendTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 10),
                headers: {
                  'Authorization': token,
                  'File-Path': Uri.encodeComponent(staging),
                  'Password': pass,
                  'Content-Length': bytes.length
                }));
        if (uploaded.data['code'] != 200) {
          _deny();
          return;
        }
        if (!await absent() || !await allowed()) return;
        final renamed = await dio.post('$server/api/fs/rename',
            data: {'path': staging, 'name': filename}, options: _options());
        if (renamed.data['code'] != 200) {
          _deny();
          return;
        }
        staging = null;
      } catch (_) {
        _deny();
      } finally {
        if (staging != null) {
          try {
            // Retiring a cache epoch blocks publication, but the same account
            // can still remove its staged NAS upload.
            if (_accountEnabled &&
                await LanThumbnailPolicy.privateUrl(server) &&
                await LanThumbnailPolicy.eligible(server, await detail()) &&
                _accountEnabled)
              await _dio.post('$server/api/fs/remove',
                  data: {
                    'dir': LanThumbnailPolicy.directory(parent),
                    'names': [staging.split('/').last]
                  },
                  options: _options());
          } catch (_) {}
        }
        _pending.remove(identity);
      }
    });
    _writes = task.catchError((_) {});
    return _writes;
  }
}
