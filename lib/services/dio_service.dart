import 'runtime_diagnostics.dart';
import 'dart:io';

import 'package:dio/io.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart' show Get, GetxService;
import 'package:get/get_instance/src/extension_instance.dart';

import 'package:xlist/helper/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/services/diagnostic_log.dart';

// Dio
class DioService extends GetxService {
  static DioService get to => Get.find();

  // Dio
  Dio _dio = Dio();
  Dio get dio => _dio;
  Map<String, String> defaultHeaders = {}; // 默认请求头

  // 连接超时时间
  static const Duration CONNECT_TIMEOUT = Duration(seconds: 10);

  // 响应超时时间 5 min
  static const Duration RECEIVE_TIMEOUT = Duration(minutes: 5);

  // Init
  Future<DioService> init() async {
    // 设置一些默认信息
    _dio.options
      ..connectTimeout = CONNECT_TIMEOUT
      ..receiveTimeout = RECEIVE_TIMEOUT;

    // Certificate
    (_dio.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate =
        (HttpClient dioClient) {
      final SecurityContext sc = SecurityContext();
      sc.allowLegacyUnsafeRenegotiation = true;

      // HttpClient
      HttpClient httpClient = HttpClient(context: sc);
      httpClient.badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;

      return httpClient;
    };

    // Interceptor
    _dio.interceptors.add(DioInterceptors());
    defaultHeaders = DriverHelper.getHeaders(null, null);
    return this;
  }
}

class DioInterceptors extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra['diagnostic_started'] = DateTime.now().millisecondsSinceEpoch;
    final user = Get.find<UserStorage>();
    // Explicit media headers (for example Baidu's UA) take precedence.
    for (final entry in DioService.to.defaultHeaders.entries) {
      if (!options.headers.keys
          .any((key) => key.toLowerCase() == entry.key.toLowerCase())) {
        options.headers[entry.key] = entry.value;
      }
    }
    final server = Uri.tryParse(user.serverUrl.val);
    if (server != null &&
        MediaRequest.sameOrigin(options.uri, server) &&
        !options.uri.path.endsWith('/api/auth/login') &&
        user.token.val.isNotEmpty) {
      options.headers[HttpHeaders.authorizationHeader] = user.token.val;
    }
    return super.onRequest(options, handler);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    _log(response.requestOptions,
        status: response.statusCode,
        code: response.data is Map && response.data['code'] is num
            ? response.data['code'] as num
            : null);
    // 错误处理
    if (response.data == null) {
      response.data = {'message': '您的网络不太好, 请刷新页面重试吧', 'code': -1};
    }

    // Next
    handler.next(response);
  }

  @override
  void onError(DioError err, ErrorInterceptorHandler handler) {
    _log(err.requestOptions,
        status: err.response?.statusCode, error: err.type.name);
    return super.onError(err, handler);
  }

  void _log(RequestOptions options, {int? status, num? code, String? error}) {
    final started = options.extra['diagnostic_started'];
    const names = {'/api/auth/login': 'auth_login', '/api/me': 'me',
      '/api/fs/list': 'fs_list', '/api/fs/get': 'fs_get', '/api/fs/dirs': 'fs_dirs'};
    final elapsed = started is int ? DateTime.now().millisecondsSinceEpoch - started : 0;
    RuntimeDiagnostics.instance.record(RuntimeEvent.http_complete, {
      'api': names[options.uri.path] ?? 'other', 'httpStatus': status ?? 0,
      'status': error == null ? 'success' : error.toLowerCase().contains('timeout') ? 'timeout' : 'failed',
      'elapsed': elapsed < 250 ? 'lt250' : elapsed < 1000 ? 'lt1000' : elapsed < 5000 ? 'lt5000' : 'gte5000',
    });
    final path = options.uri.path;
    // Only fixed API names, never hosts, queries, headers or request/response bodies.
    const apis = {
      '/api/fs/list',
      '/api/fs/get',
      '/api/fs/dirs',
      '/api/auth/login',
      '/api/me'
    };
    DiagnosticLog.instance.record('http.complete', {
      'api': apis.contains(path) ? path : '[other]',
      'method': options.method,
      'status': status,
      'code': code,
      'error': error,
      if (started is int)
        'elapsed_ms': DateTime.now().millisecondsSinceEpoch - started,
    });
  }
}
