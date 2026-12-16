import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/player_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var id = 90;
  setUp(() {
    messenger.setMockMethodCallHandler(const MethodChannel('befovy.com/fijk'),
        (call) async => call.method == 'createPlayer' ? ++id : null);
    for (var i = 91; i <= 100; i++) {
      messenger.setMockMethodCallHandler(
          MethodChannel('befovy.com/fijkplayer/$i'), (_) async => null);
      messenger.setMockMethodCallHandler(
          MethodChannel('befovy.com/fijkplayer/event/$i'), (_) async => null);
    }
  });

  test('late playback updates after closing are ignored without StateError',
      () async {
    final player = FijkPlayer();
    await player.id;
    final handler = PlayerNotificationHandler();
    // Also safe before a notification session has been initialised.
    handler.updatePlaybackState(player);
    handler.initializeStreamController(player, false, true);
    final states = <PlaybackState>[];
    final subscription = handler.streamController.stream.listen(states.add);
    handler.updatePlaybackState(player);
    await Future<void>.delayed(Duration.zero);
    expect(states, hasLength(1));
    handler.closeStreamController(player);
    handler.updatePlaybackState(player);
    handler.closeStreamController(player);
    await handler.streamController.done;
    expect(states, hasLength(2)); // Final idle state, no late update.
    await subscription.cancel();
    await player.release();
  });

  test(
      'old callbacks and cancellation cannot close or update a replacement session',
      () async {
    final first = FijkPlayer(), second = FijkPlayer();
    await Future.wait([first.id, second.id]);
    final handler = PlayerNotificationHandler();
    handler.initializeStreamController(first, false, true);
    final firstSubscription = handler.streamController.stream.listen((_) {});
    handler.initializeStreamController(second, false, false);
    final states = <PlaybackState>[];
    final secondSubscription =
        handler.streamController.stream.listen(states.add);
    await firstSubscription.cancel();
    handler.closeStreamController(first);
    handler.updatePlaybackState(first);
    handler.updatePlaybackState(second);
    await Future<void>.delayed(Duration.zero);
    expect(handler.streamController.isClosed, isFalse);
    expect(states, hasLength(1));
    handler.closeStreamController(second);
    await handler.streamController.done;
    await secondSubscription.cancel();
    await Future.wait([first.release(), second.release()]);
  });

  test('pausing notification consumption does not permanently close its stream',
      () async {
    final player = FijkPlayer();
    await player.id;
    final handler = PlayerNotificationHandler();
    handler.initializeStreamController(player, false, true);
    final states = <PlaybackState>[];
    final subscription = handler.streamController.stream.listen(states.add);
    subscription.pause();
    expect(handler.streamController.isClosed, isFalse);
    subscription.resume();
    handler.updatePlaybackState(player);
    await Future<void>.delayed(Duration.zero);
    expect(states, hasLength(1));
    handler.closeStreamController(player);
    await handler.streamController.done;
    await subscription.cancel();
    await player.release();
  });
}
