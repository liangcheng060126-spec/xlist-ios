import 'package:xlist/constants/index.dart';

class DriverHelper {
  /// AVFoundation needs only overrides. Compare values as well as header names.
  static Map<String, String> nativeHeaders(Map<String, String> headers) =>
      Map.fromEntries(headers.entries.where((entry) => !DEFAULT_HEADERS.entries
          .any((standard) =>
              standard.key.toLowerCase() == entry.key.toLowerCase() &&
              standard.value == entry.value)));

  /// 默认请求头
  static const Map<String, String> DEFAULT_HEADERS = {
    'User-Agent':
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36',
    'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7'
  };

  /// 获取请求头
  /// [provider] 云盘提供商
  /// [url] 下载地址
  static Map<String, String> getHeaders(String? provider, String? url) {
    Map<String, String> headers = {};

    // 获取域名
    String host = '';
    if (url != null) host = Uri.tryParse(url)?.host.toLowerCase() ?? '';

    // 阿里云盘
    if ((provider?.startsWith(Provider.ALIYUN_DRIVE) ?? false) ||
        host == 'aliyundrive.net' ||
        host.endsWith('.aliyundrive.net') ||
        host == 'alipan.com' ||
        host.endsWith('.alipan.com')) {
      headers = {'Referer': 'https://www.aliyundrive.com/'};
    }

    // 百度网盘
    if ((provider?.startsWith(Provider.BAIDU) ?? false) ||
        host == 'baidupcs.com' ||
        host.endsWith('.baidupcs.com')) {
      headers = {'User-Agent': 'pan.baidu.com'};
    }

    return Map.from(DEFAULT_HEADERS)..addAll(headers);
  }
}
