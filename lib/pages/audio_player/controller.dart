import 'package:xlist/services/runtime_diagnostics.dart';
import 'dart:async';

import 'package:get/get.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:audio_service/audio_service.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/models/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/common/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/helper/fijk_helper.dart';
import 'package:xlist/helper/playback_source.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/database/entity/index.dart';

class AudioPlayerController extends GetxController
    with GetSingleTickerProviderStateMixin, WidgetsBindingObserver {
  final isPlaylist = false.obs; // 是否显示为播放列表
  final object = ObjectModel().obs; // 文件信息
  final sourceError = ''.obs;
  final _runtime = RuntimeDiagnostics.instance;
  PlaybackAttempt? _attempt;
  PlaybackAttempt? _candidateAttempt;
  int _sourceGeneration = 0;
  int _operationGeneration = 0;
  int _activeTimerGeneration = 0;
  PlaybackStage _diagnosticStage = PlaybackStage.source;
  bool _acceptPlayerSignals = false;
  void _beginAttempt() {
    ++_operationGeneration;
    _runtime.playback(_candidateAttempt, RuntimeEvent.playback_cancelled);
    _candidateAttempt = _runtime.beginPlayback();
  }

  void _commitAttempt() {
    _acceptPlayerSignals = false;
    ++_sourceGeneration;
    _runtime.playback(_attempt, RuntimeEvent.playback_superseded);
    _attempt = _candidateAttempt;
    _candidateAttempt = null;
    _diagnosticStage = PlaybackStage.source;
  }

  void _observePlayer(FijkValue value) {
    if (!_acceptPlayerSignals) return;
    if (value.exception.code != FijkException.ok) {
      _runtime.playback(_attempt, RuntimeEvent.playback_failed,
          stage: _diagnosticStage, error: value.exception);
      return;
    }
    if (value.prepared) {
      _runtime.playback(_attempt, RuntimeEvent.playback_prepared);
      _diagnosticStage = PlaybackStage.render;
    }
    if (value.state == FijkState.started)
      _runtime.playback(_attempt, RuntimeEvent.playback_started);
    if (value.audioRenderStart) {
      _runtime.playback(_attempt, RuntimeEvent.playback_first_frame);
    }
  }

  MediaRequest? _mediaRequest;
  bool _notificationsInitialized = false;
  String get _playerUrl => _mediaRequest?.url ?? object.value.rawUrl ?? '';
  bool get canUseMediaActions =>
      !isLoading.value &&
      sourceError.isEmpty &&
      object.value.type != null &&
      object.value.size != null &&
      (object.value.rawUrl?.isNotEmpty ?? false);
  final isLoading = true.obs; // 是否正在加载
  final playMode = 0.obs; // 播放模式
  final httpHeaders = Map<String, String>().obs;
  final serverId = Get.find<UserStorage>().serverId.val.obs;
  final userInfo = UserModel().obs; // 用户信息

  // 获取参数
  String path = Get.arguments['path'] ?? '';
  String name = Get.arguments['name'] ?? '';
  List<ObjectModel> objects = Get.arguments['objects'] ?? [];

  // 下载页面点击
  final String file = Get.arguments['file'] ?? '';
  final int downloadId = Get.arguments['downloadId'] ?? 0;
  final bool isDeviceFile = Get.arguments['localPlayback'] == true;
  final String? _selectedUri = Get.arguments['selectedUri'];
  bool get isLocalPlayback => isDeviceFile || file.isNotEmpty;
  String get progressPath => isDeviceFile
      ? _localAccess.sourceUri ?? object.value.rawUrl ?? path
      : path;
  final _localAccess = LocalPlaybackAccess();
  Future<ObjectModel> _resolve(
          ObjectModel candidate, LocalPlaybackOperation operation) =>
      PlaybackSource.resolve(
          candidate: candidate,
          local: isLocalPlayback,
          access: _localAccess,
          operation: operation,
          file: file,
          remoteLoader: () =>
              DownloadHelper.getDownloadUrl(path, candidate.name ?? name));

  // 当前播放音频
  final currentName = ''.obs;
  final currentIndex = 0.obs;
  final FijkPlayer player = FijkPlayer();
  final audioHandler = PlayerNotificationService.to.audioHandler;
  late TabController tabController;

  double seekPos = -1.0.obs;
  final isPlaying = false.obs;
  final duration = Duration().obs;
  final currentPos = Duration().obs;
  final bufferPos = Duration().obs;

  Timer? _timer;
  Timer? _timerProgress;
  Timer? _notificationTimer;
  int _progressId = 0; // 进度表 ID
  final timerDuration = Duration.zero.obs;
  StreamSubscription? _currentPosSubs;
  StreamSubscription? _bufferPosSubs;
  StreamSubscription? _bufferingSubs;
  MediaItem? _mediaItem;

  @override
  void onInit() async {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);

    // TabController
    tabController = TabController(vsync: this, length: 2, initialIndex: 0);
    tabController.addListener(() {
      isPlaylist.value = tabController.index == 1;
    });

    await _initializePlayback();
  }

  void _prepareRequest() {
    final user = Get.find<UserStorage>();
    _mediaRequest = isLocalPlayback
        ? null
        : MediaRequest.resolve(object.value.rawUrl,
            serverUrl: user.serverUrl.val,
            token: user.token.val,
            account: '${user.serverId.val}:${user.id.val}',
            provider: object.value.provider);
    if (!isLocalPlayback && _mediaRequest == null) throw StateError('无效的媒体地址');
    httpHeaders.value = _mediaRequest?.headers ?? {};
  }

  Future<void> retrySource() async {
    if (isClosed || isLoading.value) return;
    isLoading.value = true;
    try {
      await player.reset();
      if (isClosed) return;
      if (currentName.value.isNotEmpty) name = currentName.value;
      await _initializePlayback();
    } catch (error) {
      _runtime.playback(
          _candidateAttempt ?? _attempt, RuntimeEvent.playback_failed,
          stage: _diagnosticStage, error: error);
      sourceError.value = 'toast_get_object_fail'.tr;
    } finally {
      if (!isClosed) isLoading.value = false;
    }
  }

  Future<void> _initializePlayback() async {
    _beginAttempt();
    final generation = _operationGeneration;
    bool current() => !isClosed && generation == _operationGeneration;
    final operation = _localAccess.beginOperation();
    isLoading.value = true;
    sourceError.value = '';
    try {
      // 过滤非音频
      objects = objects
          .where((o) => isDeviceFile
              ? o.type == FileType.AUDIO
              : PreviewHelper.isAudio(o.name ?? ''))
          .toList();
      if (!isLocalPlayback) {
        final user = await UserRepository.me();
        if (!current()) return;
        userInfo.value = user;
      }
      if (Get.arguments['serverId'] != null)
        serverId.value = Get.arguments['serverId'];
      if (isDeviceFile) serverId.value = 0;

      // 当前播放文件名
      currentName.value = name;
      currentIndex.value =
          objects.indexWhere((o) => o.name == name); // 当前播放文件下标
      if (isDeviceFile) {
        final selected = _localAccess.sourceUri ?? _selectedUri;
        currentIndex.value = objects.indexWhere((o) => o.rawUrl == selected);
      }
      if (currentIndex.value < 0 && objects.isNotEmpty) currentIndex.value = 0;

      if (!_notificationsInitialized) {
        // PlayerNotificationService
        audioHandler.initializeStreamController(
            player, objects.length > 1, false);
        audioHandler.playbackState
            .addStream(audioHandler.streamController.stream);
        audioHandler.setVideoFunctions(
            player.start, player.pause, player.seekTo, player.stop);
        _notificationsInitialized = true;
      }

      final candidate = objects.isNotEmpty
          ? objects[currentIndex.value]
          : ObjectModel.fromJson(
              {'name': name, 'type': FileType.AUDIO, 'size': 0});
      final resolved = await _resolve(candidate, operation);
      if (!current()) return;
      object.value = resolved;
      operation.publish(resolved.rawUrl,
          sourceUri: file.isNotEmpty
              ? PlaybackSource.localUri(file)
              : candidate.rawUrl);
      _prepareRequest();

      // 更新播放进度
      await updateProgress();
      if (!current()) return;

      // 初始化播放器
      _commitAttempt();
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          isAudioOnly: true, headers: httpHeaders);
      if (!current()) return;
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      if (!current()) return;
      _runtime.playback(_attempt, RuntimeEvent.playback_source_ready,
          stage: PlaybackStage.source);
      _diagnosticStage = PlaybackStage.prepare;
      _acceptPlayerSignals = true;
      await player.setDataSource(_playerUrl, autoPlay: true);
      if (!current()) return;
      _observePlayer(player.value);
      if (player.value.exception.code != FijkException.ok) {
        throw player.value.exception;
      }
      await operation.confirm();
      if (!current()) return;

      // Listener
      player.removeListener(_fijkValueListener);
      player.addListener(_fijkValueListener);

      // 监听播放进度
      await _currentPosSubs?.cancel();
      if (!current()) return;
      _currentPosSubs = player.onCurrentPosUpdate.listen((v) {
        currentPos.value = v;
      });

      await _bufferPosSubs?.cancel();
      if (!current()) return;
      _bufferPosSubs = player.onBufferPosUpdate.listen((v) {
        bufferPos.value = v;
      });

      await _bufferingSubs?.cancel();
      if (!current()) return;
      _bufferingSubs = player.onBufferStateUpdate.listen((v) {
        _notificationTimer?.cancel();
        _notificationTimer = Timer(const Duration(seconds: 1), () {
          if (!isClosed) audioHandler.updatePlaybackState(player);
        });
      });

      // 加入最近浏览
      if (!isLocalPlayback)
        await CommonUtils.addRecent(object.value, path, name);

      // 绑定进度监听
    } catch (error) {
      await operation.fail();
      if (!current()) return;
      _runtime.playback(
          _candidateAttempt ?? _attempt, RuntimeEvent.playback_failed,
          stage: _diagnosticStage, error: error);
      sourceError.value = 'toast_get_object_fail'.tr;
    } finally {
      await operation.dispose();
      if (current()) isLoading.value = false;
    }
  }

  void _fijkValueListener() async {
    final generation = _sourceGeneration;
    if (isClosed || !_acceptPlayerSignals) return;
    FijkValue value = player.value;
    _observePlayer(value);
    if (value.exception.code != FijkException.ok) {
      unawaited(_localAccess.releaseActive());
      sourceError.value = 'toast_get_object_fail'.tr;
      isLoading.value = false;
      return;
    }
    isPlaying.value = value.state == FijkState.started;

    // 获取视频的总长度
    if (value.duration != duration.value) {
      duration.value = value.duration;
    }

    // Android 有些情况下会拿不到播放时间, 特殊处理一下
    if (_mediaItem != null && _mediaItem!.duration != value.duration) {
      _playerNotificationHandler();
    }

    // 播放预加载完成
    if (value.state == FijkState.prepared) {
      if (value.duration.inMilliseconds > 0) _playerNotificationHandler();
    }

    // 播放完成
    if (value.state == FijkState.completed) {
      currentPos.value = Duration.zero;

      // 更新播放进度 - 重置
      await DatabaseService.to.database.progressDao.updateProgress(
        ProgressEntity(
          id: _progressId,
          serverId: serverId.value,
          path: progressPath,
          name: currentName.value,
          currentPos: currentPos.value.inMilliseconds,
        ),
      );

      if (isClosed || generation != _sourceGeneration) return;
      // 根据播放模式切换下一首
      switch (playMode.value) {
        case PlayMode.SINGLE_LOOP:
          player.seekTo(0);
          player.start();
          break;
        case PlayMode.LIST_LOOP:
          if (objects.length == 1) {
            player.seekTo(0);
            player.start();
          } else {
            currentIndex.value == objects.length - 1
                ? changePlaylist(0)
                : changePlaylist(currentIndex.value + 1);
          }
          break;
        case PlayMode.SHUFFLE:
          if (objects.length == 1) {
            player.seekTo(0);
            player.start();
          } else {
            changePlaylist(CommonUtils.randomInt(0, objects.length - 1));
          }
          break;
        default:
          break;
      }
    }
  }

  /// 通知栏控制器
  void _playerNotificationHandler() {
    final user = Get.find<UserStorage>();
    final art = isLocalPlayback
        ? null
        : MediaRequest.resolve(object.value.thumb,
            serverUrl: user.serverUrl.val,
            token: user.token.val,
            account: '${user.serverId.val}:${user.id.val}',
            provider: object.value.provider);
    _mediaItem = MediaItem(
      id: '${path}${currentName.value}',
      title: CommonUtils.formatFileNme(currentName.value),
      duration: player.value.duration,
      artUri: art == null ? null : Uri.parse(art.url),
      artHeaders: art?.headers,
    );

    // Add media
    audioHandler.mediaItem.add(_mediaItem);
  }

  /// 切换播放列表文件
  /// [index] 下标
  Future<void> changePlaylist(int index) async {
    if (isClosed || isLoading.value || index < 0 || index >= objects.length)
      return;
    if (index == currentIndex.value) {
      SmartDialog.showToast('toast_current_play_file'.tr);
      return;
    }
    isLoading.value = true;
    sourceError.value = '';
    SmartDialog.showLoading();
    _beginAttempt();
    final generation = _operationGeneration;
    bool current() => !isClosed && generation == _operationGeneration;
    final operation = _localAccess.beginOperation();
    try {
      final candidate = objects[index];
      final resolved = await _resolve(candidate, operation);
      if (!current()) return;
      // Validate the candidate before publishing it to the active source.
      final oldObject = object.value;
      final oldRequest = _mediaRequest;
      try {
        object.value = resolved;
        _prepareRequest();
      } catch (_) {
        object.value = oldObject;
        _mediaRequest = oldRequest;
        rethrow;
      }
      operation.publish(resolved.rawUrl,
          sourceUri: file.isNotEmpty
              ? PlaybackSource.localUri(file)
              : candidate.rawUrl);
      currentIndex.value = index;
      currentName.value = candidate.name ?? name;
      _commitAttempt();
      await player.reset();
      if (!current()) return;
      currentPos.value = Duration.zero;
      await updateProgress();
      if (!current()) return;
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          isAudioOnly: true, headers: httpHeaders);
      if (!current()) return;
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      if (!current()) return;
      _runtime.playback(_attempt, RuntimeEvent.playback_source_ready,
          stage: PlaybackStage.source);
      _diagnosticStage = PlaybackStage.prepare;
      _acceptPlayerSignals = true;
      await player.setDataSource(_playerUrl, autoPlay: true);
      if (!current()) return;
      _observePlayer(player.value);
      if (player.value.exception.code != FijkException.ok) {
        throw player.value.exception;
      }
      await operation.confirm();
      if (!current()) return;
      if (!isLocalPlayback)
        await CommonUtils.addRecent(object.value, path, currentName.value);
    } catch (error) {
      await operation.fail();
      if (!current()) return;
      _runtime.playback(
          _candidateAttempt ?? _attempt, RuntimeEvent.playback_failed,
          stage: _diagnosticStage, error: error);
      sourceError.value = 'toast_get_object_fail'.tr;
    } finally {
      await operation.dispose();
      if (current()) isLoading.value = false;
      SmartDialog.dismiss();
    }
  }

  /// 定时关闭
  void timedShutdown() async {
    final _hasTimer = timerDuration.value.inSeconds > 0;
    final value = await showModalActionSheet(
      context: Get.overlayContext!,
      title:
          '定时关闭${_hasTimer ? '(剩余${timerDuration.value.inMinutes + 1}分钟)' : ''}',
      actions: [
        SheetAction(label: '5分钟', key: 5),
        SheetAction(label: '10分钟', key: 10),
        SheetAction(label: '15分钟', key: 15),
        SheetAction(label: '30分钟', key: 30),
        SheetAction(label: '60分钟', key: 60),
        ...[
          if (_hasTimer)
            SheetAction(label: '关闭定时', key: 0, isDestructiveAction: true)
        ].whereType<SheetAction>().toList(),
      ],
      cancelLabel: 'cancel'.tr,
    );
    if (value == null) return;

    // 关闭定时
    if (value == 0) {
      _timer?.cancel();
      timerDuration.value = Duration.zero;
      SmartDialog.showToast('关闭定时');
      return;
    }

    _timer?.cancel();
    timerDuration.value = Duration(minutes: value);
    _timer = Timer.periodic(Duration(seconds: 1), (timer) {
      if (isClosed) {
        timer.cancel();
        return;
      }
      timerDuration.value = timerDuration.value - Duration(seconds: 1);
      if (timerDuration.value.inSeconds == 0) {
        _timer?.cancel();
        Get.find<AudioPlayerController>().player.pause();
      }
    });

    SmartDialog.showToast('${value}分钟后关闭');
  }

  /// 切换播放速度
  void changeSpeed() async {
    final value = await showModalActionSheet(
      context: Get.overlayContext!,
      title: 'play_speed'.tr,
      materialConfiguration: MaterialModalActionSheetConfiguration(),
      actions: [
        SheetAction(label: '2.0X', key: 2.0),
        SheetAction(label: '1.8X', key: 1.8),
        SheetAction(label: '1.5X', key: 1.5),
        SheetAction(label: '1.2X', key: 1.2),
        SheetAction(label: '1.0X', key: 1.0),
        SheetAction(label: '0.5X', key: 0.5),
        SheetAction(label: '恢复默认', key: 1.0),
      ],
      cancelLabel: 'cancel'.tr,
    );
    if (value == null) return;
    player.setSpeed(value);
    SmartDialog.showToast('toast_switch_success'.tr);
  }

  /// 更新本地播放进度
  Future<void> updateProgress() async {
    final generation = _operationGeneration;
    bool current() => !isClosed && generation == _operationGeneration;
    if (!current()) return;
    final progress = await DatabaseService.to.database.progressDao
        .findProgressByServerIdAndPath(
            serverId.value, progressPath, currentName.value);

    if (!current()) return;
    if (progress != null) {
      _progressId = progress.id!;
      currentPos.value = Duration(milliseconds: progress.currentPos);
    } else {
      final id = await DatabaseService.to.database.progressDao.insertProgress(
        ProgressEntity(
          serverId: serverId.value,
          path: progressPath,
          name: currentName.value,
          currentPos: 0,
        ),
      );
      if (!current()) return;
      _progressId = id;
    }

    // 每五秒记录一下播放进度
    if (!current()) return;
    _activeTimerGeneration = generation;
    _timerProgress?.cancel();
    _timerProgress = Timer.periodic(Duration(seconds: 5), (timer) async {
      if (isClosed || generation != _activeTimerGeneration) {
        timer.cancel();
        return;
      }
      await DatabaseService.to.database.progressDao.updateProgress(
        ProgressEntity(
          id: _progressId,
          serverId: serverId.value,
          path: progressPath,
          name: currentName.value,
          currentPos: currentPos.value.inMilliseconds,
        ),
      );
    });
  }

  /// 收藏
  void favorite() async {
    if (!canUseMediaActions) return;
    await CommonUtils.addFavorite(object.value, path, currentName.value);
  }

  /// 复制链接
  void copyLink() {
    Clipboard.setData(ClipboardData(
      text: isLocalPlayback
          ? object.value.rawUrl ?? ''
          : CommonUtils.getDownloadLink(
              path,
              object: object.value,
              userInfo: userInfo.value,
            ),
    ));
    SmartDialog.showToast('toast_copy_success'.tr);
  }

  /// 下载文件
  void download() async {
    if (!canUseMediaActions || isLocalPlayback) return;
    DownloadHelper.file(
        path, currentName.value, object.value.type!, object.value.size!);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed)
      _runtime.record(RuntimeEvent.lifecycle_resumed);
    if (state == AppLifecycleState.paused)
      _runtime.record(RuntimeEvent.lifecycle_background);
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_sourceGeneration;
    ++_operationGeneration;
    _runtime.playback(_candidateAttempt, RuntimeEvent.playback_cancelled);
    _runtime.playback(_attempt, RuntimeEvent.playback_cancelled);
    _acceptPlayerSignals = false;
    super.onClose();

    _timer?.cancel();
    _timerProgress?.cancel();
    _currentPosSubs?.cancel();
    _notificationTimer?.cancel();
    _bufferPosSubs?.cancel();
    _bufferingSubs?.cancel();
    audioHandler.closeStreamController(player);
    player.removeListener(_fijkValueListener);
    unawaited(player.release().whenComplete(_localAccess.dispose));
  }
}
