import 'dart:convert';
import 'dart:io';
import 'dart:math';

class VmessNode {
  const VmessNode(
      {required this.id,
      required this.name,
      required this.address,
      required this.port,
      required this.uuid,
      this.transport = 'tcp',
      this.security = 'auto',
      this.tls = false,
      this.host = '',
      this.path = '',
      this.sni = '',
      this.alpn = '',
      this.headerType = 'none',
      this.dns = '1.1.1.1'});
  final String id,
      name,
      address,
      uuid,
      transport,
      security,
      host,
      path,
      sni,
      alpn,
      headerType,
      dns;
  final int port;
  final bool tls;
  String get endpoint =>
      address.contains(':') ? '[$address]:$port' : '$address:$port';
  String get fingerprint => jsonEncode([
        address.toLowerCase(),
        port,
        uuid.toLowerCase(),
        transport,
        security,
        tls,
        host,
        path,
        sni,
        alpn,
        headerType,
        dns
      ]);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'address': address,
        'port': port,
        'uuid': uuid,
        'alterId': 0,
        'transport': transport,
        'security': security,
        'tls': tls,
        'host': host,
        'path': path,
        'sni': sni,
        'alpn': alpn,
        'headerType': headerType,
        'dns': dns
      };

  factory VmessNode.fromJson(Map<String, dynamic> row) {
    String text(String key, [String fallback = '']) =>
        (row[key] ?? fallback).toString().trim();
    var address = text('address');
    if (address.startsWith('[') && address.endsWith(']'))
      address = address.substring(1, address.length - 1);
    final uuid = text('uuid');
    final port = int.tryParse(text('port')) ?? 0;
    final transport = text('transport', 'tcp').toLowerCase();
    final security = text('security', 'auto').toLowerCase();
    final header = text('headerType', 'none').toLowerCase();
    final dns = text('dns', '1.1.1.1');
    if (address.isEmpty ||
        address.length > 253 ||
        RegExp(r'[\s/\\@?#]').hasMatch(address)) {
      throw const FormatException('节点地址无效');
    }
    if (port < 1 || port > 65535) throw const FormatException('节点端口需为 1～65535');
    if (!RegExp(
            r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
        .hasMatch(uuid)) {
      throw const FormatException('VMess UUID 格式无效');
    }
    if ((int.tryParse(text('alterId', '0')) ?? -1) != 0) {
      throw const FormatException('仅支持 alterId=0 的 VMess AEAD 节点');
    }
    if (!['tcp', 'ws', 'grpc', 'httpupgrade'].contains(transport)) {
      throw const FormatException('暂支持 TCP、WebSocket、gRPC 和 HTTPUpgrade 传输');
    }
    if (!['auto', 'aes-128-gcm', 'chacha20-poly1305', 'none', 'zero']
        .contains(security)) {
      throw const FormatException('不支持此 VMess 加密方式');
    }
    if (!['none', 'http'].contains(header))
      throw const FormatException('不支持此伪装类型');
    if (InternetAddress.tryParse(dns) == null) {
      throw const FormatException('DNS 请填写 IPv4 或 IPv6 地址');
    }
    final name = text('name').isEmpty ? 'VMess · $address:$port' : text('name');
    if (name.length > 120) throw const FormatException('节点名称过长');
    return VmessNode(
        id: text('id').isEmpty ? _id() : text('id'),
        name: name,
        address: address,
        port: port,
        uuid: uuid,
        transport: transport,
        security: security,
        tls: row['tls'] == true,
        host: text('host'),
        path: text('path'),
        sni: text('sni'),
        alpn: text('alpn'),
        headerType: header,
        dns: dns);
  }

  static String _id() => List.generate(16,
          (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'))
      .join();

  static String _decode(String value) {
    final clean = value
        .replaceAll(RegExp(r'\s'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    try {
      return utf8.decode(base64.decode(base64.normalize(clean)));
    } catch (_) {
      throw const FormatException('VMess 编码无效');
    }
  }

  static VmessNode _link(String link) {
    try {
      var content = link.substring('vmess://'.length).trim();
      final fragment = content.indexOf('#');
      if (fragment >= 0) content = content.substring(0, fragment);
      final row = jsonDecode(_decode(content)) as Map<String, dynamic>;
      return _shareJson(row);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('VMess 链接内容无效');
    }
  }

  static VmessNode _shareJson(Map<String, dynamic> row) {
    final tls = (row['tls'] ?? '').toString().toLowerCase();
    if (!['', 'none', 'tls'].contains(tls))
      throw const FormatException('不支持此 TLS 类型');
    if (row['allowInsecure'] == true ||
        row['allowInsecure'] == 1 ||
        row['allowInsecure'] == '1') {
      throw const FormatException('仅支持验证证书的 TLS 节点');
    }
    return VmessNode.fromJson({
      'name': row['ps'],
      'address': row['add'],
      'port': row['port'],
      'uuid': row['id'],
      'alterId': row['aid'] ?? 0,
      'transport': row['net'] == 'raw' ? 'tcp' : row['net'] ?? 'tcp',
      'security': row['scy'] ?? 'auto',
      'tls': tls == 'tls',
      'host': row['host'],
      'path': row['path'],
      'sni': row['sni'],
      'alpn': row['alpn'],
      'headerType': row['type'] ?? 'none',
      'dns': row['dns'] ?? '1.1.1.1'
    });
  }

  static List<VmessNode> import(String value) {
    if (value.length > 256 * 1024) throw const FormatException('导入内容过大');
    var text = value.trim();
    if (text.isEmpty) throw const FormatException('请粘贴 VMess 链接或节点 JSON');
    if (text.startsWith('{') || text.startsWith('[')) {
      try {
        final json = jsonDecode(text);
        final List rows = json is List
            ? json
            : json is Map && json['nodes'] is List
                ? json['nodes']
                : [json];
        if (rows.length > 200) throw const FormatException('最多保存 200 个节点');
        final nodes = rows.map((value) {
          final row = Map<String, dynamic>.from(value as Map);
          return row.containsKey('add')
              ? _shareJson(row)
              : VmessNode.fromJson(row);
        }).toList();
        if (nodes.isEmpty) throw const FormatException('没有可导入的节点');
        return nodes;
      } on FormatException {
        rethrow;
      } catch (_) {
        throw const FormatException('节点 JSON 格式无效');
      }
    }
    if (!text.startsWith('vmess://')) text = _decode(text).trim();
    final links =
        text.split(RegExp(r'\s+')).where((part) => part.isNotEmpty).toList();
    if (links.length > 200) throw const FormatException('最多保存 200 个节点');
    if (links.any((part) => !part.startsWith('vmess://')))
      throw const FormatException('仅支持 VMess 节点');
    return links.map(_link).toList();
  }
}
