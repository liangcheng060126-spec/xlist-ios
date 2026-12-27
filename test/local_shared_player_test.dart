import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/progress_dao.dart';
import 'package:xlist/database/entity/progress_entity.dart';
import 'package:xlist/helper/local_media_playback.dart';
import 'package:xlist/pages/video_player/controller.dart';
import 'package:xlist/pages/audio_player/controller.dart';
import 'package:xlist/pages/video_player/view.dart';
import 'package:xlist/pages/audio_player/view.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/storages/user_storage.dart';
import 'package:xlist/services/picture_in_picture.dart';
import 'package:xlist/services/disc_playback.dart';
import 'package:xlist/helper/preview_helper.dart';
import 'package:xlist/constants/index.dart';

class _Progress extends Fake implements ProgressDao {
  final rows = <ProgressEntity>[];
  @override
  Future<ProgressEntity?> findProgressByServerIdAndPath(
          int serverId, String path, String name) async =>
      null;
  @override
  Future<int> insertProgress(ProgressEntity row) async {
    rows.add(row);
    return rows.length;
  }

  @override
  Future<int> updateProgress(ProgressEntity row) async => 1;
}

class _Db extends Fake implements XlistDatabase {
  _Db(this.progressDao);
  @override
  final ProgressDao progressDao;
}

class _Database extends DatabaseService {
  _Database(this._db);
  final XlistDatabase _db;
  @override
  XlistDatabase get database => _db;
}

class _Notifications extends PlayerNotificationService {
  final handler = PlayerNotificationHandler();
  @override
  PlayerNotificationHandler get audioHandler => handler;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    final directory =
        await Directory.systemTemp.createTemp('xlist-local-playback-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
    await GetStorage('UserStorage', directory.path).initStorage;
  });
  for (final mode in ['video', 'audio', 'iso', 'partial_iso', 'folders']) {
    final video = mode != 'audio',
        iso = mode.contains('iso'),
        partial = mode == 'partial_iso';
    testWidgets(
        '$mode uses the existing player offline and preserves original content URI',
        (tester) async {
      Get.testMode = true;
      Get.put(PreferencesStorage());
      if (iso) {
        Get.find<PreferencesStorage>().videoSupportTypes.val = ['mp4'];
        expect(PreviewHelper.isVideo('Movie.ISO'), true,
            reason:
                'existing saved extension lists must also recognize DVD ISO');
      }
      Get.put(UserStorage());
      Get.put(DeviceInfoService());
      final progress = _Progress();
      Get.put<DatabaseService>(_Database(_Db(progress)));
      Get.put<PlayerNotificationService>(_Notifications());
      final id = video ? 98 : 99;
      final calls = <MethodCall>[];
      final pipCalls = <MethodCall>[];
      final discCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(DiscPlaybackSession.channel,
          (call) async {
        discCalls.add(call);
        if (partial &&
            call.method == 'open' &&
            call.arguments['allowPartial'] != true) {
          throw PlatformException(
              code: 'DVD_ISO_INCOMPLETE', message: 'DVD ISO 主影片内容不完整');
        }
        return call.method == 'open'
            ? {
                'session': 'dvd-${discCalls.length}',
                'missingBytes': partial ? 2048 : 0,
                'url': 'http://127.0.0.1:12345/s/test/media'
              }
            : null;
      });
      messenger.setMockMethodCallHandler(PictureInPictureSession.channel,
          (call) async {
        pipCalls.add(call);
        if (call.method == 'supported' || call.method == 'enter') return true;
        return null;
      });
      messenger.setMockMethodCallHandler(const MethodChannel('befovy.com/fijk'),
          (call) async => call.method == 'createPlayer' ? id : null);
      messenger.setMockMethodCallHandler(
          MethodChannel('befovy.com/fijkplayer/event/$id'), (_) async => null);
      messenger.setMockMethodCallHandler(
          MethodChannel('befovy.com/fijkplayer/$id'), (call) async {
        calls.add(call);
        if (call.method == 'getTrackInfo') return <dynamic>[];
        if (call.method == 'setDataSource') {
          await messenger.handlePlatformMessage(
              'befovy.com/fijkplayer/event/$id',
              const StandardMethodCodec().encodeSuccessEnvelope({
                'event': 'state_change',
                'old': FijkState.idle.index,
                'new': FijkState.initialized.index
              }),
              null);
        }
        return call.method == 'setupSurface' ? 0 : null;
      });
      messenger.setMockMethodCallHandler(
          const MethodChannel('wakelock'), (_) async => null);
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        Get.reset();
        await tester.pump();
      });
      await tester.pumpWidget(ScreenUtilInit(
          designSize: const Size(1080, 1920),
          builder: (_, __) => GetMaterialApp(
              builder: FlutterSmartDialog.init(),
              navigatorObservers: [FlutterSmartDialog.observer],
              home: const Scaffold(body: Text('offline home')))));
      const uri =
          'content://provider/tree/primary%3AMedia/document/primary%3AMedia%2Fopaque';
      final entry = LocalEntry(
          uri: uri,
          name: iso
              ? 'movie.ISO'
              : video
                  ? '无扩展名'
                  : 'song.mp3',
          mime: video ? 'video/mp4' : 'audio/mpeg',
          size: 2048);
      const first =
          LocalEntry(name: '1', uri: 'content://provider/a', isDirectory: true);
      const second =
          LocalEntry(name: '2', uri: 'content://provider/b', isDirectory: true);
      const secondUri = 'content://provider/different-id';
      final slowRead = Completer<void>();
      var reads = 0;
      if (mode == 'folders') {
        messenger.setMockMethodCallHandler(
            SystemChannels.platform, (call) async => null);
        Get.find<PreferencesStorage>().playMode.val = PlayMode.LIST_LOOP;
        messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
          expectSync(call.method, 'list');
          if (++reads == 1) await slowRead.future;
          final isFirst = call.arguments['uri'] == first.uri;
          return [
            {
              'uri': isFirst ? uri : secondUri,
              'name': entry.name,
              'mime': 'video/mp4'
            },
            if (!isFirst)
              {'uri': 'content://provider/third', 'name': '无扩展名2.mp4'},
          ];
        });
        addTearDown(() =>
            messenger.setMockMethodCallHandler(LocalFilesApi.channel, null));
      }
      final navigation = mode == 'folders'
          ? LocalMediaPlayback.open(entry, [entry],
              directoryName: first.name,
              directoryUri: first.uri,
              siblings: const [first, second])
          : LocalMediaPlayback.open(entry, [entry]);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (partial) {
        expect(calls.where((c) => c.method == 'setDataSource'), isEmpty);
        expect(find.text('播放可读取部分'), findsOneWidget);
        await tester.tap(find.text('播放可读取部分'));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final controller = Get.find<VideoPlayerController>();
        expect(controller.sourceError.value, isEmpty);
        expect(controller.sourceWarning.value, contains('末尾'));
        expect(controller.allowPartialIso, true);
        expect(
            discCalls
                .where((c) => c.method == 'open')
                .last
                .arguments['allowPartial'],
            true);
      }
      if (video) {
        expect(find.byType(VideoPlayerPage), findsOneWidget);
        expect(Get.find<VideoPlayerController>().isLoading.value, isFalse);
      } else {
        expect(find.byType(AudioPlayerPage), findsOneWidget);
        expect(Get.find<AudioPlayerController>().isLoading.value, isFalse);
      }
      final source =
          calls.singleWhere((call) => call.method == 'setDataSource');
      expect((source.arguments as Map)['url'],
          iso ? 'http://127.0.0.1:12345/s/test/media' : uri);
      if (iso) {
        expect(discCalls.first.arguments['url'], uri);
        expect(Get.find<VideoPlayerController>().object.value.rawUrl, uri,
            reason: 'sharing and saved progress keep the original ISO URI');
      }
      expect(progress.rows.single.serverId, 0);
      expect(progress.rows.single.path, uri);
      expect(tester.takeException(), isNull);
      if (mode == 'folders') {
        final controller = Get.find<VideoPlayerController>();
        Future<void> event(Map<String, dynamic> value) async {
          await messenger.handlePlatformMessage(
              'befovy.com/fijkplayer/event/$id',
              const StandardMethodCodec().encodeSuccessEnvelope(value),
              null);
        }

        Future<void> frames() async {
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }
        }

        await event({'event': 'size_changed', 'width': 360, 'height': 640});
        await event({'event': 'prepared', 'duration': 12000});
        await frames();
        expect(controller.player.value.fullScreen, isTrue);
        expect(find.byType(TabBar), findsNothing);
        expect(ModalRoute.of(controller.fijkViewKey.currentContext!)!.isCurrent,
            isFalse,
            reason: 'the fullscreen route must cover the inline player');
        expect(controller.showPlaylist.value, isTrue);
        final stale = controller.switchByGesture(1);
        await frames();
        expect(reads, 1);
        expect(controller.loadingFolder.value, isTrue);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('正在切换文件夹，点击取消'));
        await frames();
        expect(controller.loadingFolder.value, isFalse);
        expect(controller.object.value.rawUrl, uri);
        final completed = {
          'event': 'state_change',
          'old': FijkState.started.index,
          'new': FijkState.completed.index
        };
        await event(completed);
        await frames();
        slowRead.complete();
        await frames();
        expect(await stale, isFalse);
        expect(controller.localDirectoryUri, second.uri);
        expect(controller.path, '2/');
        expect(controller.currentName.value, entry.name);
        expect(controller.currentIndex.value, 0);
        expect(controller.object.value.rawUrl, secondUri);
        expect(progress.rows.last.path, secondUri);
        expect(controller.player.value.fullScreen, isTrue);
        expect(calls.where((c) => c.method == 'setDataSource'), hasLength(2));
        await event({'event': 'size_changed', 'width': 640, 'height': 360});
        await event({'event': 'prepared', 'duration': 12000});
        await frames();
        expect(find.byType(TabBar), findsNothing);
        final switching = controller.switchByGesture(-1);
        expect(await controller.switchByGesture(-1), false);
        await frames();
        expect(await switching, true);
        expect(controller.object.value.rawUrl, uri);
        expect(controller.path, '1/');
        expect(await controller.switchByGesture(-1), false);
        await event({'event': 'size_changed', 'width': 360, 'height': 640});
        await event({'event': 'prepared', 'duration': 12000});
        await frames();
        await tester.dragFrom(const Offset(180, 580), const Offset(0, -320));
        await frames();
        expect(controller.object.value.rawUrl, secondUri);
        await controller.audioHandler.skipToPrevious();
        await frames();
        expect(controller.object.value.rawUrl, uri);
        await controller.audioHandler.skipToNext();
        await frames();
        expect(controller.object.value.rawUrl, secondUri);
        controller.playMode.val = PlayMode.PLAY_PAUSE;
        await event(completed);
        await frames();
        expect(controller.currentIndex.value, 0,
            reason: 'stop mode must not advance even with another clip');
        controller.playMode.val = PlayMode.LIST_LOOP;
        await controller.switchByGesture(1);
        await frames();
        expect(controller.currentIndex.value, 1);
        expect(await controller.switchByGesture(1), false);
        await event(completed);
        await frames();
        expect(controller.currentIndex.value, 1,
            reason: 'the parent boundary must not loop the last folder');
        await tester.pump(const Duration(seconds: 3));
        expect(controller.player.value.fullScreen, isTrue);
        controller.player.exitFullScreen();
        await frames();
        expect(find.byType(TabBar), findsOneWidget);
        await event({'event': 'prepared', 'duration': 12000});
        await frames();
        expect(controller.player.value.fullScreen, isFalse);
      } else if (video) {
        final controller = Get.find<VideoPlayerController>();
        final stateBefore = tester.state(find.byType(FijkView));
        messenger.handlePlatformMessage(
            'befovy.com/fijkplayer/event/$id',
            const StandardMethodCodec().encodeSuccessEnvelope(
                {'event': 'prepared', 'duration': 26000}),
            null);
        await tester.pump();
        final entering = controller.enterPictureInPicture();
        await tester.pump();
        await tester.pump();
        await entering;
        expect(find.byKey(const ValueKey('pip-video-only')), findsOneWidget);
        expect(find.byType(TabBar), findsNothing);
        controller.onPaused();
        await tester.pump();
        expect(controller.videoSuspended.value, false,
            reason: 'An explicitly entered PiP keeps playing');
        expect(tester.state(find.byType(FijkView)), same(stateBefore));
        expect(calls.where((c) => c.method == 'setDataSource').length, 1,
            reason:
                'PiP reuses the stream and texture, without reopening the URL');
        messenger.handlePlatformMessage(
            PictureInPictureSession.channel.name,
            const StandardMethodCodec().encodeMethodCall(MethodCall('state',
                {'id': controller.pictureInPicture.id, 'active': false})),
            null);
        await tester.pump();
        await tester.pump();
        expect(find.byType(TabBar), findsOneWidget);
        expect(tester.state(find.byType(FijkView)), same(stateBefore));
        controller.onResumed();
        controller.currentPos.value = const Duration(seconds: 7);
        final resets = calls.where((c) => c.method == 'reset').length;
        controller.onPaused();
        await tester.pump();
        await tester.pump();
        expect(controller.videoSuspended.value, true);
        expect(calls.where((c) => c.method == 'reset').length,
            greaterThan(resets));
        await controller.player.start();
        expect(calls.where((c) => c.method == 'setDataSource').length, 1,
            reason: 'Background notification play cannot reopen the stream');
        controller.onResumed();
        await tester.pump(const Duration(seconds: 1));
        expect(calls.where((c) => c.method == 'setDataSource').length, 1,
            reason: 'Returning to the foreground does not prebuffer');
        await controller.player.start();
        await tester.pump();
        expect(controller.videoSuspended.value, false);
        expect(calls.where((c) => c.method == 'setDataSource').length, 2);
        expect(
            calls.any((c) =>
                c.method == 'setOption' &&
                c.arguments['key'] == 'seek-at-start' &&
                c.arguments['long'] == 7000),
            true);
      }
      if (partial) {
        final controller = Get.find<VideoPlayerController>();
        controller.playMode.val = PlayMode.SINGLE_LOOP;
        controller.showPlaylist.value = true;
        final count = calls.length;
        await messenger.handlePlatformMessage(
            'befovy.com/fijkplayer/event/$id',
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'state_change',
              'old': FijkState.started.index,
              'new': FijkState.completed.index
            }),
            null);
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.sourceWarning.value, contains('播放已停止'));
        expect(
            calls
                .skip(count)
                .where((c) => c.method == 'start' || c.method == 'seekTo'),
            isEmpty,
            reason: 'partial EOF stops instead of restarting a loop');
      }
      Get.back();
      await tester.pumpAndSettle();
      await navigation;
      await tester.pumpWidget(const SizedBox());
      Get.reset();
      await tester.pump();
      expect(tester.takeException(), isNull);
      messenger.setMockMethodCallHandler(PictureInPictureSession.channel, null);
      messenger.setMockMethodCallHandler(DiscPlaybackSession.channel, null);
    }, timeout: const Timeout(Duration(seconds: 20)));
  }
}
