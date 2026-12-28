import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/driver_helper.dart';

void main() {
  test(
      'native requests discard exact defaults and preserve provider UA overrides',
      () {
    final normal = MediaRequest.resolve('https://cdn.example/video',
        serverUrl: 'https://alist.example')!;
    expect(normal.nativeHeaders, isEmpty);
    final baidu = MediaRequest.resolve('https://a.baidupcs.com/video',
        serverUrl: 'https://alist.example')!;
    expect(baidu.nativeHeaders, {'User-Agent': 'pan.baidu.com'});
    expect(
        DriverHelper.nativeHeaders({
          'user-agent': DriverHelper.DEFAULT_HEADERS['User-Agent']!,
          'accept-language': 'en-GB',
          'Authorization': 'provider-token',
        }),
        {'accept-language': 'en-GB', 'Authorization': 'provider-token'});
  });
  test('protected image endpoint serves PNG with resolved request headers',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNQaLgDAAJAAX2IST1/AAAAAElFTkSuQmCC');
    final baseUrl = 'http://127.0.0.1:${server.port}';
    final subscription = server.listen((request) async {
      final allowed = request.headers.value('Authorization') == 'token' &&
          request.headers.value('Referer') == '$baseUrl/';
      request.response.statusCode = allowed ? 200 : 403;
      if (allowed) {
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(png);
      }
      await request.response.close();
    });
    final dio = Dio();
    try {
      final request = MediaRequest.resolve('/thumbnail.png',
          serverUrl: baseUrl, token: 'token')!;
      await expectLater(dio.get(request.url), throwsA(isA<DioException>()));
      final response = await dio.get<List<int>>(request.url,
          options: Options(
              headers: request.headers, responseType: ResponseType.bytes));
      expect(response.statusCode, 200);
      expect(response.data, png);
      final codec =
          await ui.instantiateImageCodec(Uint8List.fromList(response.data!));
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 1);
      expect(frame.image.height, 1);
      frame.image.dispose();
      codec.dispose();
    } finally {
      dio.close(force: true);
      await subscription.cancel();
      await server.close(force: true);
    }
  });
}
