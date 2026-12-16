import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/models/fs/list.dart';

void main() {
  const base = 'https://alist.example/mount';
  test('image metadata finds passwords saved without a trailing slash', () {
    expect(DownloadHelper.passwordDirectoryKey('/folder/'), '/folder');
    expect(DownloadHelper.passwordDirectoryKey('/folder'), '/folder');
    expect(DownloadHelper.passwordDirectoryKey('/'), '/');
  });

  test('list metadata supplies provider when individual files omit it', () {
    final list = FsListModel.fromJson({
      'provider': 'Aliyundrive',
      'content': [
        {'name': 'a.jpg', 'thumb': '/a.jpg'},
        {'name': 'b.jpg', 'provider': 'BaiduNetdisk'},
      ],
    });
    expect(list.content![0].provider, 'Aliyundrive');
    expect(list.content![1].provider, 'BaiduNetdisk');
    expect(FsListModel.fromJson({'content': null}).content, isNull);
  });

  test('relative and scheme-relative thumbnails preserve signed queries', () {
    final relative =
        MediaRequest.resolve('thumb/a b.jpg?sign=a%2Bb', serverUrl: base)!;
    expect(
        relative.url, 'https://alist.example/mount/thumb/a%20b.jpg?sign=a%2Bb');
    expect(MediaRequest.resolve('/thumb/a.jpg', serverUrl: base)!.url,
        'https://alist.example/thumb/a.jpg');
    expect(MediaRequest.resolve('//cdn.example/a.jpg', serverUrl: base)!.url,
        'https://cdn.example/a.jpg');
  });

  test('authenticated thumbnails receive the server token and referer', () {
    final request = MediaRequest.resolve('/thumb/private.jpg',
        serverUrl: base, token: 'private-token')!;
    expect(request.headers['Authorization'], 'private-token');
    expect(request.headers['Referer'], '$base/');
  });

  test('external hosts, ports and schemes do not receive the server token', () {
    for (final url in [
      'https://cdn.example/a.jpg',
      'http://alist.example/a.jpg',
      'https://alist.example:8443/a.jpg'
    ]) {
      expect(
          MediaRequest.resolve(url, serverUrl: base, token: 'private-token')!
              .headers
              .containsKey('Authorization'),
          isFalse);
    }
  });

  test('cloud provider headers work when list response omits provider', () {
    expect(
        MediaRequest.resolve('https://a.aliyundrive.net/a.jpg',
                serverUrl: base)!
            .headers['Referer'],
        'https://www.aliyundrive.com/');
    expect(
        MediaRequest.resolve('https://a.baidupcs.com/a.jpg', serverUrl: base)!
            .headers['User-Agent'],
        'pan.baidu.com');
    expect(
        MediaRequest.resolve('https://baidupcs.com.attacker.example/a.jpg',
                serverUrl: base)!
            .headers['User-Agent'],
        isNot('pan.baidu.com'));
  });

  test('invalid and unsupported addresses use fallback rather than loading',
      () {
    for (final value in [
      null,
      '',
      ' ',
      'javascript:alert(1)',
      'file:///tmp/test.jpg',
      'https://user:password@cdn.example/a.jpg'
    ]) {
      expect(MediaRequest.resolve(value, serverUrl: base), isNull);
    }
  });

  test('cache entries are isolated by server, account and login token', () {
    final a = MediaRequest.resolve('/a.jpg',
        serverUrl: base, account: '1', token: 'secret')!;
    final b = MediaRequest.resolve('/a.jpg',
        serverUrl: base, account: '2', token: 'secret')!;
    final c = MediaRequest.resolve('/a.jpg',
        serverUrl: base, account: '1', token: 'new-secret')!;
    expect(a.cacheKey, isNot(b.cacheKey));
    expect(a.cacheKey, isNot(c.cacheKey));
    expect(a.cacheKey, isNot(contains('secret')));
  });

}
