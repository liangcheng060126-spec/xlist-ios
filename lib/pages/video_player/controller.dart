import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:xlist/services/video_thumbnail_cache.dart';
import 'package:xlist/services/disc_playback.dart';
import 'package:xlist/services/picture_in_picture.dart';
import 'package:xlist/helper/foreground_video_player.dart';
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
import 'package:xlist/database/entity/index.dart';

class VideoPlayerController extends SuperController {
  final object = ObjectModel().obs;
  final userInfo = UserModel().obs; // 用户信息
  final httpHeaders = Map<String, String>().obs;
  final serverId = Get.find<UserStorage>().serverId.val.obs;
  final isLoading = true.obs; // 是否正在加载
  final sourceError = ''.obs;
  final partialDiscAvailable = false.obs, sourceWarning = ''.obs;
  String? _partialDiscName;
  bool _initialOpened = false;
  int? _retryDiscIndex;
  final _disc = DiscPlaybackSession();
  String get _playerUrl => _disc.url ?? object.value.rawUrl ?? '';
  Map<String, String> get _playerHeaders =>
      _disc.url == null ? httpHeaders : {};
  bool get allowPartialIso =>
      _partialDiscName != null && object.value.name == _partialDiscName;
  Future<void> _prepareDisc() async {
    await _disc.prepare(object.value.name ?? currentName.value,
        object.value.rawUrl ?? '', Map<String, String>.from(httpHeaders),
        allowPartial: allowPartialIso);
    sourceWarning.value = _disc.missingBytes > 0
        ? '正在播放可读取部分，约 ${(_disc.missingBytes / 1048576).toStringAsFixed(1)} MiB 缺失；播到现有内容末尾即停止。'
        : '';
  }

  void _sourceFailure(Object error, String fallback) {
    partialDiscAvailable.value =
        error is PlatformException && error.code == 'DVD_ISO_INCOMPLETE';
    sourceError.value =
        error is PlatformException && error.code.startsWith('DVD_ISO')
            ? error.message ?? '无法读取 DVD ISO'
            : fallback;
  }

  Future<void> playReadableDisc() async {
    if (isClosed || isLoading.value || !partialDiscAvailable.value) return;
    _partialDiscName = object.value.name ?? currentName.value;
    partialDiscAvailable.value = false;
    sourceError.value = '';
    isLoading.value = true;
    try {
      if (!_initialOpened) {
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

  Map<String, String> _playbackHeaders(ObjectModel item) {
    final user = Get.find<UserStorage>();
    return MediaRequest.resolve(item.rawUrl,
                serverUrl: user.serverUrl.val,
                token: user.token.val,
                account: '${user.serverId.val}:${user.id.val}',
                provider: item.provider)
            ?.headers ??
        DriverHelper.getHeaders(item.provider, item.rawUrl);
  }

  Future<void> _loadCover() async {
    if (isLocalPlayback ||
        DiscPlaybackSession.handles(object.value.name ?? currentName.value))
      return;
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
      await player.setCover(CachedNetworkImageProvider(request.url,
          headers: request.headers, cacheKey: request.cacheKey));
    }
    if (file.isNotEmpty) return;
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
    if (_changingDecoder ||
        _changingPlaylist ||
        _background ||
        isClosed ||
        object.value.rawUrl == null) return;
    _changingDecoder = true;
    final position = currentPos.value;
    final playing = player.state == FijkState.started;
    SmartDialog.showLoading();
    try {
      useHardwareDecode.toggle();
      await player.reset();
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      await player.setOption(
          FijkOption.playerCategory, 'seek-at-start', position.inMilliseconds);
      unawaited(_loadCover());
      await player.setDataSource(_playerUrl, autoPlay: playing);
    } catch (_) {
      SmartDialog.showToast('toast_get_object_fail'.tr);
    } finally {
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
  final String path = Get.arguments['path'] ?? '';
  final String name = Get.arguments['name'] ?? '';
  List<ObjectModel> objects = Get.arguments['objects'] ?? [];

  // 下载页面点击
  final String file = Get.arguments['file'] ?? '';
  final int downloadId = Get.arguments['downloadId'] ?? 0;
  final bool isDeviceFile = Get.arguments['localPlayback'] == true;
  final String? _selectedUri = Get.arguments['selectedUri'];
  final String? localDirectoryUri = Get.arguments['localDirectoryUri'];
  bool get isLocalPlayback => isDeviceFile || file.isNotEmpty;
  String get progressPath => isDeviceFile ? object.value.rawUrl ?? path : path;

  Future<ObjectModel> _resolve(ObjectModel candidate) => PlaybackSource.resolve(
      candidate: candidate,
      local: isLocalPlayback,
      file: file,
      remoteLoader: () =>
          DownloadHelper.getDownloadUrl(path, candidate.name ?? name));

  // 初始化播放器
  late final FijkPlayer player =
      ForegroundVideoPlayer(beforeStart: _prepareForegroundPlayback);
  final videoSuspended = false.obs;
  bool _background = false;
  Future<void>? _suspendJob;

  Future<bool> _prepareForegroundPlayback() async {
    if (isClosed || _background) return false;
    await _suspendJob;
    if (isClosed || _background) return false;
    if (videoSuspended.value) {
      final url = object.value.rawUrl;
      if (url == null || url.isEmpty) return false;
      await player.reset();
      await _prepareDisc();
      if (isClosed || _background) {
        await _disc.suspend();
        return false;
      }
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      await player.setDataSource(_playerUrl, autoPlay: false);
      if (isClosed || _background) {
        if (!isClosed) await player.reset();
        return false;
      }
      videoSuspended.value = false;
      DiagnosticLog.instance.record('video.foreground_restore');
    }
    return true;
  }

  Future<void> _suspendVideo() async {
    if (isClosed || pictureInPicture.keepPlaying) return;
    _background = true;
    isAutoPaused.value = false;
    if (videoSuspended.value) return;
    videoSuspended.value = true;
    _suspendJob = () async {
      try {
        await player.reset();
        await _disc.suspend();
        await Wakelock.disable();
        DiagnosticLog.instance.record('video.background_suspend');
      } catch (e, stack) {
        if (!isClosed)
          DiagnosticLog.instance
              .error('video.background_suspend_failed', e, stack);
      }
    }();
    await _suspendJob;
    _suspendJob = null;
  }

  late final pictureInPicture = PictureInPictureSession(
      play: () => player.start(), pause: () => player.pause());
  Timer? _resumeTimer;

  Future<void> enterPictureInPicture([Rect? source]) async {
    if (isClosed || _changingPlaylist || _changingDecoder) return;
    _resumeTimer?.cancel();
    try {
      if (source == null) {
        final render = fijkViewKey.currentContext?.findRenderObject();
        if (render is RenderBox && render.hasSize) {
          source = render.localToGlobal(Offset.zero) & render.size;
        }
      }
      await pictureInPicture.update(
          ready: player.value.prepared,
          playing: player.state == FijkState.started,
          size: player.value.size);
      await pictureInPicture.enter(
          source: source,
          pixelRatio: WidgetsBinding
              .instance.platformDispatcher.views.first.devicePixelRatio);
    } catch (error) {
      if (!isClosed)
        SmartDialog.showToast(error is PlatformException
            ? error.message ?? '无法进入小窗播放'
            : error is StateError
                ? error.message.toString()
                : '无法进入小窗播放，请稍后重试');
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

    // 过滤掉非视频文件
    objects = objects
        .where((o) => isDeviceFile
            ? o.type == FileType.VIDEO
            : PreviewHelper.isVideo(o.name ?? ''))
        .toList();
    if (!isLocalPlayback) userInfo.value = await UserRepository.me();
    if (isDeviceFile) serverId.value = 0;

    // 当前播放文件名
    currentName.value = name;
    currentIndex.value = objects.indexWhere((o) => o.name == name); // 当前播放文件下标
    if (isDeviceFile)
      currentIndex.value = objects.indexWhere((o) => o.rawUrl == _selectedUri);
    if (currentIndex.value < 0 && objects.isNotEmpty) currentIndex.value = 0;
    showPlaylist.value = objects.length > 1; // 是否显示播放列表

    // PlayerNotificationService
    audioHandler.initializeStreamController(player, showPlaylist.value, true);
    audioHandler.playbackState.addStream(audioHandler.streamController.stream);
    audioHandler.setVideoFunctions(
        player.start, player.pause, player.seekTo, player.stop);

    await _openInitialVideo();
  }

  Future<void> _openInitialVideo() async {
    // 获取视频播放地址
    {
      try {
        object.value = await _resolve(objects.isNotEmpty
            ? objects[currentIndex.value]
            : ObjectModel.fromJson(
                {'name': name, 'type': FileType.VIDEO, 'size': 0}));
        httpHeaders.value =
            isLocalPlayback ? {} : _playbackHeaders(object.value);
        await _prepareDisc();
        if (isClosed) return;
      } catch (e) {
        isLoading.value = false;
        _sourceFailure(e, 'toast_get_object_fail'.tr);
        SmartDialog.showToast(sourceError.value);
        return;
      }
    }

    // 获取字幕文件名列表
    updateSubtitleNameList(object.value.related ?? []);
    thumbnail.value = object.value.thumb ?? '';

    // 获取服务器 id
    if (Get.arguments['serverId'] != null) {
      serverId.value = Get.arguments['serverId'] ?? 0;
    }

    // 更新播放进度
    await updateProgress();

    // 初始化播放器
    await FijkHelper.setFijkOption(player,
        headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
    await player.setOption(FijkOption.playerCategory, 'seek-at-start',
        currentPos.value.inMilliseconds);
    player.addListener(_fijkValueListener);
    unawaited(_loadCover());
    if (!_background) {
      await player.setDataSource(_playerUrl, autoPlay: isAutoPlay);
    }

    // 监听播放进度
    _currentPosSubs = player.onCurrentPosUpdate.listen((v) {
      if (!videoSuspended.value) currentPos.value = v;
    });

    // 加入最近浏览
    if (!isLocalPlayback) await CommonUtils.addRecent(object.value, path, name);

    // 绑定进度监听
    isLoading.value = false; // 加载完成
    _initialOpened = true;
  }

  bool _requestedFullscreen = Get.arguments['fullScreen'] == true;
  bool _fullscreenScheduled = false;

  void openRequestedFullscreen() {
    if (!_requestedFullscreen ||
        _fullscreenScheduled ||
        isClosed ||
        !player.value.prepared) return;
    _fullscreenScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fullscreenScheduled = false;
      if (isClosed || fijkViewKey.currentContext == null) return;
      _requestedFullscreen = false;
      player.enterFullScreen();
    });
  }

  /// todo 切到后台, 播放其他 app 声音源再暂停, 再切回来, 会自动播放, 但是声音消失了
  void _fijkValueListener() async {
    FijkValue value = player.value;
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
      final trackInfo = await player.getTrackInfo(); // 获取音轨信息
      final _audioTracks = <Map<String, String>>[];
      final _timedTextTracks = <Map<String, String>>[];
      for (var index = 0; index < trackInfo.length; index++) {
        final track = trackInfo[index];
        if (track['type'] == IjkPlayerTrackType.AUDIO) {
          _audioTracks.add({
            'index': index.toString(),
            'title': CommonUtils.formatIjkTrack(track['title']),
            'language': track['language'],
            'info': track['info'],
          });
        } else if (track['type'] == IjkPlayerTrackType.TIMEDTEXT) {
          _timedTextTracks.add({
            'index': index.toString(),
            'title': CommonUtils.formatIjkTrack(track['title']),
            'language': track['language'],
            'info': track['info'],
          });
        }
      }
      audioTracks.value = _audioTracks;
      timedTextTracks.value = _timedTextTracks;
    }

    // 播放完成
    if (value.state == FijkState.completed && !_background) {
      if (_disc.missingBytes > 0) {
        sourceWarning.value = '已播完当前可读取部分；镜像末尾缺失，播放已停止。';
        await Wakelock.disable();
        DiagnosticLog.instance.record('video.partial_disc_end');
        return;
      }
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

      // 列表循环
      if (playMode.val == PlayMode.LIST_LOOP && showPlaylist.isTrue) {
        player.seekTo(0);
        currentIndex.value == objects.length - 1
            ? changePlaylist(0)
            : changePlaylist(currentIndex.value + 1);
        return;
      }

      // 单集循环
      if (playMode.val == PlayMode.SINGLE_LOOP && showPlaylist.isTrue) {
        player.seekTo(0);
        player.start();
        return;
      }
    }
  }

  /// 通知栏控制器
  void _playerNotificationHandler() {
    _mediaItem = MediaItem(
      id: '${path}${currentName.value}',
      title: CommonUtils.formatFileNme(currentName.value),
      duration: player.value.duration,
      artUri: isLocalPlayback
          ? null
          : _localCover != null
              ? Uri.file(_localCover!)
              : object.value.thumb != null && object.value.thumb!.isNotEmpty
                  ? Uri.parse(object.value.thumb!)
                  : Uri.parse(
                      'https://s2.loli.net/2023/07/05/viCwFoLceMtAB3m.jpg'),
      artHeaders: httpHeaders,
    );

    // Add media
    audioHandler.mediaItem.add(_mediaItem);
  }

  /// 切换播放列表文件
  /// [index] 下标
  bool _changingPlaylist = false;

  Future<bool> switchByGesture(int direction) async {
    final index = currentIndex.value + direction;
    if (isClosed ||
        _changingPlaylist ||
        _changingDecoder ||
        isLoading.value ||
        objects.length < 2 ||
        index < 0 ||
        index >= objects.length) return false;
    await changePlaylist(index);
    return !isClosed && currentIndex.value == index;
  }

  Future<void> changePlaylist(int index, {bool retry = false}) async {
    if (isClosed ||
        _changingPlaylist ||
        _changingDecoder ||
        index < 0 ||
        index >= objects.length) return;
    final _object = objects[index];
    if (!retry &&
        (isDeviceFile
            ? _object.rawUrl == object.value.rawUrl
            : _object.name == currentName.value)) {
      SmartDialog.showToast('toast_current_play_file'.tr);
      return;
    }

    _changingPlaylist = true;
    try {
      // 获取视频播放地址
      SmartDialog.showLoading();
      try {
        final resolved = await _resolve(_object);
        if (isClosed) return;
        object.value = resolved;
        httpHeaders.value =
            isLocalPlayback ? {} : _playbackHeaders(object.value);
        await _prepareDisc();
        if (isClosed) return;
        sourceError.value = '';
        partialDiscAvailable.value = false;
      } catch (e) {
        SmartDialog.dismiss();
        _retryDiscIndex = index;
        _sourceFailure(e, '无法打开此视频，请重试');
        SmartDialog.showToast(sourceError.value);
        return;
      }

      // 更新初始化信息
      currentIndex.value = index;
      currentName.value = _object.name!;
      isAutoPaused.value = false;
      subtitles.clear();
      audioTracks.clear();
      timedTextTracks.clear();

      // 获取字幕文件名列表
      updateSubtitleNameList(object.value.related ?? []);

      // 重置播放器信息
      SmartDialog.dismiss();
      await player.reset();
      if (isClosed) return;
      currentPos.value = Duration.zero;
      await updateProgress(); // 更新播放进度

      thumbnail.value = object.value.thumb ?? '';
      unawaited(_loadCover());

      // 初始化播放器
      await FijkHelper.setFijkOption(player,
          headers: _playerHeaders, hardwareDecode: useHardwareDecode.value);
      await player.setOption(FijkOption.playerCategory, 'seek-at-start',
          currentPos.value.inMilliseconds);
      if (!_background) {
        await player.setDataSource(_playerUrl, autoPlay: true);
      } else {
        await _disc.suspend();
      }

      // 加入最近浏览
      if (!isLocalPlayback)
        await CommonUtils.addRecent(object.value, path, _object.name!);
      SmartDialog.showToast('toast_switch_success'.tr);
    } catch (_) {
      if (!isClosed) SmartDialog.showToast('视频切换失败，请重试');
    } finally {
      _changingPlaylist = false;
      SmartDialog.dismiss();
    }
  }

  /// 切换音轨
  void changeAudioTrack({String? value}) async {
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
      final track = await player.getSelectedTrack(IjkPlayerTrackType.AUDIO);
      if (track == int.parse(value)) {
        SmartDialog.showToast('toast_current_audio_track'.tr);
        return;
      }

      player.pause();
      Future.delayed(Duration(milliseconds: 500), () {
        player.selectTrack(int.parse(value!));
        player.seekTo(currentPos.value.inMilliseconds);
        player.start();
        SmartDialog.showToast('toast_switch_success'.tr);
      });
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
  void changeSubtitle({String? value}) async {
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
    if (value == null) return;

    // 关闭字幕
    if (value == 'close') {
      showTimedText.value = false;
      subtitles.value = [];
      subtitles.refresh();
      SmartDialog.showToast('toast_subtitle_closed'.tr);
      return;
    }

    // 切换内置字幕
    if (value.startsWith('internal::')) {
      final _value = value.replaceAll('internal::', '');
      final track = await player.getSelectedTrack(IjkPlayerTrackType.TIMEDTEXT);
      if (track == int.parse(_value)) {
        if (showTimedText.value) {
          SmartDialog.showToast('toast_current_subtitle'.tr);
        }

        if (!showTimedText.value) {
          SmartDialog.showToast('toast_switch_success'.tr);
        }

        showTimedText.value = true; // 显示字幕
        return;
      }

      player.pause();
      Future.delayed(Duration(milliseconds: 500), () async {
        await player.selectTrack(int.parse(_value));
        await player.seekTo(currentPos.value.inMilliseconds);
        await player.start();

        showTimedText.value = true; // 显示字幕
        SmartDialog.showToast('toast_switch_success'.tr);
      });
      return;
    }

    try {
      SmartDialog.showLoading(msg: 'toast_switch_loading'.tr);
      final _object = await ObjectRepository.get(path: '${path}${value}');
      final response = await DioService.to.dio.get(
        _object.rawUrl!,
        options: Options(
          headers: httpHeaders,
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

    // 每五秒记录一下播放进度
    _timer?.cancel();
    _timer = Timer.periodic(Duration(seconds: 5), (timer) async {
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
    DownloadHelper.file(
        path, currentName.value, object.value.type!, object.value.size!);
  }

  @override
  void onPaused() {
    _resumeTimer?.cancel();
    unawaited(_suspendVideo());
  }

  @override
  void onResumed() {
    _resumeTimer?.cancel();
    _background = false;
    pictureInPicture.consumeReturn();
  }

  @override
  void onInactive() {}

  @override
  void onDetached() {}

  @override
  void onHidden() {
    unawaited(_suspendVideo());
  }

  @override
  void onClose() {
    super.onClose();
    unawaited(_disc.dispose());

    _timer?.cancel();
    _resumeTimer?.cancel();
    unawaited(pictureInPicture.dispose());
    _currentPosSubs?.cancel();
    audioHandler.closeStreamController(player);
    player.removeListener(_fijkValueListener);
    player.release();

    Wakelock.disable();
  }
}
