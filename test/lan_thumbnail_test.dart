import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/lan_thumbnail_store.dart';
import 'package:xlist/models/object.dart';
void main() {
 test('only private address ranges are eligible', () {
  for(final ip in ['10.0.0.1','172.16.0.1','172.31.255.254','192.168.1.2','fd00::1','::1']) {
   expect(LanThumbnailPolicy.privateAddress(InternetAddress(ip)), isTrue, reason:ip);
  }
  for(final ip in ['8.8.8.8','172.32.0.1','192.169.1.1','169.254.169.254','2001:4860:4860::8888']) {
   expect(LanThumbnailPolicy.privateAddress(InternetAddress(ip)), isFalse, reason:ip);
  }
 });
 test('hostnames must resolve exclusively to private addresses', () async {
  expect(await LanThumbnailPolicy.privateUrl('http://nas.local', lookup: (_) async => [InternetAddress('192.168.1.2')]), isTrue);
  expect(await LanThumbnailPolicy.privateUrl('http://nas.local', lookup: (_) async => [InternetAddress('192.168.1.2'),InternetAddress('8.8.8.8')]), isFalse);
  expect(await LanThumbnailPolicy.privateUrl('file:///tmp/a'), isFalse);
 });
 test('LAN cloud mounts and public Local mounts are excluded', () async {
  final cloud=ObjectModel()..provider='Aliyundrive'..rawUrl='http://192.168.1.2/video';
  expect(await LanThumbnailPolicy.eligible('http://192.168.1.2',cloud), isFalse);
  final local=ObjectModel()..provider='Local'..rawUrl='http://192.168.1.2/video';
  expect(await LanThumbnailPolicy.eligible('http://192.168.1.2',local), isTrue);
  expect(await LanThumbnailPolicy.eligible('https://8.8.8.8',local), isFalse);
  local.rawUrl='https://8.8.8.8/video';
  expect(await LanThumbnailPolicy.eligible('http://192.168.1.2',local), isFalse);
 });
 test('cache keys invalidate modified files and never expose filenames', () {
  final file=ObjectModel()..name='../video.mp4'..size=100..modified=DateTime(2026,1,1);
  final first=LanThumbnailPolicy.key(file);
  file.size=101;
  expect(first,isNot(LanThumbnailPolicy.key(file)));
  expect(first,matches(RegExp(r'^[a-f0-9]{64}$')));
  expect(LanThumbnailPolicy.directory('/folder/'),'/folder/.xlist-thumbnails');
 });
}
