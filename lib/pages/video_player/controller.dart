import 'package:xlist/services/runtime_diagnostics.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/services/disc_playback.dart';
import 'package:xlist/services/picture_in_picture.dart';
import 'package:xlist/helper/foreground_video_player.dart';
import 'package:xlist/helper/video_folders.dart';
import 'package:xlist/services/diagnostic_log.dart';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:charset/charset.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock/wakelock.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:audio_service/audio_service.dart';
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:subtitle_wrapper_package/subtitle_wrapper_package.dart';

import 'package:xlist/helper/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/common/utils.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/helper/fijk_helper.dart';
import 'package:xlist/helper/playback_source.dart';
import 'package:xlist/helper/media_request.dart';
import 'package:xlist/common/platform_features.dart';
import 'package:xlist/database/entity/index.dart';

enum _ResumeState { none, retained, watching, verifying }

class VideoPlayerController extends SuperController {
  final object = ObjectModel().obs;
  final userInfo = UserModel().obs; // 用户信息
  final httpHeaders = Map<String, String>().obs;
  final serverId = Get.find<UserStorage>().serverId.val.obs;
  final isLoading = true.obs; // 是否正在加载
  final sourceError = ''.obs;
  final _runtime = RuntimeDiagnostics.instance;
  PlaybackAttempt? _attempt;
  PlaybackAttempt? _candidateAttempt;
  int _sourceGeneration = 0;
  PlaybackStage _diagnosticStage = PlaybackStage.source;
  bool _acceptPlayerSignals = false;
  void _beginAttempt() {
    _runtime.playback(_candidateAttempt, RuntimeEvent.playback_cancelled);
    _candidateAttempt = _runtime.beginPlayback();
  }

  void _commitAttempt() {
    _acceptPlayerSignals = false;
    _pendingSampleCompletion = null;
    _pipCompletedSource = null;
    _completed = false;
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
    if (value.state == FijkState.started) {
      _runtime.playback(_attempt, RuntimeEvent.playback_started);
    }
    if (value.videoRenderStart) {
      _runtime.playback(_attempt, RuntimeEvent.playback_first_frame);
    }
  }

  final partialDiscAvailable = false.obs, sourceWarning = ''.obs;
  String? _partialDiscName;
  bool _initialOpened = false;
  int? _retryDiscIndex;
  VideoFolder? _retryFolder;
  var _disc = DiscPlaybackSession();
  MediaRequest? _mediaRequest;
  bool _notificationsInitialized = false;
  String get mediaUrl => _mediaRequest?.url ?? object.value.rawUrl ?? '';
  String get _playerUrl => _disc.url ?? mediaUrl;
  bool get canUseMediaActions =>
      !isLoading.value &&
      sourceError.isEmpty &&
      object.value.type != null &&
      object.value.size != null &&
      (object.value.rawUrl?.isNotEmpty ?? false);
  Map<String, String> get _playerHeaders =>
      _disc.url == null ? httpHeaders : {};
  bool get allowPartialIso =>
      _partialDiscName != null && object.value.name == _partialDiscName;
  void _checkDiscPlatform(String sourceName) {
    if (!supportsAndroidChannel(PlatformCapability.discMedia) &&
        DiscPlaybackSession.handles(sourceName)) {
      throw UnsupportedError('DVD ISO 播放仅支持 Android');
    }
  }

  Future<void> _prepareDisc() async {
    _checkDiscPlatform(object.value.name ?? currentName.value);
    await _disc.prepare(object.value.name ?? currentName.value, mediaUrl,
        Map<String, String>.from(httpHeaders),
        allowPartial: allowPartialIso);
    _updateDiscWarning();
  }

  void _updateDiscWarning() {
    sourceWarning.value = _disc.missingBytes > 0
        ? '正在播放可读取部分，约 ${(_disc.missingBytes / 1048576).toStringAsFixed(1)} MiB 缺失；播到现有内容末尾即停止。'
        : '';
  }

  void _sourceFailure(Object error, String fallback,
      {bool recordDiagnostic = true}) {
    if (recordDiagnostic) {
      _runtime.playback(
          _candidateAttempt ?? _attempt, RuntimeEvent.playback_failed,
          stage: _diagnosticStage, error: error);
    }
    partialDiscAvailable.value =
        error is PlatformException && error.code == 'DVD_ISO_INCOMPLETE';
    sourceError.value = error is UnsupportedError
        ? error.message ?? fallback
        : error is PlatformException && error.code.startsWith('DVD_ISO')
            ? error.message ?? '无法读取 DVD ISO'
            : fallback;
  }

  Future<void> playReadableDisc() async {
    if (isClosed || isLoading.value || !partialDiscAvailable.value) return;
    if (!_initialOpened) {
      _partialDiscName = object.value.name ?? currentName.value;
    }
    partialDiscAvailable.value = false;
    sourceError.value = '';
    isLoading.value = true;
    try {
      if (!_initialOpened) {
        _beginAttempt();
        await _openInitialVideo();
      } else {
        await changePlaylist(_retryDiscIndex ?? currentIndex.value,
            retry: true);
      }
    } catch (error) {
      _sourceFailure(error, '无法播放现有片段，请重试');
    } finally {
      if (!isClosed) isLoading.value = false;
    }
  }

  final isAutoPaused = false.obs; // 是否自动暂停
  final subtitles = <Subtitle>[].obs; // 字幕
  final subtitleNameList = <String>[].obs; // 字幕文件名列表
  final subtitleName = ''.obs; // 当前字幕文件名
  final audioTracks = <Map<String, String>>[].obs; // 音轨
  final timedTextTracks = <Map<String, String>>[].obs; // 字幕
  final showTimedText = true.obs; // 是否显示内置字幕
  final currentName = ''.obs; // 当前播放文件名
  final currentIndex = 0.obs; // 当前播放文件下标
  final showPlaylist = false.obs; // 是否显示播放列表
  final fijkViewKey = GlobalKey(); // 播放器 key
  final thumbnail = ''.obs; // 视频缩略图

  final useHardwareDecode =
      Get.find<PreferencesStorage>().isHardwareDecode.val.obs;
  bool _changingDecoder = false;
  String? _localCover;

  MediaRequest _requestFor(ObjectModel item) {
    final user = Get.find<UserStorage>();
    final request = MediaRequest.resolve(item.rawUrl,
        serverUrl: user.serverUrl.val,
        token: user.token.val,
        account: '${user.serverId.val}:${user.id.val}',
        provider: item.provider);
    if (request == null) throw StateError('无效的媒体地址');
    return request;
  }

  Future<void> _loadCover() async {
    if (isLocalPlayback ||
        DiscPlaybackSession.handles(object.value.name ?? currentName.value)) {
      return;
    }
    final item = object.value;
    final current = currentName.value;
    _localCover = null;
    final user = Get.find<UserStorage>();
    final request = MediaRequest.resolve(item.thumb,
        serverUrl: user.serverUrl.val,
        token: user.token.val,
        account: '${user.serverId.val}:${user.id.val}',
        provider: item.provider);
    if (request != null) {
      try {
        final provider = CachedNetworkImageProvider(request.url,
            headers: request.headers, cacheKey: request.cacheKey);
        final stream = provider.resolve(ImageConfiguration.empty);
        final ready = Completer<void>();
        final listener = ImageStreamListener((info, __) {
          info.dispose();
          if (!ready.isCompleted) ready.complete();
        }, onError: (Object error, StackTrace? stack) {
          if (!ready.isCompleted) ready.completeError(error, stack);
        });
        stream.addListener(listener);
        try {
          await ready.future.timeout(const Duration(seconds: 8));
        } finally {
          stream.removeListener(listener);
        }
        if (isClosed ||
            currentName.value != current ||
            object.value.rawUrl != item.rawUrl) return;
        await player.setCover(provider);
        return;
      } catch (_) {/* Native frame fallback below. */}
    }
    if (file.isNotEmpty ||
        !supportsPlatformChannel(PlatformCapability.videoThumbnails)) return;
    final generated = await VideoThumbnailCache.instance.forObject(path, item);
    if (generated == null ||
        isClosed ||
        currentName.value != current ||
        object.value.rawUrl != item.rawUrl ||
        player.state == FijkState.end) return;
    _localCover = generated;
    await player.setCover(FileImage(File(generated)));
  }

  Future<void> toggleDecoder() async {
    if (_pipBusy ||
        _changingDecoder ||
        _changingPlaylist ||
        _background ||
        videoSuspended.value ||
        isRestoringPlayback.value ||
        isClosed ||
        object.value.rawUrl == null) return;
    _cancelResume();
    final generation = _generation;
    bool cancelled() => isClosed || _background || generation != _generation;
    _changingDecoder = true;
    final position = currentPos.value;
    final playing = player.state == FijkState.started;
    SmartDialog.showLoading();
    final operation = _localAccess.beginOperation();
    var boundLease = false;
    try {
      final stable = _localAccess.sourceUri;
      if (isDeviceFile &&
          stable != null &&
          Uri.tryParse(stable)?.scheme == 'xlist-local' &&
          !_localAccess.hasActiveLease) {
        final resolved = await _resolve(
            ObjectModel.fromJson({...object.value.toJson(), 'raw_url': stable}),
            operation: operation);
        if (cancelled()) return;
        object.value = resolved;
        operation.publish(resolved.rawUrl, sourceUri: stable);
        boundLease = true;
      }
      _beginAttempt();
      useHardwareDecode.toggle();
      final recovery = !useHardwareDecode.value &&
          _attempt?.seen.contains(RuntimeEvent.playback_failed) == true;
      _candidateAttempt?.softwareRequested = recovery;
      _commitAttempt();
      await player.reset();
      if (cancelled()) return;
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      if (cancelled()) return;
      await player.setOption(
          FijkOption.playerCategory, 'seek-at-start', position.inMilliseconds);
      if (cancelled()) return;
      unawaited(_loadCover());
      await _openPlayerSource(autoPlay: playing);
      if (!cancelled() && boundLease) await operation.confirm();
    } catch (error) {
      await operation.fail();
      if (cancelled()) return;
      await _localAccess.releaseActive();
      if (cancelled()) return;
      _sourceFailure(error, 'toast_get_object_fail'.tr);
      SmartDialog.showToast(sourceError.value);
    } finally {
      await operation.dispose();
      _changingDecoder = false;
      SmartDialog.dismiss();
    }
  }

  // 自动播放
  final isAutoPlay = Get.find<PreferencesStorage>().isAutoPlay.val;

  // 后台播放
  final isBackgroundPlay = Get.find<PreferencesStorage>().isBackgroundPlay.val;

  // 播放模式
  final playMode = Get.find<PreferencesStorage>().playMode;

  // 获取参数
  String path = Get.arguments['path'] ?? '';
  final String name = Get.arguments['name'] ?? '';
  List<ObjectModel> objects = Get.arguments['objects'] ?? [];
  VideoFolders? _folders;
  int _generation = 0;
  bool _completed = false;

  // 下载页面点击
  final String file = Get.arguments['file'] ?? '';
  final int downloadId = Get.arguments['downloadId'] ?? 0;
  final bool isDeviceFile = Get.arguments['localPlayback'] == true;
  final String? _selectedUri = Get.arguments['selectedUri'];
  String? localDirectoryUri = Get.arguments['localDirectoryUri'];
  bool get isLocalPlayback => isDeviceFile || file.isNotEmpty;
  String get progressPath => isDeviceFile
      ? _localAccess.sourceUri ?? object.value.rawUrl ?? path
      : path;

  final _localAccess = LocalPlaybackAccess();
  Future<ObjectModel> _resolve(ObjectModel candidate,
          {String? directory, LocalPlaybackOperation? operation}) =>
      PlaybackSource.resolve(
          candidate: candidate,
          local: isLocalPlayback,
          access: _localAccess,
          operation: operation,
          file: file,
          remoteLoader: () => DownloadHelper.getDownloadUrl(
              directory ?? path, candidate.name ?? name));

  // 初始化播放器
  late final player = ForegroundVideoPlayer(
    canStart: () => _canStart,
    beforeStart: _prepareForegroundPlayback,
    onPause: _onManualPause,
    onSeek: () => isAutoPaused.value = false,
    onStartError: _handleResumeFailure,
  );
  final videoSuspended = false.obs;
  final isRestoringPlayback = false.obs;
  final suspendedDuration = Duration.zero.obs;
  final controlsRevealToken = 0.obs;
  bool _background = false;
  bool _backgroundHandled = false;
  Future<void>? _suspendJob;
  int _restoreGeneration = 0;
  _ResumeState _resumeState = _ResumeState.none;
  Timer? _resumeTimer;
  Duration? _resumePosition;

  bool get _canStart =>
      !isClosed &&
      !_background &&
      (!pictureInPicture.nativeOwnsPlayback || _restoringPip);

  bool get _playerFailed =>
      player.state == FijkState.error ||
      player.value.exception.code != FijkException.ok;

  void _snapshotDuration() {
    final duration = player.value.duration;
    if (duration > Duration.zero) suspendedDuration.value = duration;
  }

  void _stopWatching() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _resumePosition = null;
    _resumeState = _ResumeState.none;
  }

  void _cancelResume() {
    ++_restoreGeneration;
    _stopWatching();
    isAutoPaused.value = false;
    isRestoringPlayback.value = false;
    player.cancelPendingStart();
  }

  bool _onManualPause() {
    if (_pipBusy || isClosed) return false;
    final preparing =
        _resumeState == _ResumeState.verifying && !player.isPlayable();
    _cancelResume();
    if (preparing) {
      // start-on-prepared may already be armed, but native pause is still invalid.
      _acceptPlayerSignals = false;
      unawaited(_suspendNative(retain: false));
    }
    return preparing || (videoSuspended.value && !player.isPlayable());
  }

  void _watchResume(_ResumeState state) {
    _resumeState = state;
    _resumePosition = currentPos.value;
    _resumeTimer = Timer(const Duration(seconds: 10), () {
      if (_resumePosition == null && !player.isBuffering) {
        _stopWatching();
      } else {
        _handleResumeFailure(TimeoutException('Video resume stalled'));
      }
    });
  }

  bool _handleResumeFailure(Object error) {
    if (_resumeTimer == null || !_canStart || _pipBusy) return false;
    final retry = _resumeState == _ResumeState.watching;
    _stopWatching();
    _snapshotDuration();
    _acceptPlayerSignals = false;
    player.cancelPendingStart();
    videoSuspended.value = true;
    if (retry) {
      // Re-enter the same foreground gate once, even if native start is pending.
      unawaited(player.start());
    } else {
      _sourceFailure(error, '视频恢复失败，请重试');
      unawaited(_suspendNative(retain: false));
    }
    return true;
  }

  Future<void> _openPlayerSource({required bool autoPlay}) async {
    final generation = _sourceGeneration;
    _runtime.playback(_attempt, RuntimeEvent.playback_source_ready,
        stage: PlaybackStage.source);
    _diagnosticStage = PlaybackStage.prepare;
    _acceptPlayerSignals = true;
    // A late setDataSource reply must not auto-start after a background cycle.
    await player.setDataSource(_playerUrl, autoPlay: false);
    if (generation != _sourceGeneration || !_canStart) return;
    if (autoPlay && !_playerFailed) await player.start();
    if (generation != _sourceGeneration || !_canStart) return;
    _observePlayer(player.value);
    if (_playerFailed) throw player.value.exception;
  }

  Future<bool> _prepareForegroundPlayback() async {
    final generation = _restoreGeneration;
    bool current() => generation == _restoreGeneration && _canStart;
    if (!current()) return false;
    if (_suspendJob != null) await _suspendJob;
    if (!current()) return false;
    isAutoPaused.value = false;
    if (_resumeState == _ResumeState.retained) {
      if (!videoSuspended.value && player.isPlayable() && !_playerFailed) {
        _watchResume(_ResumeState.watching);
      } else {
        _stopWatching();
        videoSuspended.value = true;
      }
    }
    if (!videoSuspended.value) return true;
    if (object.value.rawUrl?.isNotEmpty != true) return false;

    final pip = _restoringPip;
    isRestoringPlayback.value = true;
    _acceptPlayerSignals = false;
    final operation = _localAccess.beginOperation();
    try {
      final failed = _playerFailed;
      await player.reset();
      if (!current()) return false;
      _diagnosticStage = PlaybackStage.source;
      final stable = _localAccess.sourceUri;
      if (!isLocalPlayback) {
        final resolved = await _resolve(object.value);
        if (!current()) return false;
        final request = _requestFor(resolved);
        object.value = resolved;
        _mediaRequest = request;
        httpHeaders.value = request.headers;
      } else if (stable != null &&
          Uri.tryParse(stable)?.scheme == 'xlist-local' &&
          (!_localAccess.hasActiveLease || failed && !pip)) {
        final resolved = await _resolve(
            ObjectModel.fromJson({...object.value.toJson(), 'raw_url': stable}),
            operation: operation);
        if (!current()) return false;
        object.value = resolved;
        operation.publish(resolved.rawUrl, sourceUri: stable);
      }
      await _prepareDisc();
      if (!current()) return false;
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      if (!current()) return false;
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      if (!current()) return false;
      _runtime.playback(_attempt, RuntimeEvent.playback_source_ready,
          stage: PlaybackStage.source);
      _diagnosticStage = PlaybackStage.prepare;
      await player.setDataSource(_playerUrl, autoPlay: false);
      if (!current()) return false;
      if (_playerFailed) throw player.value.exception;
      await operation.confirm();
      if (!current()) return false;
      if (_playerFailed) throw player.value.exception;
      _acceptPlayerSignals = true;
      _observePlayer(player.value);
      sourceError.value = '';
      videoSuspended.value = false;
      if (!pip && hostPlatform == TargetPlatform.iOS) {
        _watchResume(_ResumeState.verifying);
      }
      DiagnosticLog.instance.record('video.foreground_restore');
      return true;
    } catch (error) {
      await operation.fail();
      if (!current()) return false;
      await _localAccess.releaseActive();
      if (!current()) return false;
      if (pip) rethrow;
      _sourceFailure(error, '视频恢复失败，请重试');
      return false;
    } finally {
      if (generation == _restoreGeneration) isRestoringPlayback.value = false;
      await operation.dispose();
    }
  }

  void _logSuspendFailure(Object error) {
    if (!isClosed) {
      DiagnosticLog.instance.record('video.background_suspend_failed',
          {'failure': classifyFailure(error).name});
    }
  }

  Future<void> _suspendNative({required bool retain}) {
    return _suspendJob ??= _pauseOrRelease(retain).whenComplete(() {
      _suspendJob = null;
    });
  }

  Future<void> _pauseOrRelease(bool retain) async {
    try {
      if (retain) {
        _resumeState = _ResumeState.retained;
        try {
          if (player.state == FijkState.started) {
            isAutoPaused.value = true;
            await player.pauseForBackground();
          }
          if (isClosed || (player.isPlayable() && !_playerFailed)) return;
        } catch (error) {
          _logSuspendFailure(error);
        }
        _stopWatching();
        isAutoPaused.value = false;
      }
      if (isClosed) return;
      videoSuspended.value = true;
      _acceptPlayerSignals = false;
      try {
        await player.reset();
        DiagnosticLog.instance.record('video.background_suspend');
      } catch (error) {
        _logSuspendFailure(error);
      } finally {
        await _disc.suspend();
      }
    } finally {
      await Wakelock.disable().catchError(_logSuspendFailure);
    }
  }

  Future<void> _suspendVideo() async {
    if (isClosed ||
        _backgroundHandled ||
        _requestingPip ||
        pictureInPicture.keepPlaying ||
        _pendingSampleCompletion != null) return;
    _backgroundHandled = true;
    final retain = hostPlatform == TargetPlatform.iOS &&
        _initialOpened &&
        !_changingPlaylist &&
        !_changingDecoder &&
        !isRestoringPlayback.value &&
        !videoSuspended.value &&
        !DiscPlaybackSession.handles(object.value.name ?? currentName.value) &&
        player.isPlayable() &&
        !_playerFailed &&
        sourceError.isEmpty;
    _snapshotDuration();
    final retaining =
        _resumeState == _ResumeState.retained && _suspendJob != null;
    _cancelResume();
    if (retaining) _resumeState = _ResumeState.retained;
    _acceptPlayerSignals = false;
    ++_sourceGeneration;
    if (loadingFolder.value) {
      cancelFolderChange();
    } else {
      ++_generation;
    }
    await _suspendNative(retain: retain);
  }

  bool _restoringPip = false;
  bool _requestingPip = false;
  bool get _pipBusy => _requestingPip || pictureInPicture.busy;
  Map<String, Object>? _pendingPipRestore;
  Completer<void>? _pipRestoreWaiter;
  Future<void> _restorePip(int positionMs, bool playing, String reason) async {
    if (isClosed) return;
    final id = pictureInPicture.id;
    final generation = _sourceGeneration;
    currentPos.value = Duration(milliseconds: positionMs);
    final waiter = Completer<void>();
    final pending = <String, Object>{
      'id': id,
      'generation': generation,
      'positionMs': positionMs,
      'playing': playing,
      'reason': reason
    };
    _pipRestoreWaiter = waiter;
    _pendingPipRestore = pending;
    try {
      // Listen for restore errors immediately, including synchronous failures
      // during the initial foreground rebuild.
      await Future.wait([
        waiter.future,
        _background ? _saveProgress() : _resumePendingPipRestore(pending),
      ]);
    } finally {
      if (identical(_pipRestoreWaiter, waiter)) {
        _pipRestoreWaiter = null;
        _pendingPipRestore = null;
      }
    }
  }

  Future<void> _resumePendingPipRestore(Map<String, Object> pending) async {
    if (_restoringPip) return;
    final waiter = _pipRestoreWaiter;
    try {
      await _performPipRestore(
          pending['id'] as String,
          pending['generation'] as int,
          pending['positionMs'] as int,
          pending['playing'] as bool);
      if (isClosed) return;
      if (_background &&
          pictureInPicture.id == pending['id'] &&
          _sourceGeneration == pending['generation']) {
        // Keep waiter and pending alive until the next foreground resumed event.
        return;
      }
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    } catch (error, stack) {
      if (waiter != null && !waiter.isCompleted)
        waiter.completeError(error, stack);
    }
  }

  Future<void> _waitUntilPlayable(bool Function() current) async {
    final ready = Completer<void>();
    void observe() {
      if (ready.isCompleted) return;
      if (!current() || player.value.exception.code != FijkException.ok) {
        ready.complete();
        return;
      }
      if (player.isPlayable()) ready.complete();
    }

    player.addListener(observe);
    try {
      await player.setOption(FijkOption.playerCategory, 'start-on-prepared', 0);
      if (!current()) return;
      if (player.state == FijkState.initialized) await player.prepareAsync();
      observe();
      await ready.future.timeout(const Duration(seconds: 12));
      if (current() && player.value.exception.code != FijkException.ok)
        throw player.value.exception;
    } finally {
      player.removeListener(observe);
    }
  }

  Future<void> _performPipRestore(
      String id, int generation, int positionMs, bool playing) async {
    bool current() =>
        !isClosed &&
        !_background &&
        pictureInPicture.id == id &&
        _sourceGeneration == generation;
    if (!current()) return;
    _restoringPip = true;
    try {
      final rebuilding = videoSuspended.value;
      currentPos.value = Duration(milliseconds: positionMs);
      if (rebuilding && !await _prepareForegroundPlayback()) return;
      if (!current()) return;
      if (!player.isPlayable()) await _waitUntilPlayable(current);
      if (!current()) return;
      // A rebuilt source already received seek-at-start before preparation.
      if (!rebuilding) await player.seekTo(positionMs);
      if (!current()) return;
      if (playing) {
        await player.start();
      } else {
        await player.pause();
      }
      await _saveProgress();
    } finally {
      _restoringPip = false;
    }
  }

  Future<void> _sampleEnded(int positionMs, bool playing, String reason) async {
    if (isClosed || reason == 'restore') return;
    if (reason == 'closed') {
      currentPos.value = Duration(milliseconds: positionMs);
      await _saveProgress();
      return;
    }
    final generation = _sourceGeneration;
    if (reason == 'completed') {
      await _finishPlayback(generation, sample: true);
      return;
    }

    // Every active sample failure loses the video surface. Stop live audio
    // before waiting for the foreground, retaining the lease and native intent.
    _snapshotDuration();
    _acceptPlayerSignals = false;
    videoSuspended.value = true;
    currentPos.value = Duration(milliseconds: positionMs);
    unawaited(Wakelock.disable());
    if (player.isPlayable()) {
      try {
        await player.pause();
      } catch (error) {
        if (isClosed || generation != _sourceGeneration) return;
        DiagnosticLog.instance.record(
            'video.pip_pause_failed', {'failure': classifyFailure(error).name});
        await player.reset();
      }
    }
    if (isClosed || generation != _sourceGeneration) return;
    await _restorePip(positionMs, playing, reason);
    if (!isClosed && generation == _sourceGeneration && !videoSuspended.value) {
      sourceError.value = '';
    }
  }

  late final pictureInPicture = PictureInPictureSession(
      play: () => player.start(),
      pause: () => player.pause(),
      generation: () => _sourceGeneration,
      restore: _restorePip,
      sampleEnded: _sampleEnded,
      currentPositionMs: () => currentPos.value.inMilliseconds,
      isPlaying: () => player.state == FijkState.started,
      failureNotice: (reason) {
        if (!isClosed) {
          SmartDialog.showToast(PictureInPictureSession.reasonText(reason));
        }
      });

  Future<void> enterPictureInPicture([Rect? source]) async {
    if (isClosed ||
        _pipBusy ||
        pictureInPicture.ios &&
            (_selectingTrack ||
                _background ||
                isLoading.value ||
                videoSuspended.value) ||
        _changingPlaylist ||
        _changingDecoder) return;
    _cancelResume();
    _requestingPip = pictureInPicture.ios;
    try {
      Rect? resolveSource() {
        final render = fijkViewKey.currentContext?.findRenderObject();
        if (render is RenderBox && render.attached && render.hasSize) {
          return render.localToGlobal(Offset.zero) & render.size;
        }
        return null;
      }

      final update = pictureInPicture.update(
          ready: player.value.prepared,
          playing: player.state == FijkState.started,
          size: player.value.size);
      if (pictureInPicture.ios) {
        unawaited(update);
      } else {
        await update;
        source ??= resolveSource();
      }
      await pictureInPicture.enter(
          resolveSource: resolveSource,
          playerId: player.idSync,
          hasFirstFrame: player.value.videoRenderStart,
          durationMs: player.value.duration.inMilliseconds,
          speed: player.value.speed,
          url: mediaUrl,
          fileName: object.value.name ?? currentName.value,
          // MP4/MOV/M4V support custom native headers; only authenticated HLS
          // stays SampleBuffer-first. Extensionless URLs use the file name hint.
          headers: DriverHelper.nativeHeaders(_playerHeaders),
          positionMs: currentPos.value.inMilliseconds,
          playing: player.state == FijkState.started,
          localAccessId: _localAccess.tokenFor(mediaUrl),
          source: source,
          pixelRatio: WidgetsBinding
              .instance.platformDispatcher.views.first.devicePixelRatio);
    } catch (error) {
      // iOS enter failures are reported once by the session's failureNotice.
      if (supportsIosChannel(PlatformCapability.pictureInPicture) &&
          pictureInPicture.failureReported) return;
      if (!isClosed) {
        SmartDialog.showToast(error is PlatformException
            ? error.message ?? '无法进入小窗播放'
            : error is StateError
                ? error.message.toString()
                : '无法进入小窗播放，请稍后重试');
      }
    } finally {
      _requestingPip = false;
      await _consumeSampleCompletion();
      if (pictureInPicture.ios &&
          _background &&
          !pictureInPicture.keepPlaying &&
          pictureInPicture.failureReported) {
        await _suspendVideo();
      }
    }
  }

  final audioHandler = PlayerNotificationService.to.audioHandler;

  Timer? _timer;
  int _progressId = 0; // 进度表 ID
  final currentPos = Duration.zero.obs;
  StreamSubscription? _currentPosSubs;
  MediaItem? _mediaItem;

  @override
  void onInit() async {
    super.onInit();
    unawaited(pictureInPicture.attach());
    await _initializePlayback();
  }

  Future<void> retrySource() async {
    if (isClosed ||
        _background ||
        _pipBusy ||
        isLoading.value ||
        isRestoringPlayback.value) return;
    _cancelResume();
    isLoading.value = true;
    try {
      if (_initialOpened && videoSuspended.value) {
        await player.start();
        return;
      }
      await player.reset();
      if (isClosed || _background) return;
      if (_initialOpened) {
        await changePlaylist(currentIndex.value, retry: true);
      } else {
        videoSuspended.value = false;
        await _initializePlayback();
      }
    } catch (error) {
      _sourceFailure(error, 'toast_get_object_fail'.tr);
    } finally {
      if (!isClosed) isLoading.value = false;
    }
  }

  Future<void> _initializePlayback() async {
    _beginAttempt();
    isLoading.value = true;
    sourceError.value = '';
    try {
      final args = Get.arguments as Map;
      serverId.value = args['serverId'] ?? serverId.value;
      objects = objects
          .where((o) =>
              isDeviceFile ? o.type == FileType.VIDEO : VideoFolders.isVideo(o))
          .toList();
      if (isDeviceFile) {
        serverId.value = 0;
        _folders = args['videoFolders'] as VideoFolders?;
      } else if (!isLocalPlayback) {
        userInfo.value = await UserRepository.me();
        if (isClosed) return;
        if (path.isNotEmpty && !path.endsWith('/')) path = '$path/';
        _folders = VideoFolders.remote(path,
            siblingNames: args['siblingNames'] as List<String>?);
        if (objects.isEmpty) {
          objects = [
            ObjectModel.fromJson(
                {'name': name, 'type': FileType.VIDEO, 'size': 0})
          ];
        }
      }

      // 当前播放文件名
      currentName.value = name;
      currentIndex.value =
          objects.indexWhere((o) => o.name == name); // 当前播放文件下标
      if (isDeviceFile) {
        currentIndex.value =
            objects.indexWhere((o) => o.rawUrl == _selectedUri);
      }
      if (currentIndex.value < 0 && objects.isNotEmpty) currentIndex.value = 0;
      showPlaylist.value = objects.length > 1 || _folders != null;

      if (!_notificationsInitialized) {
        // PlayerNotificationService
        audioHandler.initializeStreamController(
            player, showPlaylist.value, true);
        audioHandler.playbackState
            .addStream(audioHandler.streamController.stream);
        audioHandler.setVideoFunctions(() async {
          if (!pictureInPicture.nativeOwnsPlayback) await player.start();
        }, () async {
          if (!pictureInPicture.nativeOwnsPlayback) await player.pause();
        }, (int ms) async {
          if (!pictureInPicture.nativeOwnsPlayback) await player.seekTo(ms);
        }, () async {
          if (!pictureInPicture.nativeOwnsPlayback) await player.stop();
        });
        _notificationsInitialized = true;
      }

      await _openInitialVideo();
    } catch (error) {
      _sourceFailure(error, 'toast_get_object_fail'.tr);
    } finally {
      if (!isClosed) isLoading.value = false;
    }
  }

  Future<void> _openInitialVideo() async {
    final operation = _localAccess.beginOperation();
    isLoading.value = true;
    sourceError.value = '';
    try {
      _checkDiscPlatform(name);
      final candidate = objects.isNotEmpty
          ? objects[currentIndex.value]
          : ObjectModel.fromJson(
              {'name': name, 'type': FileType.VIDEO, 'size': 0});
      final resolved = await _resolve(candidate, operation: operation);
      if (isClosed) return;
      suspendedDuration.value = Duration.zero;
      object.value = resolved;
      operation.publish(resolved.rawUrl,
          sourceUri: file.isNotEmpty
              ? PlaybackSource.localUri(file)
              : candidate.rawUrl);
      _mediaRequest = isLocalPlayback ? null : _requestFor(object.value);
      httpHeaders.value = _mediaRequest?.headers ?? {};
      await _prepareDisc();
      if (isClosed) return;

      // 获取字幕文件名列表
      updateSubtitleNameList(object.value.related ?? []);
      thumbnail.value = object.value.thumb ?? '';

      // 更新播放进度
      await updateProgress();
      if (isClosed) return;

      // 初始化播放器
      _commitAttempt();
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      player.removeListener(_fijkValueListener);
      player.addListener(_fijkValueListener);
      unawaited(_loadCover());
      if (!_background && !videoSuspended.value) {
        await _openPlayerSource(autoPlay: isAutoPlay);
        await operation.confirm();
      }

      if (isClosed) return;
      await _currentPosSubs?.cancel();
      _currentPosSubs = player.onCurrentPosUpdate.listen((v) {
        if (pictureInPicture.nativeOwnsPlayback || _pendingPipRestore != null) {
          return;
        }
        if (_backgroundHandled) return;
        final baseline = _resumePosition;
        if (_resumeTimer != null &&
            baseline != null &&
            player.state == FijkState.started &&
            !player.isBuffering &&
            v > baseline) {
          // Keep listening for explicit errors until the observation window ends.
          _resumePosition = null;
        }
        if (!videoSuspended.value &&
            !_completed &&
            player.state != FijkState.idle) {
          currentPos.value = v;
        }
      });
      isLoading.value = false;
      _initialOpened = true;
      if (!isLocalPlayback) {
        await CommonUtils.addRecent(object.value, path, name);
      }
    } catch (error) {
      await operation.fail();
      _sourceFailure(error, 'toast_get_object_fail'.tr);
    } finally {
      await operation.dispose();
      if (!isClosed) isLoading.value = false;
    }
  }

  bool _requestedFullscreen = Get.arguments['fullScreen'] != false;
  bool _fullscreenScheduled = false;

  bool get _canEnterFullscreen =>
      !isClosed &&
      !_background &&
      !videoSuspended.value &&
      !pictureInPicture.keepPlaying &&
      (player.value.prepared ||
          (!isAutoPlay && player.state == FijkState.initialized));

  void openRequestedFullscreen() {
    if (!_requestedFullscreen || _fullscreenScheduled || !_canEnterFullscreen) {
      return;
    }
    _fullscreenScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fullscreenScheduled = false;
      final context = fijkViewKey.currentContext;
      if (!_canEnterFullscreen || context == null || !_requestedFullscreen) {
        return;
      }
      if (player.value.fullScreen) {
        _requestedFullscreen = false;
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true) return;
      _requestedFullscreen = false;
      player.enterFullScreen();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  static Map<String, List<Map<String, String>>> formatIjkTracks(
      List<dynamic> tracks) {
    final audio = <Map<String, String>>[];
    final subtitles = <Map<String, String>>[];
    for (var index = 0; index < tracks.length; index++) {
      final track = tracks[index];
      if (track is! Map) continue;
      final target = track['type'] == IjkPlayerTrackType.AUDIO
          ? audio
          : track['type'] == IjkPlayerTrackType.TIMEDTEXT
              ? subtitles
              : null;
      target?.add({
        'index': '$index',
        'title': CommonUtils.formatIjkTrack(track['title']?.toString() ?? ''),
        'language': track['language']?.toString() ?? '',
        'info': track['info']?.toString() ?? '',
      });
    }
    return {'audio': audio, 'subtitles': subtitles};
  }

  void _fijkValueListener() async {
    if (isClosed ||
        !_acceptPlayerSignals ||
        pictureInPicture.nativeOwnsPlayback) return;
    final sourceGeneration = _sourceGeneration;
    final value = player.value;
    if (_playerFailed && !_pipBusy) {
      if (_resumeState == _ResumeState.retained) {
        _stopWatching();
        _acceptPlayerSignals = false;
        videoSuspended.value = true;
        return;
      }
      if (_handleResumeFailure(value.exception)) return;
    }
    _observePlayer(value);
    if (value.exception.code != FijkException.ok) {
      if (_pipBusy && !_restoringPip) return;
      unawaited(_localAccess.releaseActive());
      _sourceFailure(value.exception, 'toast_get_object_fail'.tr,
          recordDiagnostic: false);
      isLoading.value = false;
      return;
    }
    if (value.state == FijkState.started) {
      _pipCompletedSource = null;
      isAutoPaused.value = false;
    }
    if (value.state == FijkState.completed) _stopWatching();
    if (value.state != FijkState.completed &&
        _pipCompletedSource != sourceGeneration) _completed = false;
    unawaited(pictureInPicture.update(
        ready: value.prepared,
        playing: value.state == FijkState.started,
        size: value.size));
    openRequestedFullscreen();

    // Android 有些情况下会拿不到播放时间, 特殊处理一下
    if (_mediaItem != null && _mediaItem!.duration != value.duration) {
      _playerNotificationHandler();
    }

    // 屏幕常亮切换
    if (value.state == FijkState.started) Wakelock.enable();
    if (value.state == FijkState.paused) Wakelock.disable();

    // 播放预加载完成
    if (value.state == FijkState.prepared) {
      if (value.duration.inMilliseconds > 0) _playerNotificationHandler();
      final trackSource = object.value;
      try {
        final trackInfo = await player.getTrackInfo();
        if (isClosed ||
            sourceGeneration != _sourceGeneration ||
            !identical(trackSource, object.value)) return;
        final parsed = formatIjkTracks(trackInfo);
        _runtime.record(
            RuntimeEvent.track_loaded, {'count': parsed['audio']!.length});
        audioTracks.value = parsed['audio']!;
        timedTextTracks.value = parsed['subtitles']!;
      } catch (error) {
        if (isClosed || sourceGeneration != _sourceGeneration) return;
        DiagnosticLog.instance.record('video.track_info_failed',
            {'failure': classifyFailure(error).name});
        _runtime.failure(RuntimeEvent.track_loaded, error,
            stage: PlaybackStage.track);
      }
    }

    if (value.state == FijkState.completed && !_pipBusy && !_background) {
      await _finishPlayback(sourceGeneration);
    }
  }

  Future<int>? _pendingSampleCompletion;
  int? _pipCompletedSource;

  Future<void> _finishPlayback(int sourceGeneration,
      {bool sample = false}) async {
    // Several player events can carry the same completed state.
    if (_completed ||
        sourceGeneration != _sourceGeneration ||
        isClosed ||
        _changingPlaylist ||
        _changingDecoder) return;
    _completed = true;
    unawaited(Wakelock.disable());
    if (_disc.missingBytes > 0) {
      sourceWarning.value = '已播完当前可读取部分；镜像末尾缺失，播放已停止。';
      DiagnosticLog.instance.record('video.partial_disc_end');
      return;
    }
    currentPos.value = Duration.zero;
    if (sample) {
      _pipCompletedSource = sourceGeneration;
      // Save the zero position immediately. Only playback needs the foreground.
      _pendingSampleCompletion = _saveProgress().then((_) => sourceGeneration);
      await _consumeSampleCompletion();
      return;
    }
    final generation = _generation;
    await _saveProgress();
    if (player.state != FijkState.completed) return;
    await _advanceAfterCompletion(generation);
  }

  Future<void> _consumeSampleCompletion() async {
    final pending = _pendingSampleCompletion;
    if (pending == null || _background || _pipBusy) return;
    final sourceGeneration = await pending;
    if (pending != _pendingSampleCompletion || _background || _pipBusy) return;
    _pendingSampleCompletion = null;
    if (isClosed || sourceGeneration != _sourceGeneration || !_completed) {
      return;
    }
    try {
      await _advanceAfterCompletion(_generation);
    } catch (error) {
      if (isClosed || sourceGeneration != _sourceGeneration) return;
      DiagnosticLog.instance.record('video.pip_completion_failed',
          {'failure': classifyFailure(error).name});
      SmartDialog.showToast(
          PictureInPictureSession.reasonText('PIP_RESTORE_FAILED'));
    }
  }

  Future<void> _advanceAfterCompletion(int generation) async {
    if (_cancelled(generation) || _changingPlaylist || _changingDecoder) return;
    if (playMode.val == PlayMode.SINGLE_LOOP) {
      await player.seekTo(0);
      if (!_cancelled(generation)) await player.start();
    } else if (playMode.val == PlayMode.LIST_LOOP && showPlaylist.value) {
      await switchByGesture(1, automatic: true);
    } else if (playMode.val == PlayMode.PLAY_PAUSE &&
        _pipCompletedSource == _sourceGeneration &&
        player.state != FijkState.completed) {
      // AVPlayer completed while Fijk remained paused at the handoff position.
      // Keep completion latched until a real start and reset its next position.
      await player.seekTo(0);
    }
  }

  /// 通知栏控制器
  void _playerNotificationHandler() {
    final user = Get.find<UserStorage>();
    final art = isLocalPlayback || _localCover != null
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
      artUri: isLocalPlayback
          ? null
          : _localCover != null
              ? Uri.file(_localCover!)
              : art == null
                  ? null
                  : Uri.parse(art.url),
      artHeaders: art?.headers,
    );

    // Add media
    audioHandler.mediaItem.add(_mediaItem);
  }

  /// 切换播放列表文件
  /// [index] 下标
  int? _switchGeneration;
  bool get _changingPlaylist => _switchGeneration != null;
  final loadingFolder = false.obs;

  void cancelFolderChange() {
    if (!loadingFolder.value) return;
    _runtime.playback(_candidateAttempt, RuntimeEvent.playback_cancelled);
    _candidateAttempt = null;
    ++_generation;
    _switchGeneration = null;
    loadingFolder.value = false;
  }

  bool _cancelled(int generation) =>
      isClosed ||
      _background ||
      generation != _generation ||
      _folders?.isCurrent() == false;

  Future<bool> switchByGesture(int direction, {bool automatic = false}) {
    if (direction.abs() != 1 || isLoading.value || objects.isEmpty) {
      return Future.value(false);
    }
    return _switch(currentIndex.value + direction,
        direction: direction, automatic: automatic);
  }

  Future<void> changePlaylist(int index, {bool retry = false}) async {
    await _switch(index, retry: retry);
  }

  // Hold one lock from folder lookup through source preparation. A completion,
  // swipe and notification button must not advance the same clip twice.
  Future<bool> _switch(int index,
      {int? direction, bool automatic = false, bool retry = false}) async {
    if (_pipBusy ||
        _changingPlaylist ||
        _changingDecoder ||
        _cancelled(_generation) ||
        videoSuspended.value) return false;
    _cancelResume();
    final generation = ++_generation;
    _switchGeneration = generation;
    bool cancelled() => _cancelled(generation);
    Timer? loadingDelay;
    VideoFolder? folder = retry ? _retryFolder : null;
    DiscPlaybackSession? pending;
    PlaybackAttempt? switchAttempt;
    final operation = _localAccess.beginOperation();
    try {
      if (direction != null && (index < 0 || index >= objects.length)) {
        if (_folders == null) {
          if (!automatic || objects.length < 2) return false;
          index = 0;
        } else {
          loadingDelay = Timer(const Duration(milliseconds: 350), () {
            if (!cancelled()) loadingFolder.value = true;
          });
          folder = await _folders!.adjacent(
              localDirectoryUri ?? path, direction,
              cancelled: cancelled);
          if (cancelled()) return false;
          if (folder == null) {
            if (automatic) SmartDialog.showToast('已播完当前目录下的所有视频');
            return false;
          }
          index = direction > 0 ? 0 : folder.videos.length - 1;
        }
      }
      final videos = folder?.videos ?? objects;
      if (index < 0 || index >= videos.length) return false;
      if (!retry && folder == null && index == currentIndex.value) {
        SmartDialog.showToast('toast_current_play_file'.tr);
        return false;
      }
      final candidate = videos[index];
      _beginAttempt();
      switchAttempt = _candidateAttempt;
      _checkDiscPlatform(candidate.name ?? '');
      final resolved = await _resolve(candidate,
          directory: folder?.path, operation: operation);
      if (cancelled()) return false;
      final request = isLocalPlayback ? null : _requestFor(resolved);
      final headers = request?.headers ?? <String, String>{};
      pending = DiscPlaybackSession();
      await pending.prepare(
          candidate.name!, request?.url ?? resolved.rawUrl!, headers,
          allowPartial: retry);
      if (cancelled()) return false;
      if (!automatic) await _saveProgress();
      if (cancelled()) return false;
      loadingDelay?.cancel();
      loadingFolder.value = false;
      _commitAttempt();
      await player.reset();
      if (cancelled()) return false;

      // Commit all folder-specific state together after the source is usable.
      _timer?.cancel();
      _progressId = 0;
      final oldDisc = _disc;
      _disc = pending;
      pending = null;
      unawaited(oldDisc.dispose());
      _partialDiscName = retry ? candidate.name : null;
      _retryFolder = null;
      _retryDiscIndex = null;
      sourceError.value = '';
      partialDiscAvailable.value = false;
      _updateDiscWarning();
      if (folder != null) {
        path = folder.path;
        localDirectoryUri = folder.uri;
        objects = videos;
      }
      _localCover = null;
      _requestedFullscreen =
          !player.value.fullScreen && !pictureInPicture.keepPlaying;
      currentIndex.value = index;
      currentName.value = candidate.name!;
      object.value = resolved;
      operation.publish(resolved.rawUrl,
          sourceUri: file.isNotEmpty
              ? PlaybackSource.localUri(file)
              : candidate.rawUrl);
      _mediaRequest = request;
      httpHeaders.value = headers;
      suspendedDuration.value = Duration.zero;
      subtitles.clear();
      audioTracks.clear();
      timedTextTracks.clear();
      updateSubtitleNameList(resolved.related ?? []);
      currentPos.value = Duration.zero;
      await updateProgress();
      if (cancelled()) return false;
      thumbnail.value = resolved.thumb ?? '';
      unawaited(_loadCover());
      _diagnosticStage = PlaybackStage.options;
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      if (cancelled()) return false;
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      if (cancelled()) return false;
      await _openPlayerSource(autoPlay: true);
      await operation.confirm();
      if (cancelled()) return false;
      if (!isLocalPlayback) {
        await CommonUtils.addRecent(resolved, path, candidate.name!);
      }
      if (folder != null && !cancelled()) {
        DiagnosticLog.instance.record('video.folder_changed', {
          'direction': direction,
          'count': videos.length,
          'local': isDeviceFile
        });
        SmartDialog.showToast(
            '已切换到 ${folder.path.split('/').where((s) => s.isNotEmpty).last}',
            displayType: SmartToastType.last,
            displayTime: const Duration(milliseconds: 900));
      }
      return !cancelled();
    } catch (error) {
      await operation.fail();
      if (cancelled()) return false;
      _runtime.playback(switchAttempt, RuntimeEvent.playback_failed,
          stage: identical(_attempt, switchAttempt)
              ? _diagnosticStage
              : PlaybackStage.source,
          error: error);
      if (error is PlatformException && error.code == 'DVD_ISO_INCOMPLETE') {
        _retryDiscIndex = index;
        _retryFolder = folder;
        _sourceFailure(error, '无法打开此视频，请重试', recordDiagnostic: false);
      } else {
        _sourceFailure(error, '视频切换失败，请重试', recordDiagnostic: false);
        SmartDialog.showToast(sourceError.value);
      }
      return false;
    } finally {
      await operation.dispose();
      if (identical(_candidateAttempt, switchAttempt)) _candidateAttempt = null;
      if (cancelled()) {
        _runtime.playback(switchAttempt, RuntimeEvent.playback_cancelled);
      }
      loadingDelay?.cancel();
      if (_switchGeneration == generation) {
        _switchGeneration = null;
        loadingFolder.value = false;
      }
      if (pending != null) await pending.dispose();
    }
  }

  bool _selectingTrack = false;
  Future<bool> _selectNativeTrack(
      String value, int type, int generation, PlaybackAttempt? attempt) async {
    if (_pipBusy || _selectingTrack) return false;
    bool current() =>
        !isClosed &&
        !_background &&
        generation == _sourceGeneration &&
        identical(attempt, _attempt);
    if (!current()) return false;
    _selectingTrack = true;
    final playing = player.state == FijkState.started;
    final position = currentPos.value.inMilliseconds;
    final subtitle = type == IjkPlayerTrackType.TIMEDTEXT;
    final event =
        subtitle ? RuntimeEvent.subtitle_selected : RuntimeEvent.track_selected;
    try {
      final selected = await player.getSelectedTrack(type);
      if (!current()) return false;
      final index = int.parse(value);
      if (selected != index) {
        await player.pause();
        if (!current()) return false;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (!current()) return false;
        await player.selectTrack(index);
        if (!current()) return false;
        await player.seekTo(position);
        if (!current()) return false;
        if (playing) await player.start();
        if (!current()) return false;
      }
      _runtime.record(event);
      SmartDialog.showToast('toast_switch_success'.tr);
      return true;
    } catch (error) {
      if (current()) {
        _runtime.failure(event, error,
            stage: subtitle ? PlaybackStage.subtitle : PlaybackStage.track);
        try {
          if (playing) {
            await player.start();
          } else {
            await player.pause();
          }
        } catch (restoreError) {
          if (current()) {
            _runtime.failure(event, restoreError,
                stage: PlaybackStage.lifecycle);
          }
        }
        if (current()) SmartDialog.showToast('切换失败，请重试');
      }
      return false;
    } finally {
      _selectingTrack = false;
    }
  }

  /// 切换音轨
  Future<void> changeAudioTrack({String? value}) async {
    if (_pipBusy) return;
    final generation = _sourceGeneration;
    final attempt = _attempt;
    if (value == null) {
      value = await showModalActionSheet(
        context: Get.overlayContext!,
        title: 'video_switch_audio'.tr,
        actions: [
          ...audioTracks.map(
            (v) => SheetAction(
              label: '${v['title']}(${v['language']})',
              key: v['index'],
            ),
          ),
        ],
        cancelLabel: 'cancel'.tr,
      );
    }

    if (value != null) {
      await _selectNativeTrack(
          value, IjkPlayerTrackType.AUDIO, generation, attempt);
    }
  }

  /// 更新字幕文件名列表
  void updateSubtitleNameList(List<ObjectModel> related) {
    subtitleNameList.clear();
    related.forEach((v) {
      final ext = p.extension(v.name!).toLowerCase();
      if (ext == '.vtt' || ext == '.srt' || ext == '.ass') {
        subtitleNameList.add(v.name!);
      }
    });
  }

  /// 切换字幕
  Future<void> changeSubtitle({String? value}) async {
    final generation = _sourceGeneration;
    final attempt = _attempt;
    if (value == null) {
      value = await showModalActionSheet(
        context: Get.overlayContext!,
        materialConfiguration: MaterialModalActionSheetConfiguration(),
        title: 'video_switch_subtitle'.tr,
        actions: [
          ...subtitleNameList.map(
            (v) => SheetAction(label: v, key: v),
          ),
          ...timedTextTracks.map(
            (v) => SheetAction(
              label: '${v['title']}(${v['language']})',
              key: 'internal::${v['index']}',
            ),
          ),
          SheetAction(
            label: 'fijkplayer_subtitle_close'.tr,
            key: 'close',
            isDestructiveAction: true,
          ),
        ],
        cancelLabel: 'cancel'.tr,
      );
    }
    if (value == null || isClosed || generation != _sourceGeneration) return;

    // 关闭字幕
    if (value == 'close') {
      showTimedText.value = false;
      _runtime.record(RuntimeEvent.subtitle_selected, {'status': 'disabled'});
      subtitles.value = [];
      subtitles.refresh();
      SmartDialog.showToast('toast_subtitle_closed'.tr);
      return;
    }

    // 切换内置字幕
    if (value.startsWith('internal::')) {
      final changed = await _selectNativeTrack(
          value.substring('internal::'.length),
          IjkPlayerTrackType.TIMEDTEXT,
          generation,
          attempt);
      if (changed &&
          !isClosed &&
          generation == _sourceGeneration &&
          identical(attempt, _attempt)) {
        showTimedText.value = true;
      }
      return;
    }

    try {
      SmartDialog.showLoading(msg: 'toast_switch_loading'.tr);
      final _object = await DownloadHelper.getDownloadUrl(path, value);
      final request = _requestFor(_object);
      final response = await DioService.to.dio.get(
        request.url,
        options: Options(
          headers: request.headers,
          responseDecoder: (List<int> responseBytes, RequestOptions options,
              ResponseBody responseBody) {
            String _data = '';
            try {
              _data = hasUtf32Bom(responseBytes)
                  ? utf32.decode(responseBytes)
                  : (hasUtf16Bom(responseBytes)
                      ? utf16.decode(responseBytes)
                      : utf8.decode(responseBytes));
            } catch (e) {
              _data = gbk.decode(responseBytes);
            }
            return _data;
          },
        ),
      );

      // 获取文件后缀
      final ext = p.extension(value).toLowerCase();

      // ass 单独处理
      if (ext == '.ass') {
        showTimedText.value = false;
        subtitles.value = await CommonUtils.ass2srt(response.data);
        subtitles.refresh();

        SmartDialog.dismiss();
        SmartDialog.showToast('toast_switch_success'.tr);
        return;
      }

      // 字幕类型
      final subtitleType =
          ext == '.vtt' ? SubtitleType.webvtt : SubtitleType.srt;

      // 解析字幕文件
      final data = await SubtitleDataRepository(
        subtitleController: SubtitleController(
          subtitlesContent: response.data,
          subtitleType: subtitleType,
        ),
      ).getSubtitles();

      showTimedText.value = false;
      subtitles.value = data.subtitles;
      _runtime
          .record(RuntimeEvent.subtitle_loaded, {'count': subtitles.length});
      subtitles.refresh();

      SmartDialog.dismiss();
      SmartDialog.showToast('toast_switch_success'.tr);
    } catch (e) {
      SmartDialog.dismiss();
      SmartDialog.showToast('toast_switch_subtitle_fail'.tr);
    }
  }

  /// 更新本地播放进度
  Future<void> updateProgress() async {
    final progress = await DatabaseService.to.database.progressDao
        .findProgressByServerIdAndPath(
            serverId.value, progressPath, currentName.value);

    if (progress != null) {
      _progressId = progress.id!;
      currentPos.value = Duration(milliseconds: progress.currentPos);
    } else {
      _progressId =
          await DatabaseService.to.database.progressDao.insertProgress(
        ProgressEntity(
          serverId: serverId.value,
          path: progressPath,
          name: currentName.value,
          currentPos: 0,
        ),
      );
    }

    if (isClosed) return;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());
  }

  Future<void> _saveProgress() async {
    if (isClosed || _progressId == 0) return;
    try {
      await DatabaseService.to.database.progressDao.updateProgress(
        ProgressEntity(
          id: _progressId,
          serverId: serverId.value,
          path: progressPath,
          name: currentName.value,
          currentPos: currentPos.value.inMilliseconds,
        ),
      );
    } catch (_) {
      DiagnosticLog.instance.record('video.progress_save_failed');
    }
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
  void onPaused() {
    _runtime.record(RuntimeEvent.lifecycle_background);
    _background = true;
    unawaited(_suspendVideo());
  }

  @override
  void onResumed() {
    _runtime.record(RuntimeEvent.lifecycle_resumed);
    final handled = _backgroundHandled;
    _background = false;
    _backgroundHandled = false;
    pictureInPicture.consumeReturn();
    if (handled && !isClosed && !_pipBusy && !pictureInPicture.keepPlaying) {
      if (_resumeState == _ResumeState.retained && _playerFailed) {
        _stopWatching();
        videoSuspended.value = true;
      }
      _acceptPlayerSignals = !videoSuspended.value;
      if (sourceError.isEmpty &&
          (videoSuspended.value ||
              _resumeState == _ResumeState.retained ||
              player.state == FijkState.paused)) {
        ++controlsRevealToken.value;
      }
    }
    final pending = _pendingPipRestore;
    if (pending != null) {
      unawaited(_resumePendingPipRestore(pending));
    }
    unawaited(_consumeSampleCompletion());
  }

  @override
  void onInactive() {}

  @override
  void onDetached() {}

  @override
  void onHidden() {
    _background = true;
    unawaited(_suspendVideo());
  }

  @override
  void onClose() {
    _cancelResume();
    final waiter = _pipRestoreWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    _pendingPipRestore = null;
    _pendingSampleCompletion = null;
    ++_sourceGeneration;
    _runtime.playback(_candidateAttempt, RuntimeEvent.playback_cancelled);
    _runtime.playback(_attempt, RuntimeEvent.playback_cancelled);
    _acceptPlayerSignals = false;
    super.onClose();
    unawaited(_disc.dispose());

    _timer?.cancel();
    unawaited(pictureInPicture.dispose());
    _currentPosSubs?.cancel();
    audioHandler.closeStreamController(player);
    player.removeListener(_fijkValueListener);
    unawaited(player.release().whenComplete(_localAccess.dispose));

    Wakelock.disable();
  }
}
