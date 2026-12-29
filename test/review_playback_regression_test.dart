import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:wakelock/wakelock.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/progress_dao.dart';
import 'package:xlist/database/entity/progress_entity.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/pages/audio_player/controller.dart';
import 'package:xlist/pages/video_player/controller.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/services/picture_in_picture.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/storages/user_storage.dart';

class _Progress extends Fake implements ProgressDao {
  Completer<void>? findGate, insertGate;
  int? savedPosition;
  int finds = 0, inserts = 0, updates = 0;
  @override
  Future<ProgressEntity?> findProgressByServerIdAndPath(
      int serverId, String path, String name) async {
    finds++;
    await findGate?.future;
    return null;
  }

  @override
  Future<int> insertProgress(ProgressEntity row) async {
    inserts++;
    await insertGate?.future;
    return inserts;
  }

  @override
  Future<int> updateProgress(ProgressEntity row) async {
    savedPosition = row.currentPos;
    return ++updates;
  }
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
    final directory = await Directory.systemTemp.createTemp('review-playback-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    await GetStorage('PreferencesStorage', directory.path).initStorage;
    await GetStorage('UserStorage', directory.path).initStorage;
  });
  for (final scenario in [
    'video_initial_background',
    'video_switch_background',
    'video_cancel_candidate',
    'video_reacquire',
    'audio_find_close',
    'audio_insert_close',
    'audio_source_failure',
    'audio_switch_close',
    'audio_retry_close',
    'pip_background',
    'pip_rebuild',
    'pip_double_background',
    'av_completed_foreground',
    'av_completed_extensionless',
    'av_completed_foreground_stop',
    'av_completed_background_stop',
    'av_completed_single',
    'av_completed_list',
    'av_fallback_background',
    'av_fallback_throw',
    'av_fallback_timeout',
    'sample_restore',
    'sample_closed',
    'sample_completed_stop',
    'sample_completed_single',
    'sample_completed_list',
    'sample_completed_foreground',
    'sample_PIP_RENDER_FAILED',
    'sample_PIP_DISPLAY_TIMEOUT',
    'sample_PIP_DISPLAY_STALLED',
    'sample_PIP_CLOCK_STALLED',
    'sample_PIP_FRAME_TIMEOUT',
    'sample_PIP_DECODE_FAILED',
    'sample_PIP_SOURCE_STALLED',
    'sample_PIP_RENDERER_STALLED',
    'sample_PIP_CONVERSION_FAILED',
    'sample_PIP_SUBSCRIPTION_LOST',
    'sample_failure_paused',
    'video_suspended_retry',
    'audio_second_retry',
  ]) {
    testWidgets('review regression: $scenario', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        Get.testMode = true;
        final audio = scenario.startsWith('audio');
        Get.put(PreferencesStorage());
        Get.find<PreferencesStorage>().isAutoPlay.val = false;
        Get.put(UserStorage());
        Get.put(DeviceInfoService());
        final progress = _Progress();
        if (scenario == 'audio_find_close' ||
            scenario == 'video_initial_background')
          progress.findGate = Completer<void>();
        if (scenario == 'audio_insert_close')
          progress.insertGate = Completer<void>();
        Get.put<DatabaseService>(_Database(_Db(progress)));
        Get.put<PlayerNotificationService>(_Notifications());
        const id = 790;
        const first = 'xlist-local://external/one';
        const second = 'xlist-local://external/two';
        final extension = audio
            ? 'mp3'
            : scenario.startsWith('sample_')
                ? 'mkv'
                : 'mp4';
        final extensionless = scenario == 'av_completed_extensionless';
        final fileSuffix =
            scenario.startsWith('av_') && !extensionless ? '.mp4' : '';
        final firstFile = 'file:///external/one$fileSuffix';
        final secondFile = 'file:///external/two$fileSuffix';
        final acquired = <String>[], released = <String>[];
        final calls = <MethodCall>[], pipCalls = <MethodCall>[];
        Completer<void>? acquireGate;
        final startGate = Completer<void>();
        var resumeAttempted = false;
        var failSource =
            scenario == 'audio_source_failure' || scenario == 'video_reacquire';
        Future<void> playerEvent(Map<String, dynamic> value) async {
          await messenger.handlePlatformMessage(
              'befovy.com/fijkplayer/event/$id',
              const StandardMethodCodec().encodeSuccessEnvelope(value),
              null);
        }

        Future<void> frames() async {
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 40));
          }
        }

        messenger.setMockMethodCallHandler(LocalFilesApi.channel, (call) async {
          if (call.method == 'resolveMedia') {
            final uri = call.arguments['uri'] as String;
            acquired.add(uri);
            final token = 'lease-${acquired.length}';
            await acquireGate?.future;
            return {
              'url': uri == first ? firstFile : secondFile,
              'accessToken': token
            };
          }
          if (call.method == 'releaseMedia') {
            released.add(call.arguments['accessToken'] as String);
            return null;
          }
          return null;
        });
        messenger.setMockMethodCallHandler(PictureInPictureSession.channel,
            (call) async {
          pipCalls.add(call);
          if (scenario.startsWith('av_')) {
            if (call.method == 'supported') {
              return {'supported': true, 'sampleBuffer': true};
            }
            if (call.method == 'enter') {
              if (scenario.startsWith('av_fallback_')) {
                if (scenario == 'av_fallback_background') {
                  Get.find<VideoPlayerController>().onPaused();
                }
                throw PlatformException(
                    code: 'PIP_USE_SAMPLEBUFFER',
                    details: {'reason': 'decoder_failed'});
              }
              return call.arguments['engine'];
            }
          }
          if (scenario.startsWith('sample_')) {
            if (call.method == 'supported') {
              return {'supported': true, 'sampleBuffer': true};
            }
            if (call.method == 'enter') return 'sampleBuffer';
          }
          return call.method == 'supported' || call.method == 'enter'
              ? true
              : null;
        });
        messenger.setMockMethodCallHandler(
            const MethodChannel('wakelock'), (_) async => null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('befovy.com/fijk'),
            (call) async => call.method == 'createPlayer' ? id : null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('befovy.com/fijkplayer/event/$id'),
            (_) async => null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('befovy.com/fijkplayer/$id'), (call) async {
          calls.add(call);
          if (call.method == 'start' &&
              scenario.startsWith('av_fallback_') &&
              !resumeAttempted) {
            resumeAttempted = true;
            if (scenario == 'av_fallback_throw') {
              throw PlatformException(code: 'resume_failed');
            }
            if (scenario == 'av_fallback_timeout') await startGate.future;
          }
          if (call.method == 'getTrackInfo') return <dynamic>[];
          if (call.method == 'setDataSource') {
            if (failSource)
              throw PlatformException(code: 'native_prepare_failed');
            await playerEvent({
              'event': 'state_change',
              'old': FijkState.idle.index,
              'new': FijkState.initialized.index
            });
          }
          if (call.method == 'pause' || call.method == 'start') {
            await playerEvent({
              'event': 'state_change',
              'old': FijkState.prepared.index,
              'new': call.method == 'pause'
                  ? FijkState.paused.index
                  : FijkState.started.index
            });
          }
          return null;
        });
        addTearDown(() async {
          if (progress.findGate?.isCompleted == false)
            progress.findGate!.complete();
          if (progress.insertGate?.isCompleted == false)
            progress.insertGate!.complete();
          if (acquireGate?.isCompleted == false) acquireGate!.complete();
          if (!startGate.isCompleted) startGate.complete();
          await tester.pumpWidget(const SizedBox());
          Get.reset();
          await tester.pump();
          messenger.setMockMethodCallHandler(LocalFilesApi.channel, null);
          messenger.setMockMethodCallHandler(
              PictureInPictureSession.channel, null);
          await RuntimeDiagnostics.instance.clear();
          debugDefaultTargetPlatformOverride = null;
        });
        await tester.pumpWidget(GetMaterialApp(
            builder: FlutterSmartDialog.init(),
            navigatorObservers: [FlutterSmartDialog.observer],
            home: const Scaffold(body: Text('home'))));
        Get.to<void>(() => const Scaffold(body: Text('player')), arguments: {
          'path': '',
          'name': 'one.$extension',
          'localPlayback': true,
          'selectedUri': first,
          'fullScreen': false,
          'objects': [
            for (final uri in [first, second])
              ObjectModel.fromJson({
                'name': '${uri == first ? 'one' : 'two'}.$extension',
                'raw_url': uri,
                'type': audio ? FileType.AUDIO : FileType.VIDEO,
                'size': 100,
              })
          ],
        }, binding: BindingsBuilder(() {
          if (audio) {
            Get.put(AudioPlayerController());
          } else {
            Get.put(VideoPlayerController());
          }
        }));
        await frames();
        if (scenario == 'audio_find_close' ||
            scenario == 'audio_insert_close') {
          expect(acquired, [first]);
          expect(
              calls.where((call) => call.method == 'setDataSource'), isEmpty);
          await Get.delete<AudioPlayerController>(force: true);
          progress.findGate?.complete();
          progress.insertGate?.complete();
          await frames();
          await tester.pump(const Duration(seconds: 11));
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await frames();
          expect(progress.updates, 0,
              reason:
                  'a late database response must not create a periodic timer');
          expect(
              calls.where((call) => call.method == 'setDataSource'), isEmpty);
          expect(released, ['lease-1']);
        } else if (scenario == 'audio_switch_close' ||
            scenario == 'audio_retry_close') {
          final controller = Get.find<AudioPlayerController>();
          final sourceCount =
              calls.where((call) => call.method == 'setDataSource').length;
          acquireGate = Completer<void>();
          final changing = scenario == 'audio_switch_close'
              ? controller.changePlaylist(1)
              : controller.retrySource();
          await frames();
          expect(acquired, hasLength(2));
          await Get.delete<AudioPlayerController>(force: true);
          acquireGate.complete();
          await changing;
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await frames();
          expect(calls.where((call) => call.method == 'setDataSource'),
              hasLength(sourceCount));
          final updates = progress.updates;
          await tester.pump(const Duration(seconds: 11));
          expect(progress.updates, updates);
          expect(released.toSet(), {'lease-1', 'lease-2'});
        } else if (scenario == 'audio_source_failure') {
          final controller = Get.find<AudioPlayerController>();
          expect(controller.sourceError.value, isNotEmpty);
          expect(released, ['lease-1'],
              reason:
                  'Fijk returns normally on a native setDataSource exception');
        } else if (scenario == 'audio_second_retry') {
          final controller = Get.find<AudioPlayerController>();
          final switching = controller.changePlaylist(1);
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await frames();
          await switching;
          expect(controller.currentIndex.value, 1);
          controller.sourceError.value = '播放失败';
          final retrying = controller.retrySource();
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await frames();
          await retrying;
          expect(controller.currentIndex.value, 1,
              reason: 'retrying after switching must stay on the second track');
          expect(acquired.last, second);
        } else {
          final controller = Get.find<VideoPlayerController>();
          if (scenario == 'video_initial_background') {
            expect(
                calls.where((call) => call.method == 'setDataSource'), isEmpty);
            controller.onPaused();
            await frames();
            progress.findGate!.complete();
            await frames();
            expect(released, isEmpty);
            expect(controller.progressPath, first);
            controller.onResumed();
            await controller.player.start();
            expect(
                calls
                    .where((call) => call.method == 'setDataSource')
                    .last
                    .arguments['url'],
                firstFile);
          } else if (scenario == 'video_switch_background') {
            progress.findGate = Completer<void>();
            final switching = controller.changePlaylist(1);
            await frames();
            expect(controller.object.value.rawUrl, secondFile);
            controller.onPaused();
            await frames();
            progress.findGate!.complete();
            await switching;
            expect(released, ['lease-1']);
            expect(controller.progressPath, second);
            controller.onResumed();
            await controller.player.start();
            expect(
                calls
                    .where((call) => call.method == 'setDataSource')
                    .last
                    .arguments['url'],
                secondFile);
          } else if (scenario == 'video_cancel_candidate') {
            acquireGate = Completer<void>();
            final switching = controller.changePlaylist(1);
            await frames();
            controller.onPaused();
            await frames();
            acquireGate.complete();
            await switching;
            expect(controller.object.value.rawUrl, firstFile);
            expect(released, ['lease-2']);
            controller.onResumed();
            await controller.player.start();
            expect(
                calls
                    .where((call) => call.method == 'setDataSource')
                    .last
                    .arguments['url'],
                firstFile);
          } else if (scenario == 'video_reacquire') {
            expect(released, ['lease-1']);
            failSource = false;
            controller.onPaused();
            await frames();
            controller.onResumed();
            await controller.player.start();
            expect(acquired, [first, first],
                reason:
                    'the stable URI must be re-resolved after a failed grant');
            expect(controller.progressPath, first);
          } else if (scenario.startsWith('av_')) {
            await playerEvent({'event': 'prepared', 'duration': 30000});
            await playerEvent({
              'event': 'state_change',
              'old': FijkState.initialized.index,
              'new': FijkState.started.index
            });
            await playerEvent({'event': 'rendering_start', 'type': 'video'});
            await playerEvent({'event': 'pos', 'pos': 9000});
            await frames();
            final before = calls.length;
            final entering = controller
                .enterPictureInPicture(const Rect.fromLTWH(0, 0, 300, 200));
            await frames();
            final args = pipCalls
                .singleWhere((call) => call.method == 'enter')
                .arguments as Map;
            expect(args['engine'], 'avPlayer');
            expect(args['containerHint'], 'mp4');
            expect(args.containsKey('fileName'), false);
            expect(args['allowFallback'], true);
            expect(args['positionMs'], 9000);
            expect(args['playing'], true);
            Iterable<MethodCall> sinceEntry(String method) =>
                calls.skip(before).where((call) => call.method == method);
            Future<void> event(String method) async {
              await messenger.handlePlatformMessage(
                  PictureInPictureSession.channel.name,
                  const StandardMethodCodec()
                      .encodeMethodCall(MethodCall(method, {
                    for (final key in [
                      'id',
                      'sourceGeneration',
                      'engine',
                      'attempt'
                    ])
                      key: args[key],
                    'active': true,
                    'positionMs': 30000,
                    'playing': false,
                    'diagnostics': {'checkpoint': 'end'},
                  })),
                  null);
              await frames();
            }

            if (scenario.startsWith('av_fallback_')) {
              if (scenario == 'av_fallback_timeout') {
                expect(controller.player.state, FijkState.paused);
                await tester.pump(const Duration(seconds: 10));
                await frames();
                expect(controller.pictureInPicture.busy, true);
                expect(pipCalls.where((call) => call.method == 'enter'),
                    hasLength(1));
                startGate.complete();
                await frames();
              } else if (scenario == 'av_fallback_background') {
                // beforeStart returned false without issuing native start.
                expect(sinceEntry('start'), isEmpty);
                expect(controller.pictureInPicture.busy, true);
                expect(progress.savedPosition, 9000);
                expect(controller.currentPos.value.inMilliseconds, 9000);
                expect(controller.player.state, FijkState.paused);
                expect(controller.videoSuspended.value, false);
                controller.onResumed();
                await frames();
              }
              await entering;
              expect(pipCalls.where((call) => call.method == 'enter'),
                  hasLength(1));
              expect(controller.pictureInPicture.busy, false);
              expect(controller.pictureInPicture.failureReported, true);
              expect(controller.player.state, FijkState.started);
              expect(controller.currentPos.value.inMilliseconds, 9000);
              expect(controller.videoSuspended.value, false);
              expect(sinceEntry('seekTo').single.arguments['msec'], 9000);
              expect(sinceEntry('reset'), isEmpty);
              expect(acquired, [first]);
              expect(released, isEmpty);
              // Let the one failure notice expire before disposing the route.
              await tester.pump(const Duration(seconds: 3));
            } else {
              await entering;
              final foreground = scenario.contains('foreground');
              final single = scenario.endsWith('_single');
              final stop = scenario.endsWith('_stop');
              controller.playMode.val = single
                  ? PlayMode.SINGLE_LOOP
                  : stop
                      ? PlayMode.PLAY_PAUSE
                      : PlayMode.LIST_LOOP;
              await event('state');
              expect(controller.pictureInPicture.nativeOwnsPlayback, true);
              expect(controller.player.state, FijkState.paused);
              if (!foreground) controller.onPaused();
              await event('completed');
              await event('completed');
              await event('closed');
              expect(controller.pictureInPicture.busy, false);
              expect(controller.pictureInPicture.nativeOwnsPlayback, false);
              final ends =
                  (RuntimeDiagnostics.instance.snapshot()['events'] as List)
                      .where((row) => row['event'] == 'pip_end');
              expect(ends, hasLength(1));
              expect(ends.single['data']['engine'], 'avPlayer');
              expect(ends.single['data']['reason'], 'completed');
              expect(ends.single['data']['initialEngine'], 'avPlayer');
              expect(ends.single['data']['routeReason'], 'native_mp4');
              expect(ends.single['data']['containerHint'], 'mp4');
              expect(progress.savedPosition, 0);
              expect(sinceEntry('pause'), hasLength(1));
              if (!foreground) {
                controller.onPaused();
                await frames();
                expect(controller.currentIndex.value, 0);
                expect(controller.currentPos.value, Duration.zero);
                expect(sinceEntry('reset'), isEmpty);
                expect(sinceEntry('seekTo'), isEmpty);
                expect(sinceEntry('start'), isEmpty);
                expect(await Wakelock.enabled, false);
                controller.onResumed();
                controller.onResumed();
                await frames();
              }
              if (stop) {
                expect(controller.player.state, FijkState.paused);
                expect(sinceEntry('seekTo').single.arguments['msec'], 0);
                expect(sinceEntry('start'), isEmpty);
                expect(controller.currentPos.value, Duration.zero);
                // Late Fijk updates must not resurrect the old handoff position.
                await playerEvent(
                    {'event': 'size_changed', 'width': 640, 'height': 360});
                await playerEvent({'event': 'pos', 'pos': 9000});
                await frames();
                expect(controller.currentPos.value, Duration.zero);
                await controller
                    .enterPictureInPicture(const Rect.fromLTWH(0, 0, 300, 200));
                expect(pipCalls.where((call) => call.method == 'enter'),
                    hasLength(2));
                expect(controller.pictureInPicture.busy, true);
              } else if (single) {
                expect(sinceEntry('seekTo').single.arguments['msec'], 0);
                expect(sinceEntry('start'), hasLength(1));
                expect(controller.player.state, FijkState.started);
                expect(acquired, [first]);
              } else {
                expect(controller.currentIndex.value, 1);
                expect(acquired, [first, second]);
                expect(released, ['lease-1']);
                expect(sinceEntry('setDataSource').single.arguments['url'],
                    secondFile);
              }
            }
          } else if (scenario.startsWith('sample_')) {
            await playerEvent({'event': 'prepared', 'duration': 30000});
            await playerEvent({
              'event': 'state_change',
              'old': FijkState.initialized.index,
              'new': FijkState.started.index
            });
            await playerEvent({'event': 'rendering_start', 'type': 'video'});
            await frames();
            final before = calls.length;
            const rect = Rect.fromLTWH(0, 0, 300, 200);
            final entering = controller.enterPictureInPicture(rect);
            await controller.enterPictureInPicture(rect);
            expect(await controller.switchByGesture(1), false);
            await frames();
            await entering;
            final args = pipCalls
                .singleWhere((call) => call.method == 'enter')
                .arguments as Map;
            expect(pipCalls.where((call) => call.method == 'update'), isEmpty);
            expect(args['remainingMs'], inInclusiveRange(1, 10000));
            expect(args['engine'], 'sampleBuffer');
            expect(args['playerId'], id);
            expect(args['localAccessId'], 'lease-1');
            expect(args['durationMs'], 30000);
            expect(args['hasFirstFrame'], true);
            expect(args['playing'], true);
            Future<void> event(String method,
                {String? reason, bool playing = true}) async {
              await messenger.handlePlatformMessage(
                  PictureInPictureSession.channel.name,
                  const StandardMethodCodec()
                      .encodeMethodCall(MethodCall(method, {
                    'id': args['id'],
                    'sourceGeneration': args['sourceGeneration'],
                    'engine': args['engine'],
                    'attempt': args['attempt'],
                    'active': true,
                    'positionMs': 9250,
                    'playing': playing,
                    if (reason != null) 'reason': reason,
                  })),
                  null);
              if (method != 'error') await frames();
            }

            await event('state');
            expect(controller.pictureInPicture.presenting.value, true);
            expect(controller.pictureInPicture.nativeOwnsPlayback, false);
            expect(controller.pictureInPicture.keepPlaying, true);
            final hardware = controller.useHardwareDecode.value;
            await controller.toggleDecoder();
            await controller.changeAudioTrack(value: '2');
            expect(controller.useHardwareDecode.value, hardware);
            expect(await controller.switchByGesture(1), false);
            controller.onHidden();
            controller.onPaused();
            await playerEvent({'event': 'pos', 'pos': 9000});
            await frames();
            expect(controller.videoSuspended.value, false);
            expect(controller.currentPos.value.inMilliseconds, 9000);
            expect(released, isEmpty);
            expect(
                calls.skip(before).where((call) => [
                      'pause',
                      'reset',
                      'selectTrack',
                      'seekTo'
                    ].contains(call.method)),
                isEmpty);
            Iterable<MethodCall> sinceEntry(String method) =>
                calls.skip(before).where((call) => call.method == method);
            if (scenario.startsWith('sample_completed_')) {
              final foreground = scenario == 'sample_completed_foreground';
              final single = scenario == 'sample_completed_single';
              final stop = scenario == 'sample_completed_stop';
              controller.playMode.val = single
                  ? PlayMode.SINGLE_LOOP
                  : stop
                      ? PlayMode.PLAY_PAUSE
                      : PlayMode.LIST_LOOP;
              if (foreground) controller.onResumed();
              expect(await Wakelock.enabled, true);
              await playerEvent({
                'event': 'state_change',
                'old': FijkState.started.index,
                'new': FijkState.completed.index
              });
              await frames();
              expect(controller.currentPos.value.inMilliseconds, 9000);
              expect(sinceEntry('start'), isEmpty);
              final updates = progress.updates;
              await event('completed', playing: false);
              await event('completed', playing: false);
              await event('closed');
              expect(controller.pictureInPicture.busy, false);
              expect(progress.savedPosition, 0);
              expect(progress.updates, updates + 1);
              expect(sinceEntry('pause'), isEmpty);
              if (!foreground) {
                controller.onPaused();
                await frames();
                expect(await Wakelock.enabled, false);
                expect(controller.currentPos.value, Duration.zero);
                expect(controller.currentIndex.value, 0);
                expect(acquired, [first]);
                expect(released, isEmpty);
                expect(sinceEntry('reset'), isEmpty);
                expect(sinceEntry('seekTo'), isEmpty);
                expect(sinceEntry('start'), isEmpty);
                controller.onResumed();
                controller.onResumed();
                await frames();
              }
              if (single) {
                expect(sinceEntry('seekTo').single.arguments['msec'], 0);
                expect(sinceEntry('start'), hasLength(1));
                expect(controller.player.state, FijkState.started);
                expect(acquired, [first]);
              } else if (stop) {
                expect(controller.player.state, FijkState.completed);
                expect(sinceEntry('start'), isEmpty);
                expect(acquired, [first]);
              } else {
                expect(controller.currentIndex.value, 1);
                expect(acquired, [first, second]);
                expect(released, ['lease-1']);
                expect(sinceEntry('setDataSource').single.arguments['url'],
                    secondFile);
              }
            } else if (scenario.startsWith('sample_PIP_') ||
                scenario == 'sample_failure_paused') {
              final playing = scenario != 'sample_failure_paused';
              final reason = playing
                  ? scenario.substring('sample_'.length)
                  : 'PIP_RENDER_FAILED';
              final settling = event('error', reason: reason, playing: playing);
              await frames();
              await event('error', reason: reason);
              controller.onPaused();
              await frames();
              expect(controller.player.state, FijkState.paused);
              expect(sinceEntry('pause'), hasLength(1));
              expect(await Wakelock.enabled, false);
              expect(controller.videoSuspended.value, true);
              expect(controller.pictureInPicture.busy, true);
              expect(progress.savedPosition, 9250);
              expect(controller.currentPos.value.inMilliseconds, 9250);
              expect(sinceEntry('start'), isEmpty);
              expect(sinceEntry('reset'), isEmpty);
              expect(sinceEntry('setDataSource'), isEmpty);
              expect(released, isEmpty);
              controller.onResumed();
              await frames();
              expect(sinceEntry('setDataSource').single.arguments['url'],
                  firstFile);
              expect(
                  sinceEntry('setOption').any((call) =>
                      call.arguments['key'] == 'seek-at-start' &&
                      call.arguments['long'] == 9250),
                  true);
              expect(sinceEntry('start'), isEmpty);
              await playerEvent({'event': 'prepared', 'duration': 30000});
              await playerEvent({
                'event': 'state_change',
                'old': FijkState.initialized.index,
                'new': FijkState.prepared.index
              });
              await frames();
              await settling;
              expect(controller.pictureInPicture.busy, false);
              expect(controller.videoSuspended.value, false);
              expect(controller.player.state,
                  playing ? FijkState.started : FijkState.paused);
              expect(sinceEntry('start'), hasLength(playing ? 1 : 0));
              expect(controller.currentPos.value.inMilliseconds, 9250);
              expect(acquired, [first]);
              expect(released, isEmpty);
              await tester.pump(const Duration(seconds: 3));
            } else {
              final closed = scenario == 'sample_closed';
              await event(closed ? 'closed' : 'restore');
              controller.onResumed();
              await frames();
              expect(controller.pictureInPicture.busy, false);
              expect(controller.player.state,
                  closed ? FijkState.paused : FijkState.started);
              if (closed) expect(progress.savedPosition, 9250);
              expect(sinceEntry('pause'), hasLength(closed ? 1 : 0));
              for (final method in [
                'reset',
                'start',
                'seekTo',
                'setDataSource'
              ]) {
                expect(sinceEntry(method), isEmpty);
              }
              expect(released, isEmpty);
            }
          } else if (scenario.startsWith('pip_')) {
            await playerEvent({'event': 'prepared', 'duration': 30000});
            await playerEvent({
              'event': 'state_change',
              'old': FijkState.initialized.index,
              'new': FijkState.prepared.index
            });
            await frames();
            final entering = controller
                .enterPictureInPicture(const Rect.fromLTWH(0, 0, 300, 200));
            await frames();
            await entering;
            final args = pipCalls
                .singleWhere((call) => call.method == 'enter')
                .arguments as Map;
            controller.onPaused();
            await frames();
            if (scenario == 'pip_rebuild' ||
                scenario == 'pip_double_background') {
              controller.videoSuspended.value = true;
            }
            unawaited(messenger.handlePlatformMessage(
                PictureInPictureSession.channel.name,
                const StandardMethodCodec()
                    .encodeMethodCall(MethodCall('restore', {
                  'id': controller.pictureInPicture.id,
                  'sourceGeneration': args['sourceGeneration'],
                  'positionMs': 9000,
                  'playing': true,
                })),
                null));
            await frames();
            expect(controller.pictureInPicture.nativeOwnsPlayback, true);
            expect(await controller.switchByGesture(1), false);
            final before = calls.length;
            controller.onResumed();
            await frames();
            if (scenario == 'pip_double_background') {
              expect(controller.pictureInPicture.nativeOwnsPlayback, true);
              controller.onPaused();
              await frames();
              expect(controller.pictureInPicture.nativeOwnsPlayback, true,
                  reason:
                      'backgrounding mid-restore must keep pending restore alive');
              controller.onResumed();
              await frames();
            }
            if (scenario == 'pip_rebuild' ||
                scenario == 'pip_double_background') {
              expect(controller.pictureInPicture.nativeOwnsPlayback, true,
                  reason: 'prepared has not arrived');
              final restoreCalls = calls.skip(before).toList();
              expect(
                  restoreCalls.where((call) =>
                      call.method == 'seekTo' || call.method == 'pause'),
                  isEmpty);
              expect(
                  restoreCalls.any((call) =>
                      call.method == 'setOption' &&
                      call.arguments['key'] == 'seek-at-start' &&
                      call.arguments['long'] == 9000),
                  true);
              await playerEvent({'event': 'prepared', 'duration': 30000});
              await playerEvent({
                'event': 'state_change',
                'old': FijkState.initialized.index,
                'new': FijkState.prepared.index
              });
              await frames();
            }
            expect(controller.pictureInPicture.nativeOwnsPlayback, false);
            expect(controller.currentPos.value.inMilliseconds, 9000);
            expect(controller.player.state, FijkState.started);
          } else if (scenario == 'video_suspended_retry') {
            controller.sourceError.value = '播放失败';
            controller.videoSuspended.value = true;
            final before = calls.length;
            final retrying = controller.retrySource();
            await frames();
            await retrying;
            final retryCalls = calls.skip(before).toList();
            expect(controller.videoSuspended.value, false);
            expect(controller.sourceError.value, isEmpty);
            expect(
                retryCalls.any((call) => call.method == 'setDataSource'), true);
            expect(
                retryCalls.any((call) =>
                    call.method == 'setOption' &&
                    call.arguments['key'] == 'start-on-prepared' &&
                    call.arguments['long'] == 1),
                true);
          }
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        Get.reset();
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await frames();
        expect(released.toSet().length, acquired.length);
        expect(released.length, acquired.length,
            reason: 'each acquired native token releases exactly once');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
