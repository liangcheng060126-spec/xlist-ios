import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'package:xlist/models/object.dart';

// A real 1x1 JPEG, encoded by Pillow (including valid tables and scan data).
final _jpeg = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AL+AD//Z');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only private address ranges are eligible', () {
    for (final ip in [
      '10.0.0.1',
      '172.16.0.1',
      '172.31.255.254',
      '192.168.1.2',
      'fd00::1',
      '::1'
    ]) {
      expect(LanThumbnailPolicy.privateAddress(InternetAddress(ip)), isTrue,
          reason: ip);
    }
    for (final ip in [
      '8.8.8.8',
      '172.32.0.1',
      '192.169.1.1',
      '169.254.169.254',
      '2001:4860:4860::8888'
    ]) {
      expect(LanThumbnailPolicy.privateAddress(InternetAddress(ip)), isFalse,
          reason: ip);
    }
  });
  test('hostnames must resolve exclusively to private addresses', () async {
    expect(
        await LanThumbnailPolicy.privateUrl('http://nas.local',
            lookup: (_) async => [InternetAddress('192.168.1.2')]),
        isTrue);
    expect(
        await LanThumbnailPolicy.privateUrl('http://nas.local',
            lookup: (_) async =>
                [InternetAddress('192.168.1.2'), InternetAddress('8.8.8.8')]),
        isFalse);
    expect(await LanThumbnailPolicy.privateUrl('file:///tmp/a'), isFalse);
  });
  test('LAN cloud mounts and public Local mounts are excluded', () async {
    final cloud = ObjectModel()
      ..provider = 'Aliyundrive'
      ..rawUrl = 'http://192.168.1.2/video';
    expect(await LanThumbnailPolicy.eligible('http://192.168.1.2', cloud),
        isFalse);
    final local = ObjectModel()
      ..provider = 'Local'
      ..rawUrl = 'http://192.168.1.2/video';
    expect(
        await LanThumbnailPolicy.eligible('http://192.168.1.2', local), isTrue);
    expect(
        await LanThumbnailPolicy.eligible('https://8.8.8.8', local), isFalse);
    local.rawUrl = 'https://8.8.8.8/video';
    expect(await LanThumbnailPolicy.eligible('http://192.168.1.2', local),
        isFalse);
  });
  test('cache keys invalidate modified files and never expose filenames', () {
    final file = ObjectModel()
      ..name = '../video.mp4'
      ..size = 100
      ..modified = DateTime(2026, 1, 1);
    final first = LanThumbnailPolicy.key(file);
    file.size = 101;
    expect(first, isNot(LanThumbnailPolicy.key(file)));
    expect(first, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(
        LanThumbnailPolicy.directory('/folder/'), '/folder/.xlist-thumbnails');
  });
  test('image namespace is independent and video frame-v1 remains stable', () {
    final file = ObjectModel()
      ..name = 'photo.jpg'
      ..size = 123
      ..modified = DateTime.utc(2026, 1, 2);
    expect(
        LanThumbnailPolicy.imageKey(file), isNot(LanThumbnailPolicy.key(file)));
    expect(
        LanThumbnailPolicy.imageKey(file), matches(RegExp(r'^[a-f0-9]{64}$')));
    final first = LanThumbnailPolicy.imageKey(file);
    file.size = 124;
    expect(LanThumbnailPolicy.imageKey(file), isNot(first));
  });
  test('NAS thumbnail validation rejects incomplete and oversized JPEGs', () {
    expect(LanThumbnailStore.jpeg(_jpeg), isTrue);
    expect(LanThumbnailStore.jpeg([255, 216, 0, 0]), isFalse);
    expect(LanThumbnailStore.jpeg(List.filled(512 * 1024 + 1, 255)), isFalse);
  });
  test('NAS JPEGs need a real bounded decode, not just valid markers',
      () async {
    expect(await LanThumbnailStore.decodableJpeg(_jpeg), isTrue);
    final corrupt = [255, 216, 0, 0, 255, 217];
    expect(LanThumbnailStore.jpeg(corrupt), isTrue);
    expect(await LanThumbnailStore.decodableJpeg(corrupt), isFalse);
  });
}
