import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:xlist/helper/driver_helper.dart';

/// One policy for relative media URLs, provider headers and account-safe caches.
class MediaRequest {
  final String url;
  final Map<String, String> headers;
  final String cacheKey;

  const MediaRequest._(this.url, this.headers, this.cacheKey);
  Map<String, String> get nativeHeaders => DriverHelper.nativeHeaders(headers);

  static MediaRequest? resolve(
    String? value, {
    required String serverUrl,
    String token = '',
    String account = '',
    String? provider,
  }) {
    if (value == null || value.trim().isEmpty) return null;
    final base = Uri.tryParse(serverUrl.replaceAll(RegExp(r'/+$'), '') + '/');
    final input = Uri.tryParse(value.trim());
    if (base == null || input == null) return null;
    final uri = base.resolveUri(input);
    if (!['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) return null;
    final headers = Map<String, String>.from(
      DriverHelper.getHeaders(provider, uri.toString()),
    );
    // A cloud CDN must never receive the Alist login token.
    if (sameOrigin(uri, base)) {
      if (token.isNotEmpty) headers['Authorization'] = token;
      headers.putIfAbsent('Referer', () => base.toString());
    }
    final key = sha256
        .convert(utf8.encode(
          '$serverUrl|$account|$token|$uri|${headers['Referer'] ?? ''}',
        ))
        .toString();
    return MediaRequest._(uri.toString(), headers, 'media-$key');
  }

  static bool sameOrigin(Uri a, Uri b) =>
      a.scheme == b.scheme && a.host == b.host && a.port == b.port;
}
