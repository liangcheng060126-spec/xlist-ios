import 'dart:convert';
import 'package:xlist/database/entity/server_entity.dart';

class ServerBackup {
  static const clipboardPrefix = 'xlist://servers/v1/';
  static const maxBytes = 2 * 1024 * 1024;

  /// Versioned UTF-8 / Base64URL transport. Encoding is not encryption.
  static String encodeClipboard(List<ServerEntity> servers,
      {required bool includePasswords}) {
    final json = encode(servers, includePasswords: includePasswords);
    decode(json); // Apply the same count and byte limits before export.
    return clipboardPrefix +
        base64Url.encode(utf8.encode(json)).replaceAll('=', '');
  }

  static List<ServerEntity> decodeClipboard(String text) {
    final value = text.trim();
    if (value.length > ((maxBytes + 2) ~/ 3) * 4 + clipboardPrefix.length) {
      throw const FormatException('配置内容不能超过 2 MB');
    }
    if (value.startsWith('{')) return decode(value);
    if (!value.startsWith(clipboardPrefix)) {
      throw const FormatException('请粘贴 Xlist 编码配置或导出的 JSON 内容');
    }
    final payload = value.substring(clipboardPrefix.length);
    if (payload.isEmpty ||
        !RegExp(r'^[A-Za-z0-9_-]+={0,2}$').hasMatch(payload)) {
      throw const FormatException('服务器编码内容无效');
    }
    try {
      return decode(
          utf8.decode(base64Url.decode(base64Url.normalize(payload))));
    } on FormatException {
      throw const FormatException('服务器编码内容无效或版本不受支持');
    }
  }

  static String normalizeUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('服务器地址必须是有效的 HTTP 或 HTTPS 地址');
    }
    return uri.toString().replaceAll(RegExp(r'/+$'), '');
  }

  static String identity(ServerEntity s) =>
      jsonEncode([normalizeUrl(s.url), s.username]);
  static String encode(List<ServerEntity> servers,
          {required bool includePasswords}) =>
      const JsonEncoder.withIndent('  ').convert({
        'format': 'xlist-servers',
        'version': 1,
        'servers': servers
            .map((s) => {
                  'url': s.url,
                  'type': s.type,
                  'username': s.username,
                  if (includePasswords) 'password': s.password
                })
            .toList(),
      });
  static List<ServerEntity> decode(String text) {
    if (utf8.encode(text).length > 2 * 1024 * 1024)
      throw const FormatException('配置文件不能超过 2 MB');
    final value = jsonDecode(text.replaceFirst(RegExp(r'^\uFEFF'), ''));
    if (value is! Map ||
        value['format'] != 'xlist-servers' ||
        value['version'] != 1 ||
        value['servers'] is! List) {
      throw const FormatException('不是受支持的 Xlist 服务器配置文件');
    }
    final rows = value['servers'] as List;
    if (rows.isEmpty || rows.length > 200)
      throw const FormatException('一次可导入 1～200 个服务器');
    return rows.map((row) {
      if (row is! Map ||
          row['url'] is! String ||
          row['username'] is! String ||
          (row['password'] != null && row['password'] is! String) ||
          row['type'] != 0) {
        throw const FormatException('服务器配置字段无效');
      }
      if ((row['url'] as String).length > 4096 ||
          (row['username'] as String).length > 1024 ||
          ((row['password'] ?? '') as String).length > 4096)
        throw const FormatException('配置字段过长');
      return ServerEntity(
          url: normalizeUrl(row['url']),
          type: 0,
          username: row['username'],
          password: row['password'] ?? '');
    }).toList();
  }
}
