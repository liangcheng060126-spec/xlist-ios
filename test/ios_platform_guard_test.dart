import 'dart:io';

import 'package:dio/dio.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:sqflite/sqflite.dart' as sql;
import 'package:xlist/common/platform_features.dart';
import 'package:xlist/components/bottom_sheet/more_bottom_sheet.dart';
import 'package:xlist/components/favorite_shortcut.dart';
import 'package:xlist/components/local_files_shortcut.dart';
import 'package:xlist/components/object_grid/object_grid_component.dart';
import 'package:xlist/components/object_list/object_list_component.dart';
import 'package:xlist/components/object_thumbnail.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/helper/download_helper.dart';
import 'package:xlist/helper/fijk_helper.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/pages/homepage/controller.dart';
import 'package:xlist/pages/homepage/playlist_page.dart';
import 'package:xlist/pages/homepage/view.dart';
import 'package:xlist/pages/setting/controller.dart';
import 'package:xlist/pages/setting/preview/video/controller.dart';
import 'package:xlist/pages/setting/preview/video/view.dart';
import 'package:xlist/pages/setting/view.dart';
import 'package:xlist/pages/video_player/controller.dart';
import 'package:xlist/pages/video_player/view.dart';
import 'package:xlist/pages/audio_player/controller.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/dio_service.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/disc_playback.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/services/proxy_service.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/storages/index.dart';

// Keep the real page/controller state, with network/database startup omitted.
class _Home extends HomepageController {
  @override
  // Omit the real controller's database/network startup in this UI fixture.
  // ignore: must_call_super
  void onInit() {}
}

class _Settings extends SettingController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _Video extends VideoPlayerController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _Notifications extends PlayerNotificationService {
  final handler = PlayerNotificationHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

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
      [];
}

class _SqlDatabase extends Fake implements sql.Database {
  @override
  Future<List<Map<String, Object?>>> query(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset}) async =>
      [
        {'name': 'disc.ISO', 'path': '/', 'type': FileType.VIDEO, 'size': 10},
        {'name': 'movie.mp4', 'path': '/', 'type': FileType.VIDEO, 'size': 10},
        {'name': 'song.mp3', 'path': '/', 'type': FileType.AUDIO, 'size': 10},
      ];
}

class _Db extends Fake implements XlistDatabase {
  @override
  final sql.Database database = _SqlDatabase();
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

Widget _app(Widget page) => ScreenUtilInit(
    designSize: const Size(1080, 1920),
    builder: (_, __) => GetMaterialApp(home: page));

void _testIosWidgets(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      Get.reset();
      await tester.pump();
      // Flutter verifies debug globals before the outer test tearDown runs.
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  const native = MethodChannel('befovy.com/fijkplayer/831');
  const events = MethodChannel('befovy.com/fijkplayer/event/831');
  const root = MethodChannel('befovy.com/fijk');
  final androidCalls = <MethodCall>[];
  final iosThumbnailCalls = <MethodCall>[];
  final androidChannels = [
    DiscPlaybackSession.channel,
    VideoThumbnailCache.storageChannel,
    const MethodChannel('flutter.baseflow.com/permissions/methods'),
  ];

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('xlist-ios-guards-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    for (final name in ['GetStorage', 'PreferencesStorage', 'UserStorage']) {
      await GetStorage(name, directory.path).initStorage;
    }
  });

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    Get.testMode = true;
    Get.put(PreferencesStorage());
    Get.put(UserStorage());
    Get.put(CommonStorage());
    Get.put(DeviceInfoService());
    Get.find<UserStorage>().serverUrl.val = 'https://alist.example';
    Get.find<UserStorage>().token.val = 'private-token';
    androidCalls.clear();
    iosThumbnailCalls.clear();
    messenger.setMockMethodCallHandler(
        const MethodChannel('io.xlist/video_thumbnail'), (call) async {
      iosThumbnailCalls.add(call);
      return null;
    });
    for (final channel in androidChannels) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        androidCalls.add(call);
        return null;
      });
    }
    messenger.setMockMethodCallHandler(
        root, (call) async => call.method == 'createPlayer' ? 831 : null);
    messenger.setMockMethodCallHandler(native, (_) async => null);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('wakelock'), (_) async => null);
  });

  tearDown(() async {
    Get.reset();
    debugDefaultTargetPlatformOverride = null;
    for (final channel in [...androidChannels, root, native, events]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('platform flag follows Flutter override and missing device info is safe',
      () {
    expect(supportsAndroidNativeFeatures, isFalse);
    expect(DeviceInfoService.to.iosInfo, isNull);
    expect(DeviceInfoService.to.isIpad, isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(supportsAndroidNativeFeatures, isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });

  for (final layout in ['empty', 'grid', 'list']) {
    _testIosWidgets(
        'iOS home $layout exposes the local shortcut and preserves favorites',
        (tester) async {
      final home = Get.put<HomepageController>(_Home());
      home.isFirstLoading.value = false;
      home.serverId.value = layout == 'empty' ? 0 : 1;
      home.layoutType.value =
          layout == 'list' ? LayoutType.LIST : LayoutType.GRID;
      await tester.pumpWidget(_app(const HomeFilesPage()));
      await tester.pumpAndSettle();
      expect(find.byType(LocalFilesShortcut), findsOneWidget);
      expect(find.text('本地文件'), findsOneWidget);
      if (layout == 'grid') {
        final grid = tester
            .widget<ObjectGridComponent>(find.byType(ObjectGridComponent));
        expect(grid.shortcuts, hasLength(1));
        expect(grid.shortcuts.single, isA<LocalFilesShortcut>());
        expect(grid.leading, isA<FavoriteShortcut>());
        expect(find.byType(FavoriteShortcut), findsOneWidget);
      } else if (layout == 'list') {
        final list = tester
            .widget<ObjectListComponent>(find.byType(ObjectListComponent));
        expect(list.shortcuts, hasLength(1));
        expect(list.shortcuts.single, isA<LocalFilesShortcut>());
        expect(list.leading, isA<FavoriteShortcut>());
      } else {
        expect(find.text('homepage_empty_server_title'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  _testIosWidgets('iOS settings renders all sections without a ProxyService',
      (tester) async {
    Get.put<SettingController>(_Settings());
    expect(Get.isRegistered<ProxyService>(), isFalse);
    await tester.pumpWidget(_app(const SettingPage(embedded: true)));
    await tester.pumpAndSettle();
    for (final title in ['本地缩略图缓存', '内置代理', '局域网网页端', '局域网分享']) {
      expect(find.text(title, skipOffstage: false), findsNothing);
    }
    expect(find.text('本地文件', skipOffstage: false), findsOneWidget);
    expect(find.text('手势设置', skipOffstage: false), findsOneWidget);
    expect(find.text('局域网目录缩略图缓存', skipOffstage: false), findsOneWidget);
    expect(find.text('清理手机缩略图与图片缓存', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  _testIosWidgets(
      'iOS folder menu preserves other actions and hides LAN sharing',
      (tester) async {
    await tester.pumpWidget(_app(Scaffold(
        body: MoreBottomSheet(
            path: '/',
            tag: '',
            source: PageSource.HOMEPAGE,
            userInfo: UserModel.fromJson({'role': 2, 'permission': 0}),
            object: ObjectModel.fromJson(
                {'name': 'folder', 'is_dir': true, 'type': 1})))));
    await tester.pumpAndSettle();
    expect(find.text('局域网分享文件夹'), findsNothing);
    expect(find.text('在主页面隐藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  _testIosWidgets(
      'iOS video menu hides LAN sharing while retaining player actions',
      (tester) async {
    Get.put<PlayerNotificationService>(_Notifications());
    await tester.pumpWidget(_app(const Scaffold(body: Text('home'))));
    Get.to(() => const VideoPlayerPage(),
        arguments: {'path': '/', 'name': 'movie.mp4', 'fullScreen': false},
        binding:
            BindingsBuilder(() => Get.put<VideoPlayerController>(_Video())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final finder = find.byType(PullDownButton);
    final button = tester.widget<PullDownButton>(finder.first);
    final titles = button
        .itemBuilder(tester.element(finder.first))
        .whereType<PullDownMenuItem>()
        .map((item) => item.title);
    expect(titles, isNot(contains('局域网分享本集')));
    expect(titles, contains('手势设置'));
    expect(tester.takeException(), isNull);
    Get.back();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  test('ISO is blocked even when saved in user extension preferences',
      () async {
    Get.find<PreferencesStorage>().videoSupportTypes.val = ['mp4', 'iso'];
    expect(PreviewHelper.isVideo('Movie.ISO'), isFalse);
    expect(PreviewHelper.isVideo('movie.mp4'), isTrue);
    final session = DiscPlaybackSession();
    await expectLater(
        session.prepare('Movie.ISO', 'https://alist.example/a', {}),
        throwsUnsupportedError);
    await session.prepare('movie.mp4', 'https://alist.example/b', {});
    await session.dispose();
    expect(androidCalls, isEmpty);
  });

  _testIosWidgets('iOS playlist removes historical ISO entries',
      (tester) async {
    Get.put<DatabaseService>(_Database());
    await tester.pumpWidget(_app(const PlaylistPage()));
    await tester.pumpAndSettle();
    expect(find.text('disc.ISO'), findsNothing);
    expect(find.text('movie.mp4'), findsOneWidget);
    expect(find.text('song.mp3'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  _testIosWidgets('iOS video settings omit ISO from selectable extensions',
      (tester) async {
    Get.put(SettingVideoController());
    await tester.pumpWidget(_app(const SettingVideoPage()));
    await tester.pumpAndSettle();
    expect(find.text('iso', skipOffstage: false), findsNothing);
    expect(find.text('mp4', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('iOS cache and sandbox permission never call Android native channels',
      () async {
    final cache = VideoThumbnailCache();
    final video = ObjectModel.fromJson({'name': 'movie.mp4', 'type': 2});
    expect(await cache.forObject('/', video), isNull);
    expect(
        await cache.forLocal(
            uri: 'file:///sandbox/movie.mp4',
            name: 'movie.mp4',
            size: 10,
            modified: 1),
        isNull);
    expect(
        iosThumbnailCalls.map((c) => c.method), everyElement('cacheDirectory'));
    expect(iosThumbnailCalls, isNotEmpty);
    expect(await DownloadHelper.checkPermissionStorage(), isTrue);
    expect(androidCalls, isEmpty);
  });

  _testIosWidgets(
      'iOS video thumbnail without a server image falls back to icon',
      (tester) async {
    final video = ObjectModel.fromJson({'name': 'movie.mp4', 'type': 2});
    await tester.pumpWidget(_app(Scaffold(
        body: ObjectThumbnail(object: video, size: 64, parentPath: '/'))));
    await tester.pumpAndSettle();
    expect(find.byType(Icon), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(androidCalls, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  _testIosWidgets(
      'iOS server thumbnail keeps scoped headers and icon error fallback',
      (tester) async {
    final video = ObjectModel.fromJson(
        {'name': 'movie.mp4', 'type': 2, 'thumb': '/protected-cover.jpg'});
    await tester.pumpWidget(_app(Scaffold(
        body: ObjectThumbnail(object: video, size: 64, parentPath: '/'))));
    await tester.pump();
    final image =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
    expect(image.imageUrl, 'https://alist.example/protected-cover.jpg');
    expect(image.httpHeaders?['Authorization'], 'private-token');
    final fallback = image.errorWidget!(
        tester.element(find.byType(CachedNetworkImage)),
        image.imageUrl,
        Exception('unavailable'));
    expect(fallback, isA<StatefulWidget>(),
        reason:
            'iOS server cover failure offers native frame generation before icon');
    await tester.pumpWidget(_app(Scaffold(body: fallback)));
    await tester.pumpAndSettle();
    expect(iosThumbnailCalls.map((call) => call.method),
        contains('cacheDirectory'));
    expect(find.byType(Icon), findsOneWidget,
        reason: 'An unavailable native adapter still ends in the file icon');
    expect(androidCalls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('notification artwork resolves independently from playback headers', () {
    for (final url in [
      'https://cdn.example/cover.jpg',
      '//cdn.example/a.jpg'
    ]) {
      final art = MediaRequest.resolve(url,
          serverUrl: 'https://alist.example', token: 'private-token')!;
      expect(art.headers.keys.map((key) => key.toLowerCase()),
          isNot(contains('authorization')));
    }
    final art = MediaRequest.resolve('/cover.jpg',
        serverUrl: 'https://alist.example', token: 'private-token')!;
    expect(art.url, 'https://alist.example/cover.jpg');
    expect(art.headers['Authorization'], 'private-token');
    expect(
        MediaRequest.resolve('', serverUrl: 'https://alist.example'), isNull);
  });

  for (final video in [true, false]) {
    _testIosWidgets(
        '${video ? 'video' : 'audio'} notification scopes real MediaItem artwork headers',
        (tester) async {
      Get.put<DatabaseService>(_Database());
      final notifications = _Notifications();
      Get.put<PlayerNotificationService>(notifications);
      final dio = DioService();
      final name = video ? 'movie.mp4' : 'song.mp3';
      dio.dio.interceptors
          .add(InterceptorsWrapper(onRequest: (options, handler) {
        handler.resolve(Response(requestOptions: options, data: {
          'code': 200,
          'data': options.path.endsWith('/api/me')
              ? {'id': 1, 'role': 2, 'permission': 0}
              : {
                  'name': name,
                  'type': video ? FileType.VIDEO : FileType.AUDIO,
                  'size': 10,
                  'raw_url': 'https://alist.example/$name'
                }
        }));
      }));
      Get.put(dio);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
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
        if (call.method == 'getTrackInfo') {
          throw PlatformException(code: 'TRACKS_UNAVAILABLE');
        }
        return null;
      });
      await tester.pumpWidget(_app(const Scaffold(body: Text('home'))));
      Get.to(() => const Scaffold(body: Text('playback')),
          arguments: {'path': '/', 'name': name, 'fullScreen': false},
          binding: BindingsBuilder(() {
        if (video) {
          Get.put(VideoPlayerController());
        } else {
          Get.put(AudioPlayerController());
        }
      }));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final dynamic controller = video
          ? Get.find<VideoPlayerController>()
          : Get.find<AudioPlayerController>();
      expect(controller.isLoading.value, isFalse);
      expect(
          calls.where((call) => call.method == 'setDataSource'), hasLength(1));
      controller.httpHeaders['Authorization'] = 'stream-only-secret';
      Future<void> event(Map<String, dynamic> data) async {
        await messenger.handlePlatformMessage(events.name,
            const StandardMethodCodec().encodeSuccessEnvelope(data), null);
        await tester.pump();
      }

      var duration = 1000;
      for (final cover in ['https://cdn.example/cover.jpg', '/cover.jpg', '']) {
        controller.object.value = ObjectModel.fromJson({
          ...((controller.object.value as ObjectModel).toJson()),
          'thumb': cover,
        });
        await event({'event': 'prepared', 'duration': duration++});
        await event({
          'event': 'state_change',
          'old': FijkState.idle.index,
          'new': FijkState.prepared.index
        });
        final item = notifications.handler.mediaItem.value!;
        expect(item.artHeaders?['Authorization'],
            cover == '/cover.jpg' ? 'private-token' : isNull);
        expect(
            item.artUri?.toString(),
            cover.isEmpty
                ? isNull
                : cover.startsWith('/')
                    ? 'https://alist.example/cover.jpg'
                    : cover);
      }
      expect(androidCalls, isEmpty);
      expect(tester.takeException(), isNull,
          reason: 'track metadata failure must not interrupt playback');
      Get.back();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      dio.dio.close(force: true);
    });
  }

  test('iOS decoder config uses VideoToolbox and omits MediaCodec options',
      () async {
    final options = <String, dynamic>{};
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'setOption') {
        final args = Map<String, dynamic>.from(call.arguments);
        options[args['key']] = args['long'] ?? args['str'];
      }
      return null;
    });
    final player = FijkPlayer();
    try {
      await FijkHelper.setFijkOption(player, hardwareDecode: true);
      expect(options['videotoolbox'], 1);
      expect(options.containsKey('mediacodec'), isFalse);
      expect(options.containsKey('mediacodec-hevc'), isFalse);
      expect(options['enable-accurate-seek'], 1);
      await FijkHelper.setFijkOption(player, hardwareDecode: false);
      expect(options['videotoolbox'], 0);
    } finally {
      await player.release();
    }
  });

  test('notification service falls back when native AudioService init fails',
      () async {
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.ryanheise.audio_service'), (_) async {
      throw PlatformException(code: 'INIT_FAILED');
    });
    try {
      final service = await PlayerNotificationService().init();
      expect(service.audioHandler, isA<PlayerNotificationHandler>());
      service.audioHandler.mediaItem.add(null);
    } finally {
      messenger.setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_service'), null);
    }
  });
}
