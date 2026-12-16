import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/server_backup.dart';
import 'package:xlist/database/entity/server_entity.dart';

void main() {
  final server = ServerEntity(
      id: 99,
      url: 'https://example.com/alist/',
      type: 0,
      username: '用户',
      password: ' pass 密码 ');
  test(
      'full backup round trip preserves password and excludes database identity',
      () {
    final text = ServerBackup.encode([server], includePasswords: true);
    expect(text, isNot(contains('"id"')));
    final copy = ServerBackup.decode(text).single;
    expect(copy.password, server.password);
    expect(copy.id, isNull);
    expect(copy.url, 'https://example.com/alist');
  });
  test('address backup excludes password and restores empty credential', () {
    final text = ServerBackup.encode([server], includePasswords: false);
    expect(text, isNot(contains('password')));
    expect(ServerBackup.decode(text).single.password, '');
  });
  test('reject incompatible and malformed backups before writing anything', () {
    for (final data in [
      <String, dynamic>{},
      {'format': 'xlist-servers', 'version': 2, 'servers': []},
      {
        'format': 'xlist-servers',
        'version': 1,
        'servers': [
          {'url': 'file:///tmp/a', 'type': 0, 'username': 'x'}
        ]
      },
      {
        'format': 'xlist-servers',
        'version': 1,
        'servers': [
          {
            'url': 'https://example.com',
            'type': 0,
            'username': 'x',
            'password': 32
          }
        ]
      }
    ]) {
      expect(
          () => ServerBackup.decode(jsonEncode(data)), throwsFormatException);
    }
  });
  test('duplicates use normalized URL and account, not imported password', () {
    final second = ServerEntity(
        url: 'https://example.com/alist',
        type: 0,
        username: '用户',
        password: 'changed');
    expect(ServerBackup.identity(server), ServerBackup.identity(second));
  });

  test('clipboard encoding round trip handles unicode and multiple servers',
      () {
    final other = ServerEntity(
        url: 'http://192.168.1.11:5244',
        type: 0,
        username: 'admin',
        password: 'x');
    final text =
        ServerBackup.encodeClipboard([server, other], includePasswords: true);
    expect(text.startsWith(ServerBackup.clipboardPrefix), isTrue);
    expect(text, isNot(contains('密码')));
    final copy = ServerBackup.decodeClipboard('  $text\n');
    expect(copy.length, 2);
    expect(copy.first.password, server.password);
    expect(copy.last.url, other.url);
  });
  test('clipboard address-only export strips password and accepts JSON paste',
      () {
    final copy = ServerBackup.decodeClipboard(
        ServerBackup.encodeClipboard([server], includePasswords: false));
    expect(copy.single.password, '');
    expect(
        ServerBackup.decodeClipboard(
                ServerBackup.encode([server], includePasswords: true))
            .single
            .password,
        server.password);
  });
  test(
      'clipboard rejects unknown versions, malformed payloads and oversized input',
      () {
    for (final text in [
      '',
      'hello',
      'xlist://servers/v2/abc',
      'xlist://servers/v1/',
      'xlist://servers/v1/%%%',
      'xlist://servers/v1/aaaa',
      'xlist://servers/v1/' + ('a' * 2800000)
    ]) {
      expect(() => ServerBackup.decodeClipboard(text), throwsFormatException);
    }
  });
  test('clipboard export enforces the import count limit', () {
    expect(
        () => ServerBackup.encodeClipboard(List.filled(201, server),
            includePasswords: true),
        throwsFormatException);
    expect(() => ServerBackup.encodeClipboard([], includePasswords: true),
        throwsFormatException);
  });
}
