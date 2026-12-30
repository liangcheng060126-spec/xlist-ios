import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/services/player_notification_service.dart';
import 'package:xlist/components/fijkplayer/default_panel.dart';
import 'package:xlist/components/fijkplayer/slider.dart';

class _PanelPlayer extends Fake implements FijkPlayer {
  final values = ValueNotifier(const FijkValue.uninitialized().copyWith(
      state: FijkState.paused,
      prepared: true,
      duration: const Duration(hours: 2)));
  final positions = StreamController<Duration>.broadcast(sync: true);
  final buffers = StreamController<Duration>.broadcast(sync: true);
  final buffering = StreamController<bool>.broadcast(sync: true);
  Duration position = Duration.zero;
  bool waiting = false;
  int starts = 0, pauses = 0, seeks = 0;
  Completer<void>? startGate;
  bool failStart = false;
  @override
  FijkValue get value => values.value;
  @override
  FijkState get state => value.state;
  @override
  Duration get currentPos => position;
  @override
  Duration get bufferPos => Duration.zero;
  @override
  bool get isBuffering => waiting;
  @override
  Stream<Duration> get onCurrentPosUpdate => positions.stream;
  @override
  Stream<Duration> get onBufferPosUpdate => buffers.stream;
  @override
  Stream<bool> get onBufferStateUpdate => buffering.stream;
  @override
  void addListener(VoidCallback listener) => values.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => values.removeListener(listener);
  @override
  Future<void> start() async {
    starts++;
    if (startGate != null) await startGate!.future;
    if (failStart) throw StateError('restore failed');
  }

  @override
  Future<void> pause() async {
    pauses++;
  }

  @override
  Future<void> seekTo(int milliseconds) async {
    seeks++;
    emitPosition(milliseconds);
  }

  void emitPosition(int milliseconds) {
    position = Duration(milliseconds: milliseconds);
    positions.add(position);
  }

  void emitState(FijkState state, {bool prepared = true}) {
    values.value = value.copyWith(state: state, prepared: prepared);
  }

  void emitBuffering(bool value) {
    waiting = value;
    buffering.add(value);
  }

  Future<void> close() async {
    await positions.close();
    await buffers.close();
    await buffering.close();
    values.dispose();
  }
}

class _Notifications extends PlayerNotificationService {
  @override
  final PlayerNotificationHandler audioHandler = PlayerNotificationHandler();
}

void main() {
  for (final scenario in [
    'paused seek',
    'PiP paused restoration',
    'buffering',
    'reset'
  ]) {
    testWidgets('position updates preserve the actual state after $scenario',
        (tester) async {
      Get.testMode = true;
      Get.put(DeviceInfoService());
      Get.put<PlayerNotificationService>(_Notifications());
      final player = _PanelPlayer();
      try {
        await tester.pumpWidget(GetMaterialApp(
            home: Builder(
                builder: (context) => Scaffold(
                    body: SizedBox(
                        width: 400,
                        height: 300,
                        child: Stack(children: [
                          FijkDefaultPanel(
                              player: player,
                              buildContext: context,
                              viewSize: const Size(400, 300),
                              texturePos: const Rect.fromLTWH(0, 0, 400, 300),
                              playerTitle: '',
                              subtitles: const [],
                              subtitleNameList: const [],
                              audioTracks: const [],
                              timedTextTracks: const []),
                        ]))))));
        if (scenario == 'PiP paused restoration') {
          player.emitState(FijkState.started);
          await tester.pump();
          player.emitState(FijkState.paused);
        } else if (scenario == 'buffering') {
          player.emitBuffering(true);
        } else if (scenario == 'reset') {
          player.emitState(FijkState.idle, prepared: false);
        }
        await player.seekTo(45000);
        await tester.pump();
        expect(player.value.state,
            scenario == 'reset' ? FijkState.idle : FijkState.paused);
        expect(find.byIcon(CupertinoIcons.pause_fill), findsNothing);
        if (scenario == 'buffering' || scenario == 'reset') {
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
        } else {
          expect(find.byType(CircularProgressIndicator), findsNothing);
          await tester.tap(find.byIcon(CupertinoIcons.play_fill).last);
          await tester.pump(const Duration(milliseconds: 350));
          expect(player.starts, 1);
          expect(player.pauses, 0);
          player.emitState(FijkState.started);
          player.emitPosition(46000);
          await tester.pump();
          expect(find.byIcon(CupertinoIcons.pause_fill), findsWidgets);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await player.close();
        Get.reset();
      }
    });
  }
  testWidgets(
      '320pt non-fullscreen controls keep a comfortable track at 2x with no extra actions',
      (tester) async {
    tester.view.physicalSize = const Size(320, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    double? sought;
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(
                size: Size(320, 500), textScaler: TextScaler.linear(2)),
            child: Scaffold(
                body: Align(
                    alignment: Alignment.bottomCenter,
                    child: VideoPanelControls(
                      play: const SizedBox.square(dimension: 48),
                      fullscreen: const SizedBox.square(dimension: 48),
                      current: '01:23:45',
                      total: '12:34:56',
                      extras: const [],
                      slider: NewFijkSlider(
                          value: 0,
                          max: 100,
                          onChanged: (_) {},
                          onChangeEnd: (value) => sought = value),
                    ))))));
    final slider = find.byType(NewFijkSlider);
    final rect = tester.getRect(slider);
    expect(rect.width - 24, greaterThanOrEqualTo(120));
    expect(rect.height, greaterThanOrEqualTo(48));
    await tester.dragFrom(
        Offset(rect.left + 12, rect.center.dy), Offset(rect.width - 24, 0));
    await tester.pump();
    expect(sought, closeTo(100, .01));
    expect(tester.takeException(), isNull);
  });
  for (final width in [
    320.0,
    375.0,
    390.0,
    430.0,
    568.0,
    667.0,
    844.0,
    1024.0
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('controls fit ${width}pt at text scale $scale',
          (tester) async {
        tester.view.physicalSize = Size(width, 500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Widget icon(String name) => SizedBox.square(
            key: ValueKey(name),
            dimension: 48,
            child: IconButton(
                onPressed: () {},
                iconSize: 30,
                icon: const Icon(Icons.play_arrow)));
        await tester.pumpWidget(MaterialApp(
            home: MediaQuery(
                data: MediaQueryData(
                    size: Size(width, 500),
                    textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                    body: Align(
                        alignment: Alignment.bottomCenter,
                        child: VideoPanelControls(
                            play: icon('play'),
                            fullscreen: icon('fullscreen'),
                            current: '01:23:45',
                            total: '12:34:56',
                            slider: NewFijkSlider(
                                value: 0,
                                max: 0,
                                onChanged: (_) {},
                                onChangeEnd: (_) {}),
                            extras: ['字幕', '音轨', '下一集', '1.0 X']
                                .map((label) => TextButton(
                                    style: TextButton.styleFrom(
                                        minimumSize: Size(
                                            label == '1.0 X' ? 64 : 56, 48)),
                                    onPressed: () {},
                                    child: Text(label)))
                                .toList()))))));
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final key in ['play', 'fullscreen']) {
          final size = tester.getSize(find.byKey(ValueKey(key)));
          expect(size.width, greaterThanOrEqualTo(44));
          expect(size.height, greaterThanOrEqualTo(44));
        }
        expect(tester.getSize(find.byType(NewFijkSlider)).height,
            greaterThanOrEqualTo(48));
      });
    }
  }
  testWidgets(
      'slider zero duration is disabled and drag coordinates match padded track',
      (tester) async {
    final values = <double>[];
    var cancelled = false;
    Widget slider(double max) => MaterialApp(
        home: Center(
            child: SizedBox(
                width: 200,
                child: NewFijkSlider(
                    value: 0,
                    max: max,
                    onChanged: values.add,
                    onChangeEnd: values.add,
                    onChangeCancel: () => cancelled = true))));
    await tester.pumpWidget(slider(0));
    await tester.tap(find.byType(NewFijkSlider));
    expect(values, isEmpty);
    await tester.pumpWidget(slider(100));
    final rect = tester.getRect(find.byType(NewFijkSlider));
    await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
    expect(values.last, closeTo(100, .01));
    final gesture =
        await tester.startGesture(Offset(rect.left + 12, rect.center.dy));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    expect(cancelled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'suspended and restoring states use native panel controls and prevent duplicate restore',
      (tester) async {
    Get.testMode = true;
    Get.put(DeviceInfoService());
    Get.put<PlayerNotificationService>(_Notifications());
    final player = _PanelPlayer();
    player.emitState(FijkState.idle, prepared: false);
    final gate = Completer<void>();
    player.startGate = gate;
    var suspended = true;
    var restoring = false;
    var revealToken = 0;
    late StateSetter rebuild;
    try {
      await tester.pumpWidget(
          GetMaterialApp(home: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return Scaffold(
            body: SizedBox(
                width: 400,
                height: 300,
                child: Stack(children: [
                  FijkDefaultPanel(
                      player: player,
                      buildContext: context,
                      viewSize: const Size(400, 300),
                      texturePos: const Rect.fromLTWH(0, 0, 400, 300),
                      playerTitle: 'sample.mkv',
                      subtitles: const [],
                      subtitleNameList: const [],
                      audioTracks: const [],
                      timedTextTracks: const [],
                      suspended: suspended,
                      restoring: restoring,
                      revealToken: revealToken,
                      fallbackPosition: const Duration(seconds: 75),
                      fallbackDuration: const Duration(minutes: 5)),
                ])));
      })));
      await tester.pump();
      expect(find.text('后台已停止加载，点击继续播放'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(CupertinoIcons.play_fill), findsWidgets);
      expect(find.text('01:15'), findsOneWidget);
      expect(find.text('05:00'), findsOneWidget);

      // Seeking is ignored while suspended.
      final sliderRect = tester.getRect(find.byType(NewFijkSlider));
      await tester.tapAt(sliderRect.center);
      await tester.pump();
      expect(player.seeks, 0);

      // Tapping play while a restore is in flight only submits start once.
      await tester.tap(find.byIcon(CupertinoIcons.play_fill).last);
      await tester.pump();
      await tester.tap(find.byIcon(CupertinoIcons.play_fill).last);
      await tester.pump();
      expect(player.starts, 1);

      // While restoring, even a transient error state does not replace the panel.
      rebuild(() => restoring = true);
      player.emitState(FijkState.error, prepared: false);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // Center button is replaced by spinner; bottom play icon stays non-duplicating.
      expect(find.byIcon(CupertinoIcons.play_fill), findsOneWidget);
      await tester.tap(find.byIcon(CupertinoIcons.play_fill));
      await tester.pump();
      expect(player.starts, 1);

      // Completing restore switches cleanly back to active playback.
      gate.complete();
      await tester.pump();
      rebuild(() {
        suspended = false;
        restoring = false;
      });
      player.emitState(FijkState.started, prepared: true);
      await tester.pump();
      expect(find.byIcon(CupertinoIcons.pause_fill), findsWidgets);

      // Auto-hide runs while playing, then revealToken restores controls on pause/resume.
      await tester.pump(const Duration(seconds: 6));
      player.emitState(FijkState.paused, prepared: true);
      rebuild(() => revealToken++);
      await tester.pump();
      expect(find.byIcon(CupertinoIcons.play_fill), findsWidgets);

      // Async start failure shows an inline hint without throwing.
      player.startGate = null;
      player.failStart = true;
      await tester.tap(find.byIcon(CupertinoIcons.play_fill).last);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('无法恢复播放，请重试'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1300));
      expect(tester.takeException(), isNull);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await tester.pumpWidget(const SizedBox());
      await player.close();
      Get.reset();
    }
  });
}
