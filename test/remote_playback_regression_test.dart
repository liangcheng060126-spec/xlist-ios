import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:xlist/common/utils.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/password_manager_dao.dart';
import 'package:xlist/database/dao/progress_dao.dart';
import 'package:xlist/database/dao/recent_dao.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/pages/audio_player/controller.dart';
import 'package:xlist/pages/audio_player/view.dart';
import 'package:xlist/pages/video_player/controller.dart';
import 'package:xlist/pages/video_player/view.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/storages/user_storage.dart';

class _Progress extends Fake implements ProgressDao {
  @override
  Future<ProgressEntity?> findProgressByServerIdAndPath(
          int serverId, String path, String name) async =>
      null;
  @override
  Future<int> insertProgress(ProgressEntity row) async => 1;
  @override
  Future<int> updateProgress(ProgressEntity row) async => 1;
}

class _Recent extends Fake implements RecentDao {
  @override
  Future<RecentEntity?> findRecentByServerIdAndPath(
          int serverId, String path, String name) async =>
      null;
  @override
  Future<int> insertRecent(RecentEntity row) async => 1;
}

class _Passwords extends Fake implements PasswordManagerDao {
  @override
  Future<List<PasswordManagerEntity>?> findPasswordManagerByPath(
          int serverId, String path) async =>
      [
        PasswordManagerEntity(
            serverId: serverId, path: path, password: 'folder-secret')
      ];
}

class _Db extends Fake implements XlistDatabase {
  @override
  final ProgressDao progressDao = _Progress();
  @override
  final RecentDao recentDao = _Recent();
  @override
  final PasswordManagerDao passwordManagerDao = _Passwords();
}

class _Database extends DatabaseService {
  final _db = _Db();
  @override
  XlistDatabase get database => _db;
}

class _Notifications extends PlayerNotificationService {
  final handler = PlayerNotificationHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

class _Api implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  String? failPath;
  String? rawUrl = '/d/Movies/example.mp4';
  Completer<void>? gate;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    await gate?.future;
    if (options.uri.path == failPath) {
      throw DioException(
          requestOptions: options, type: DioExceptionType.connectionError);
    }
    if (options.uri.path == '/external.srt') {
      return ResponseBody.fromString(
          '1\n00:00:01,000 --> 00:00:02,000\nHello\n', 200);
    }
    final data = options.uri.path == '/api/me'
        ? {'id': 1, 'role': 2, 'permission': 0}
        : {
            'name': (options.data['path'] as String).split('/').last,
            'type': FileType.VIDEO,
            'size': 20,
            'raw_url': (options.data['path'] as String).endsWith('.srt')
                ? '//subtitles.example.com/external.srt'
                : rawUrl,
            'related': [
              {'name': 'external.srt', 'type': 0}
            ],
          };
    return ResponseBody.fromString(jsonEncode({'code': 200, 'data': data}), 200,
        headers: {
          Headers.contentTypeHeader: ['application/json']
        });
  }

  @override
  void close({bool force = false}) {}
}

void _case(String name, WidgetTesterCallback body) {
  testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      await body(tester);
    } finally {
      unawaited(SmartDialog.dismiss(status: SmartStatus.allToast));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpWidget(const SizedBox());
      Get.reset();
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const native = MethodChannel('befovy.com/fijkplayer/923');
  const events = MethodChannel('befovy.com/fijkplayer/event/923');
  late _Api api;
  final calls = <MethodCall>[];
  String? failNative;
  List<dynamic> tracks = [];
  setUpAll(() async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-remote-regression-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    for (final box in ['GetStorage', 'PreferencesStorage', 'UserStorage']) {
      await GetStorage(box, directory.path).initStorage;
    }
  });
  setUp(() {
    Get.testMode = true;
    Get.put(PreferencesStorage());
    Get.put(UserStorage());
    Get.put(DeviceInfoService());
    Get.put<DatabaseService>(_Database());
    Get.put<PlayerNotificationService>(_Notifications());
    final user = Get.find<UserStorage>();
    user.serverUrl.val = 'https://alist.example';
    user.token.val = 'private-token';
    api = _Api();
    final dio = Get.put(DioService()).dio;
    dio.httpClientAdapter = api;
    dio.interceptors.add(DioInterceptors());
    calls.clear();
    tracks = [];
    failNative = null;
    messenger.setMockMethodCallHandler(const MethodChannel('befovy.com/fijk'),
        (call) async => call.method == 'createPlayer' ? 923 : null);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      if (call.method == failNative) {
        throw PlatformException(code: 'INIT_FAILED');
      }
      if (call.method == 'getTrackInfo') return tracks;
      if (call.method == 'setDataSource') {
        await messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'state_change',
              'old': FijkState.idle.index,
              'new': FijkState.initialized.index,
            }),
            null);
      }
      return call.method == 'setupSurface' ? 0 : null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('wakelock'), (_) async => null);
  });

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, bool video,
      {String directory = '/Movies'}) async {
    await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (_, __) => GetMaterialApp(
            builder: FlutterSmartDialog.init(),
            navigatorObservers: [FlutterSmartDialog.observer],
            home: const Scaffold())));
    final extension = video ? 'mp4' : 'mp3';
    Get.to(() => video ? const VideoPlayerPage() : const AudioPlayerPage(),
        binding: BindingsBuilder(() {
      if (video) {
        Get.put(VideoPlayerController());
      } else {
        Get.put(AudioPlayerController());
      }
    }), arguments: {
      'path': directory,
      'name': 'example.$extension',
      'fullScreen': false,
      'objects': [
        for (final name in ['example', 'next'])
          ObjectModel.fromJson({
            'name': '$name.$extension',
            'size': 20,
            'type': video ? FileType.VIDEO : FileType.AUDIO,
          })
      ],
    });
    await frames(tester);
  }

  for (final video in [true, false]) {
    final kind = video ? 'video' : 'audio';
    for (final raw in [
      '/d/Movies/example.mp4',
      '//media.example.com/movie.mp4',
      'https://alist.example/d/protected.mp4',
      'https://cdn.example.com/movie.mp4'
    ]) {
      _case('$kind resolves $raw and scopes native headers', (tester) async {
        api.rawUrl = raw;
        await open(tester, video);
        final expected =
            Uri.parse('https://alist.example/').resolve(raw).toString();
        expect(
            calls
                .singleWhere((c) => c.method == 'setDataSource')
                .arguments['url'],
            expected);
        final headers = calls
            .lastWhere((c) =>
                c.method == 'setOption' && c.arguments['key'] == 'headers')
            .arguments['str'] as String;
        expect(headers.contains('Authorization: private-token'),
            Uri.parse(expected).host == 'alist.example');
        final request =
            api.requests.singleWhere((r) => r.uri.path == '/api/fs/get');
        expect(
            request.data['path'], '/Movies/example.${video ? 'mp4' : 'mp3'}');
        expect(request.data['password'], 'folder-secret');
        expect(tester.takeException(), isNull);
      });
    }
    for (final failure in [
      'me',
      'get',
      'empty',
      'null',
      'native-options',
      'native-source'
    ]) {
      _case(
          '$kind $failure exits loading, displays error, protects actions and retries',
          (tester) async {
        if (failure == 'me') api.failPath = '/api/me';
        if (failure == 'get') api.failPath = '/api/fs/get';
        if (failure == 'empty') api.rawUrl = '';
        if (failure == 'null') api.rawUrl = null;
        if (failure == 'native-options') failNative = 'setOption';
        if (failure == 'native-source') failNative = 'setDataSource';
        await open(tester, video);
        final dynamic controller = video
            ? Get.find<VideoPlayerController>()
            : Get.find<AudioPlayerController>();
        expect(controller.isLoading.value, false);
        expect(controller.sourceError.value, isNotEmpty);
        expect(find.text('重试'), findsOneWidget);
        controller.favorite();
        controller.download();
        await tester.pump();
        expect(controller.canUseMediaActions, false);
        api.failPath = null;
        api.rawUrl = '/d/retried.mp4';
        failNative = null;
        final Future<void> retry = controller.retrySource();
        await frames(tester);
        await retry;
        expect(controller.sourceError.value, isEmpty);
        expect(controller.isLoading.value, false);
        expect(
            calls
                .lastWhere((c) => c.method == 'setDataSource')
                .arguments['url'],
            'https://alist.example/d/retried.mp4');
        expect(tester.takeException(), isNull);
      });
    }
    _case('$kind loading menu callbacks are disabled and guarded',
        (tester) async {
      api.gate = Completer<void>();
      await open(tester, video);
      final dynamic controller = video
          ? Get.find<VideoPlayerController>()
          : Get.find<AudioPlayerController>();
      expect(controller.object.value.type, isNull);
      controller.favorite();
      controller.download();
      final menu = tester.widget<PullDownButton>(find.byType(PullDownButton));
      final items = menu
          .itemBuilder(tester.element(find.byType(PullDownButton)))
          .whereType<PullDownMenuItem>();
      final guarded = items.where((item) =>
          ['favorite', 'pull_down_download_file'].contains(item.title));
      expect(guarded, hasLength(2));
      expect(guarded.every((item) => !item.enabled), true);
      api.gate!.complete();
      await frames(tester);
      expect(tester.takeException(), isNull);
    });
    _case('$kind switching preserves directory password and resolved URL',
        (tester) async {
      await open(tester, video, directory: '/Movies/');
      api.rawUrl = '//media.example.com/next.mp4';
      final dynamic controller = video
          ? Get.find<VideoPlayerController>()
          : Get.find<AudioPlayerController>();
      final Future<void> change = controller.changePlaylist(1);
      await frames(tester);
      await change;
      expect(controller.sourceError.value, isEmpty);
      expect(
          calls.lastWhere((c) => c.method == 'setDataSource').arguments['url'],
          'https://media.example.com/next.mp4');
      final request =
          api.requests.lastWhere((r) => r.uri.path == '/api/fs/get');
      expect(request.data['password'], 'folder-secret');
      expect(request.data['path'], '/Movies/next.${video ? 'mp4' : 'mp3'}');
      expect(controller.httpHeaders.containsKey('Authorization'), false);
      expect(tester.takeException(), isNull);
    });
  }

  _case('video resume and decoder switch keep the resolved absolute URL',
      (tester) async {
    await open(tester, true);
    final controller = Get.find<VideoPlayerController>();
    controller.onPaused();
    await frames(tester);
    controller.onResumed();
    final Future<void> resume = controller.player.start();
    await frames(tester);
    await resume;
    await controller.toggleDecoder();
    await frames(tester);
    expect(calls.where((c) => c.method == 'setDataSource'), hasLength(3));
    expect(
        calls.where((c) => c.method == 'setDataSource').every((c) =>
            c.arguments['url'] == 'https://alist.example/d/Movies/example.mp4'),
        true);
    expect(controller.httpHeaders['Authorization'], 'private-token');
  });

  _case(
      'cross-origin subtitles receive independent headers and directory password',
      (tester) async {
    await open(tester, true);
    final controller = Get.find<VideoPlayerController>();
    expect(controller.httpHeaders['Authorization'], 'private-token');
    controller.changeSubtitle();
    await frames(tester);
    await tester.tap(find.text('external.srt'));
    await frames(tester);
    final subtitle =
        api.requests.singleWhere((r) => r.uri.host == 'subtitles.example.com');
    expect(
        subtitle.uri.toString(), 'https://subtitles.example.com/external.srt');
    expect(
        subtitle.headers.keys
            .any((key) => key.toLowerCase() == 'authorization'),
        false);
    final metadata = api.requests.lastWhere((r) => r.uri.path == '/api/fs/get');
    expect(metadata.data['password'], 'folder-secret');
    expect(controller.subtitles, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final nativeFails in [false, true]) {
    _case('native track reads tolerate empty fields and failures: $nativeFails',
        (tester) async {
      await open(tester, true);
      if (nativeFails) failNative = 'getTrackInfo';
      tracks = [
        {'type': IjkPlayerTrackType.AUDIO, 'title': '', 'language': null},
        {'type': IjkPlayerTrackType.TIMEDTEXT, 'info': null},
        null,
      ];
      await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'event': 'state_change',
            'old': FijkState.initialized.index,
            'new': FijkState.prepared.index,
          }),
          null);
      await frames(tester);
      final controller = Get.find<VideoPlayerController>();
      expect(controller.sourceError.value, isEmpty);
      if (nativeFails) {
        expect(controller.audioTracks, isEmpty);
      } else {
        expect(controller.audioTracks.single['title'], '未知');
        expect(controller.timedTextTracks.single['title'], '未知');
      }
      expect(tester.takeException(), isNull);
    });
  }

  test('empty and absent native track fields produce safe labels', () {
    expect(CommonUtils.capitalize(''), '');
    expect(CommonUtils.formatIjkTrack(''), '未知');
    expect(CommonUtils.formatIjkTrack('und'), '未知');
    final parsed = VideoPlayerController.formatIjkTracks([
      {'type': IjkPlayerTrackType.AUDIO, 'title': ''},
      {'type': IjkPlayerTrackType.TIMEDTEXT, 'title': null, 'language': null},
      null,
    ]);
    expect(parsed['audio']!.single['title'], '未知');
    expect(parsed['audio']!.single['language'], '');
    expect(parsed['subtitles']!.single['info'], '');
  });
}
