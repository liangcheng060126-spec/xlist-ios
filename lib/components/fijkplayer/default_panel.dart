import 'dart:math';
import 'dart:async';

import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:fijkplayer/fijkplayer.dart';
import 'package:subtitle_wrapper_package/subtitle_wrapper_package.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/helper/playback_gestures.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/helper/fijk_helper.dart';
import 'package:xlist/pages/video_player/index.dart';
import 'package:xlist/components/fijkplayer/slider.dart';
import 'package:xlist/components/fijkplayer/error_state.dart';

double speed = 1.0;
const double barHeight = 64.0;

class FijkDefaultPanel extends StatefulWidget {
  final FijkPlayer player;
  final BuildContext buildContext;
  final Size viewSize;
  final Rect texturePos;
  final String playerTitle;
  final List<Subtitle> subtitles;
  final List<String> subtitleNameList;
  final List<Map<String, String>> audioTracks;
  final List<Map<String, String>> timedTextTracks;
  final bool showPlaylist;
  final bool showTimedText;
  final Future<bool> Function(int)? onSwitchVideo;
  final Future<void> Function(Rect?)? onEnterPip;
  final bool suspended;
  final bool restoring;
  final int revealToken;
  final Duration fallbackPosition;
  final Duration fallbackDuration;

  const FijkDefaultPanel({
    required this.player,
    required this.buildContext,
    required this.viewSize,
    required this.texturePos,
    required this.playerTitle,
    required this.subtitles,
    required this.subtitleNameList,
    required this.audioTracks,
    required this.timedTextTracks,
    this.onSwitchVideo,
    this.onEnterPip,
    this.showPlaylist = false,
    this.showTimedText = true,
    this.suspended = false,
    this.restoring = false,
    this.revealToken = 0,
    this.fallbackPosition = Duration.zero,
    this.fallbackDuration = Duration.zero,
  });

  @override
  _FijkDefaultPanelState createState() => _FijkDefaultPanelState();
}

class _FijkDefaultPanelState extends State<FijkDefaultPanel>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  FijkPlayer get player => widget.player;
  Size get viewSize => widget.viewSize;
  Rect get texturePos => widget.texturePos;
  List<Subtitle> get subtitles => widget.subtitles;
  bool get showTimedText => widget.showTimedText;

  FijkState? _playerState;
  bool _isPlaying = false;

  Duration _currentPos = Duration();
  StreamSubscription? _currentPosSubs;

  // 是否显示各个组件
  bool _subtitleDrawerState = false;
  bool _audioDrawerState = false;
  bool _playlistDrawerState = false;

  AnimationController? _animationController;
  Animation<Offset>? _animation;
  Timer? _drawerOpenTimer;

  @override
  void initState() {
    super.initState();

    _animationController = AnimationController(
      duration: const Duration(milliseconds: 280),
      vsync: this,
    );

    // init animation
    _animation = Tween(begin: Offset(1, 0), end: Offset.zero)
        .animate(_animationController!);

    // init plater state
    setState(() {
      _playerState = player.value.state;
    });
    if (player.value.duration.inMilliseconds > 0 && !_isPlaying) {
      setState(() {
        _isPlaying = true;
      });
    }

    // Listener
    _fijkValueListener();
    player.addListener(_fijkValueListener);
    _currentPosSubs = player.onCurrentPosUpdate.listen((v) {
      if (!mounted) return;
      setState(() {
        _currentPos = v;
      });
    });
  }

  @override
  void dispose() {
    _currentPosSubs?.cancel();
    _drawerOpenTimer?.cancel();
    _animationController!.dispose();
    _animationController = null;
    player.removeListener(_fijkValueListener);
    super.dispose();
  }

  // 获得播放器状态
  void _fijkValueListener() {
    if (!mounted) return;
    FijkValue value = player.value;

    if (value.duration.inMilliseconds > 0 && !_isPlaying) {
      setState(() {
        _isPlaying = true;
      });
    }

    setState(() {
      _playerState = value.state;
    });
  }

  // 切换字幕列表显示状态
  void changeSubtitleDrawerState(bool state) {
    if (!mounted) return;
    if (state) {
      setState(() {
        _subtitleDrawerState = state;
      });
    }
    _scheduleDrawerOpen();
  }

  // 切换音轨列表显示状态
  void changeAudioDrawerState(bool state) {
    if (!mounted) return;
    if (state) {
      setState(() {
        _audioDrawerState = state;
      });
    }
    _scheduleDrawerOpen();
  }

  // 切换播放列表显示状态
  void changePlaylistDrawerState(bool state) {
    if (!mounted) return;
    if (state) {
      setState(() {
        _playlistDrawerState = state;
      });
    }
    _scheduleDrawerOpen();
  }

  void _scheduleDrawerOpen() {
    _drawerOpenTimer?.cancel();
    _drawerOpenTimer = Timer(const Duration(milliseconds: 100), () {
      if (mounted) _animationController?.forward();
    });
  }

  Future<bool> _reverseDrawer() async {
    _drawerOpenTimer?.cancel();
    if (!mounted) return false;
    try {
      await _animationController!.reverse().orCancel;
      return mounted;
    } on TickerCanceled {
      return false;
    }
  }

  // 抽屉列表
  Widget _buildPublicDrawer(Widget child) {
    return Container(
      alignment: Alignment.centerRight,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: () async {
                if (!await _reverseDrawer()) return;
                setState(() {
                  _subtitleDrawerState = false;
                  _audioDrawerState = false;
                  _playlistDrawerState = false;
                });
              },
            ),
          ),
          Container(
            child: SlideTransition(
              position: _animation!,
              child: Container(
                height: Get.height,
                width: 320,
                child: Scaffold(
                  backgroundColor: Colors.black.withOpacity(0.8),
                  appBar: AppBar(
                    backgroundColor: Colors.black.withOpacity(0.3),
                    automaticallyImplyLeading: false,
                    elevation: 0.1,
                    actions: [
                      IconButton(
                        icon: Icon(Icons.close),
                        onPressed: () async {
                          if (!await _reverseDrawer()) return;
                          setState(() {
                            _subtitleDrawerState = false;
                            _audioDrawerState = false;
                            _playlistDrawerState = false;
                          });
                        },
                      ),
                    ],
                  ),
                  body: Container(height: Get.height, child: child),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 字幕切换列表
  Widget _buildSubtitleList() {
    // 合并 subtitleNameList+timedTextTracks
    final _subtitleList = List<Map<String, String>>.empty(growable: true);
    widget.subtitleNameList.forEach((v) {
      _subtitleList.add({'label': v, 'key': v});
    });
    widget.timedTextTracks.forEach((v) {
      _subtitleList.add({
        'label': '${v['title']}(${v['language']})',
        'key': 'internal::${v['index']}',
      });
    });

    // 添加关闭字幕
    _subtitleList.add(
      {'label': 'fijkplayer_subtitle_close'.tr, 'key': 'close'},
    );

    return ListView.separated(
      shrinkWrap: true,
      separatorBuilder: (context, index) => Divider(
        height: 0.5,
        indent: 10,
        endIndent: 10,
      ),
      itemCount: _subtitleList.length,
      itemBuilder: (context, index) {
        return CupertinoListTile(
          title: Container(
            child: Text(
              _subtitleList[index]['label'] ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Get.textTheme.bodyLarge?.copyWith(
                color: _subtitleList[index]['key'] == 'close'
                    ? Colors.red
                    : Colors.white,
              ),
            ),
          ),
          onTap: () async {
            final value = _subtitleList[index]['key'];
            final videoPlayerController = Get.find<VideoPlayerController>();
            videoPlayerController.changeSubtitle(value: value);
            if (!await _reverseDrawer()) return;
            setState(() {
              _subtitleDrawerState = false;
            });
          },
        );
      },
    );
  }

  // 音轨切换列表
  Widget _buildAudioList() {
    final _audioList = List<Map<String, String?>>.empty(growable: true);
    widget.audioTracks.forEach((v) {
      _audioList.add({
        'label': '${v['title']}(${v['language']})',
        'key': v['index'],
      });
    });

    return ListView.separated(
      shrinkWrap: true,
      separatorBuilder: (context, index) => Divider(
        height: 0.5,
        indent: 10,
        endIndent: 10,
      ),
      itemCount: _audioList.length,
      itemBuilder: (context, index) {
        return CupertinoListTile(
          title: Container(
            child: Text(
              _audioList[index]['label'] ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Get.textTheme.bodyLarge?.copyWith(
                color: _audioList[index]['key'] == 'close'
                    ? Colors.red
                    : Colors.white,
              ),
            ),
          ),
          onTap: () async {
            final value = _audioList[index]['key'];
            final videoPlayerController = Get.find<VideoPlayerController>();
            videoPlayerController.changeAudioTrack(value: value);
            if (!await _reverseDrawer()) return;
            setState(() {
              _audioDrawerState = false;
            });
          },
        );
      },
    );
  }

  // 字幕
  Widget _buildSubtitle() {
    String timedText = '';
    if (showTimedText)
      timedText = player.value.timedText
          .replaceAll(RegExp(r'({.+?})'), '')
          .replaceAll('\\N', '\n')
          .trim();

    // 外挂的字幕
    final subtitle = subtitles.firstWhereOrNull(
      (s) => _currentPos >= s.startTime && _currentPos <= s.endTime,
    );
    if (subtitle != null && !showTimedText) timedText = subtitle.text;

    // 字幕样式
    final style = player.value.fullScreen || CommonUtils.isPad
        ? Get.textTheme.titleLarge
        : Get.textTheme.bodySmall;

    return Positioned(
      left: 0,
      right: 0,
      bottom: player.value.fullScreen ? 10 : 5,
      child: Center(
        child: Text(
          timedText,
          maxLines: 2,
          textAlign: TextAlign.center,
          style: style?.copyWith(
            color: Colors.white,
            height: 1.3,
            fontFamily: 'PingFang SC',
            shadows: [
              Shadow(color: Colors.black38, offset: Offset(1, 1), blurRadius: 1)
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin
    Rect rect = player.value.fullScreen
        ? Rect.fromLTWH(
            0,
            0,
            widget.viewSize.width,
            widget.viewSize.height,
          )
        : Rect.fromLTRB(
            max(0.0, widget.texturePos.left),
            max(0.0, widget.texturePos.top),
            min(widget.viewSize.width, widget.texturePos.right),
            min(widget.viewSize.height, widget.texturePos.bottom),
          );

    List<Widget> ws = [];

    if (_playerState == FijkState.error &&
        !widget.restoring &&
        !widget.suspended) {
      ws.add(ErrorState(
        player: widget.player,
        playerTitle: widget.playerTitle,
      ));
    } else {
      ws.add(_buildSubtitle()); // 字幕

      // 抽屉组件 & 手势组件
      if (_subtitleDrawerState == true &&
          widget.player.value.fullScreen &&
          !widget.suspended &&
          !widget.restoring) {
        ws.add(_buildPublicDrawer(_buildSubtitleList()));
      } else if (_audioDrawerState == true &&
          widget.player.value.fullScreen &&
          !widget.suspended &&
          !widget.restoring) {
        ws.add(_buildPublicDrawer(_buildAudioList()));
      } else {
        ws.add(_buildGestureDetector(
          player: widget.player,
          texturePos: widget.texturePos,
          playerTitle: widget.playerTitle,
          viewSize: widget.viewSize,
          showNextEpisodeBtn: widget.showPlaylist,
          onSwitchVideo: widget.onSwitchVideo,
          onEnterPip: widget.onEnterPip,
          showSubtitleDrawerBtn: widget.subtitleNameList.isNotEmpty ||
              widget.timedTextTracks.isNotEmpty,
          showAudioDrawerBtn: widget.audioTracks.length > 1,
          showPlaylistDrawerBtn: false,
          changeSubtitleDrawerState: changeSubtitleDrawerState,
          changeAudioDrawerState: changeAudioDrawerState,
          changePlaylistDrawerState: changePlaylistDrawerState,
          suspended: widget.suspended,
          restoring: widget.restoring,
          revealToken: widget.revealToken,
          fallbackPosition: widget.fallbackPosition,
          fallbackDuration: widget.fallbackDuration,
        ));
      }
    }

    return Positioned.fromRect(
      rect: rect,
      child: Stack(
        children: ws,
      ),
    );
  }

  @override
  bool get wantKeepAlive => true;
}

class _buildGestureDetector extends StatefulWidget {
  final FijkPlayer player;
  final Size viewSize;
  final Rect texturePos;
  final String playerTitle;
  final bool showNextEpisodeBtn;
  final Future<bool> Function(int)? onSwitchVideo;
  final Future<void> Function(Rect?)? onEnterPip;
  final bool showSubtitleDrawerBtn;
  final bool showAudioDrawerBtn;
  final bool showPlaylistDrawerBtn;
  final Function changeSubtitleDrawerState;
  final Function changeAudioDrawerState;
  final Function changePlaylistDrawerState;
  final bool suspended;
  final bool restoring;
  final int revealToken;
  final Duration fallbackPosition;
  final Duration fallbackDuration;

  _buildGestureDetector({
    Key? key,
    this.playerTitle = "",
    this.onSwitchVideo,
    this.onEnterPip,
    required this.player,
    required this.viewSize,
    required this.texturePos,
    required this.showNextEpisodeBtn,
    required this.showSubtitleDrawerBtn,
    required this.showAudioDrawerBtn,
    required this.showPlaylistDrawerBtn,
    required this.changeSubtitleDrawerState,
    required this.changeAudioDrawerState,
    required this.changePlaylistDrawerState,
    this.suspended = false,
    this.restoring = false,
    this.revealToken = 0,
    this.fallbackPosition = Duration.zero,
    this.fallbackDuration = Duration.zero,
  }) : super(key: key);

  @override
  _buildGestureDetectorState createState() => _buildGestureDetectorState();
}

class _buildGestureDetectorState extends State<_buildGestureDetector> {
  FijkPlayer get player => widget.player;

  PlaybackGestures get _gestureConfig => Get.isRegistered<PreferencesStorage>()
      ? PlaybackGestures.decode(
          Get.find<PreferencesStorage>().playbackGestures.val)
      : const PlaybackGestures();
  PlaybackGestures _activeConfig = const PlaybackGestures();
  PlaybackGestureAction _verticalAction = PlaybackGestureAction.none;
  Offset? _verticalDown;
  double _verticalDistance = 0, _verticalInitial = 0;
  bool _pointerCancelled = false;
  bool _verticalActive = false, _switchingVideo = false, _writingLevel = false;
  int _verticalGeneration = 0;
  double? _pendingLevel;
  PlaybackGestureAction _pendingAction = PlaybackGestureAction.none;
  String _gestureHint = '';
  Timer? _gestureHintTimer;
  Function? _stopGestureListener;

  void _hint(String message) {
    if (!mounted) return;
    _gestureHintTimer?.cancel();
    setState(() => _gestureHint = message);
    _gestureHintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _gestureHint = '');
    });
  }

  Future<void> _writeLevel(double value) async {
    _pendingLevel = value;
    _pendingAction = _verticalAction;
    if (_writingLevel) return;
    _writingLevel = true;
    try {
      while (mounted && _pendingLevel != null) {
        final level = _pendingLevel!;
        final action = _pendingAction;
        _pendingLevel = null;
        if (action == PlaybackGestureAction.volume) {
          await FijkVolume.setVol(level);
        } else {
          await FijkPlugin.setScreenBrightness(level);
        }
      }
    } catch (_) {
      _pendingLevel = null;
      _hint('暂时无法调整，请重试');
    } finally {
      _writingLevel = false;
    }
  }

  Duration _duration = Duration();
  Duration _currentPos = Duration();
  Duration _bufferPos = Duration();

  // 滑动后值
  Duration _dargPos = Duration();

  bool _isTouch = false;

  bool _playing = false;
  bool _prepared = false;
  String? _exception;

  double? updatePrevDx;
  double? updatePrevDy;
  int? updatePosX;

  bool? isDargVerLeft;

  double? updateDargVarVal;

  bool varTouchInitSuc = false;

  bool _buffering = false;

  double _seekPos = -1.0;

  StreamSubscription? _currentPosSubs;
  StreamSubscription? _bufferPosSubs;
  StreamSubscription? _bufferingSubs;

  Timer? _hideTimer;
  Timer? _playbackStateTimer;
  bool _hideStuff = true;

  bool _hideSpeedStu = true;
  double _speed = speed;

  bool _isHorizontalMove = false;
  bool _playPending = false;

  bool get _controlsLocked => widget.suspended || widget.restoring;

  Duration get _effectiveDuration =>
      widget.suspended && widget.fallbackDuration > Duration.zero
          ? widget.fallbackDuration
          : _duration;

  Duration get _effectivePos =>
      widget.suspended && widget.fallbackPosition > Duration.zero
          ? widget.fallbackPosition
          : _currentPos;

  Map<String, double> speedList = {
    "2.0": 2.0,
    "1.8": 1.8,
    "1.5": 1.5,
    "1.2": 1.2,
    "1.0": 1.0,
  };

  // 初始化构造函数
  _buildGestureDetectorState();

  void initEvent() {
    _duration = player.value.duration;
    _currentPos = player.currentPos;
    _bufferPos = player.bufferPos;
    _prepared = player.value.prepared;
    _playing = player.value.state == FijkState.started;
    _exception = player.value.exception.message;
    _buffering = player.isBuffering;

    // 设置初始化的值，全屏与半屏切换后，重设
    setState(() {
      _speed = player.value.speed;
      // 每次重绘的时候，判断是否已经开始播放
      _hideStuff = (!_playing || _controlsLocked) ? false : true;
    });
    // 延时隐藏
    if (_playing && !_controlsLocked) _startHideTimer();
  }

  @override
  void didUpdateWidget(covariant _buildGestureDetector oldWidget) {
    super.didUpdateWidget(oldWidget);
    final revealChanged = widget.revealToken != oldWidget.revealToken;
    final enteredSuspended = widget.suspended && !oldWidget.suspended;
    final enteredRestoring = widget.restoring && !oldWidget.restoring;
    if (revealChanged || enteredSuspended || enteredRestoring) {
      _hideTimer?.cancel();
      if (_hideStuff || !_hideSpeedStu) {
        setState(() {
          _hideStuff = false;
          _hideSpeedStu = true;
        });
      }
      if (_playing && !_controlsLocked) _startHideTimer();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _playbackStateTimer?.cancel();

    player.removeListener(_playerValueChanged);
    _currentPosSubs?.cancel();
    _bufferPosSubs?.cancel();
    _bufferingSubs?.cancel();
    _verticalGeneration++;
    _verticalActive = false;
    _pendingLevel = null;
    _gestureHintTimer?.cancel();
    _stopGestureListener?.call();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();

    initEvent();
    if (Get.isRegistered<PreferencesStorage>()) {
      _stopGestureListener =
          Get.find<PreferencesStorage>().listenPlaybackGestures((_) {
        if (mounted) {
          _cancelVerticalDrag();
          setState(() {});
        }
      });
    }

    player.addListener(_playerValueChanged);

    _currentPosSubs = player.onCurrentPosUpdate.listen((v) {
      if (!mounted) return;
      setState(() {
        _currentPos = v;
      });
    });

    _bufferPosSubs = player.onBufferPosUpdate.listen((v) {
      if (!mounted) return;
      setState(() {
        _bufferPos = v;
      });
    });

    final audioHandler = PlayerNotificationService.to.audioHandler;
    _bufferingSubs = player.onBufferStateUpdate.listen((v) {
      if (!mounted) return;
      if (_prepared) {
        _playbackStateTimer?.cancel();
        _playbackStateTimer = Timer(const Duration(seconds: 1), () {
          if (mounted) audioHandler.updatePlaybackState(player);
        });
      }

      setState(() {
        _buffering = v;
      });
    });
  }

  void _playerValueChanged() async {
    if (!mounted) return;
    FijkValue value = player.value;
    if (value.duration != _duration) {
      setState(() {
        _duration = value.duration;
      });
    }
    print('++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++');
    print('++++++++ 是否开始播放 => ${value.state == FijkState.started} ++++++++');
    print('+++++++++++++++++++ 播放器状态 => ${value.state} ++++++++++++++++++++');
    print('++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++');
    // 新状态
    bool playing = value.state == FijkState.started;
    bool prepared = value.prepared;
    String? exception = value.exception.message;
    // 状态不一致，修改
    if (playing != _playing ||
        prepared != _prepared ||
        exception != _exception) {
      final wasPlaying = _playing;
      setState(() {
        _playing = playing;
        _prepared = prepared;
        _exception = exception;
        if (wasPlaying && !playing) {
          _hideTimer?.cancel();
          _hideStuff = false;
          _hideSpeedStu = true;
        }
      });
      if (!wasPlaying && playing && !_controlsLocked) {
        _startHideTimer();
      }
    }
  }

  /// 长按屏幕快进
  ///
  /// [detills] 事件
  _onLongPressStart(LongPressStartDetails detills) {
    if (_controlsLocked) return;
    double clientW = widget.viewSize.width;
    double curTouchPosX = detills.globalPosition.dx;
    final isLeft = (curTouchPosX > (clientW / 2)) ? false : true; // 是否左边
    player.setSpeed(_speed * 3.0);
    setState(() {
      _hideTimer?.cancel();
      _hideStuff = false;
      _hideSpeedStu = true;
    });
  }

  _onLongPressEnd(LongPressEndDetails detills) {
    if (_controlsLocked) return;
    player.setSpeed(_speed);
    setState(() {
      _hideStuff = true;
      _hideSpeedStu = true;
    });
  }

  _onHorizontalDragStart(detills) {
    if (_controlsLocked) return;
    setState(() {
      updatePrevDx = detills.globalPosition.dx;
      updatePosX = _currentPos.inMilliseconds;
    });
  }

  _onHorizontalDragUpdate(detills) {
    if (_controlsLocked || updatePrevDx == null || updatePosX == null) return;
    double curDragDx = detills.globalPosition.dx;
    // 确定当前是前进或者后退
    int cdx = curDragDx.toInt();
    int pdx = updatePrevDx!.toInt();
    bool isBefore = cdx > pdx;

    // 计算手指滑动的比例
    int newInterval = pdx - cdx;
    double playerW = MediaQuery.of(context).size.width;
    int curIntervalAbs = newInterval.abs();
    double movePropCheck = (curIntervalAbs / playerW) * 100 * 0.3;

    // 计算进度条的比例
    double durProgCheck = _duration.inMilliseconds.toDouble() / 100;
    int checkTransfrom = (movePropCheck * durProgCheck).toInt();
    int dragRange =
        isBefore ? updatePosX! + checkTransfrom : updatePosX! - checkTransfrom;

    // 是否溢出 最大
    int lastSecond = _duration.inMilliseconds;
    if (dragRange >= _duration.inMilliseconds) {
      dragRange = lastSecond;
    }
    // 是否溢出 最小
    if (dragRange <= 0) {
      dragRange = 0;
    }
    //
    this.setState(() {
      _isHorizontalMove = true;
      _hideStuff = false;
      _isTouch = true;
      // 更新下上一次存的滑动位置
      updatePrevDx = curDragDx;
      // 更新时间
      updatePosX = dragRange.toInt();
      _dargPos = Duration(milliseconds: updatePosX!.toInt());
    });
  }

  _onHorizontalDragEnd(detills) {
    if (_controlsLocked || !_isHorizontalMove) return;
    if (_duration.inMilliseconds != 0) player.seekTo(_dargPos.inMilliseconds);
    this.setState(() {
      _isHorizontalMove = false;
      _isTouch = false;
      _hideStuff = true;
      _currentPos = _dargPos;
    });
  }

  void _onVerticalDragStart(DragStartDetails details) async {
    _activeConfig = _gestureConfig;
    final start = _verticalDown ?? details.localPosition;
    _verticalAction = _activeConfig.actionAt(
        start.dx, context.size?.width ?? widget.viewSize.width);
    _verticalDistance = details.localPosition.dy - start.dy;
    updatePrevDy = start.dy;
    _verticalActive = _verticalAction != PlaybackGestureAction.none;
    varTouchInitSuc = false;
    final generation = ++_verticalGeneration;
    if (!_verticalActive) return;
    _hideTimer?.cancel();
    if (_verticalAction == PlaybackGestureAction.playlist) {
      _hint('上下滑动，松手切换视频');
      return;
    }
    try {
      final initial = _verticalAction == PlaybackGestureAction.volume
          ? await FijkVolume.getVol()
          : await FijkPlugin.screenBrightness();
      if (!mounted || !_verticalActive || generation != _verticalGeneration)
        return;
      _verticalInitial = initial.clamp(0, 1);
      isDargVerLeft = _verticalAction == PlaybackGestureAction.brightness;
      varTouchInitSuc = true;
      _updateVerticalLevel();
    } catch (_) {
      if (generation == _verticalGeneration) {
        _cancelVerticalDrag();
        _hint('暂时无法调整，请重试');
      }
    }
  }

  void _updateVerticalLevel() {
    final level = _activeConfig.level(_verticalInitial, _verticalDistance,
        context.size?.height ?? widget.viewSize.height);
    setState(() => updateDargVarVal = level);
    unawaited(_writeLevel(level));
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_verticalActive) return;
    _verticalDistance = details.localPosition.dy - updatePrevDy!;
    if (_verticalAction == PlaybackGestureAction.playlist) {
      final direction = _activeConfig.switchDirection(
          _verticalDistance, context.size?.height ?? widget.viewSize.height);
      _hint(direction == 0
          ? '继续滑动以切换视频'
          : direction > 0
              ? '松手播放下一集'
              : '松手播放上一集');
    } else if (varTouchInitSuc) {
      _updateVerticalLevel();
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) async {
    final direction = !_pointerCancelled &&
            _verticalActive &&
            _verticalAction == PlaybackGestureAction.playlist
        ? _activeConfig.switchDirection(
            _verticalDistance, context.size?.height ?? widget.viewSize.height)
        : 0;
    _cancelVerticalDrag();
    if (direction == 0 || _switchingVideo) return;
    if (widget.onSwitchVideo == null) {
      _hint('当前没有可切换的视频');
      return;
    }
    _switchingVideo = true;
    try {
      final switched = await widget.onSwitchVideo!(direction);
      if (!switched) _hint('已到列表首尾，或正在切换');
    } catch (_) {
      _hint('视频切换失败，请重试');
    } finally {
      _switchingVideo = false;
    }
  }

  void _cancelVerticalDrag() {
    _verticalGeneration++;
    _verticalActive = false;
    _verticalDown = null;
    if (mounted) setState(() => varTouchInitSuc = false);
    _startHideTimer();
  }

  void _playOrPause() {
    if (widget.restoring || _playPending) return;
    if (_playing == true) {
      unawaited(player.pause().catchError((_) {}));
    } else {
      _playPending = true;
      unawaited(player.start().catchError((_) {
        if (mounted) _hint('无法恢复播放，请重试');
      }).whenComplete(() {
        _playPending = false;
      }));
    }
  }

  void _cancelAndRestartTimer() {
    final willShow = _hideStuff;
    _hideTimer?.cancel();
    if (willShow && _playing && !_controlsLocked) {
      _startHideTimer();
    }

    setState(() {
      _hideStuff = !_hideStuff;
      if (_hideStuff == true) {
        _hideSpeedStu = true;
      }
    });
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    if (!_playing || _controlsLocked) return;
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_playing || _controlsLocked) return;
      setState(() {
        _hideStuff = true;
        _hideSpeedStu = true;
      });
    });
  }

  Widget _buildPlayStateBtn(IconData iconData, Function cb) => SizedBox.square(
      dimension: 48,
      child: IconButton(
          iconSize: 30,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          color: Colors.white,
          onPressed: () => cb(),
          icon: Icon(iconData)));

  Widget _labelButton(String label, VoidCallback onTap, {double width = 56}) =>
      TextButton(
          style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              minimumSize: Size(width, 48),
              padding: const EdgeInsets.symmetric(horizontal: 8)),
          onPressed: onTap,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis));

  Widget _buildBottomBar(BuildContext context) {
    final displayDuration = _effectiveDuration;
    final displayPos = _effectivePos;
    final duration = max(0.0, displayDuration.inMilliseconds.toDouble());
    final currentValue = (_seekPos >= 0
            ? _seekPos
            : _isHorizontalMove
                ? _dargPos.inMilliseconds.toDouble()
                : displayPos.inMilliseconds.toDouble())
        .clamp(0.0, duration);
    final cacheValue = _controlsLocked
        ? 0.0
        : _bufferPos.inMilliseconds.toDouble().clamp(0.0, duration);
    return LayoutBuilder(builder: (context, constraints) {
      if (_hideStuff) {
        return SizedBox(
            height: 2,
            child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                    height: 2,
                    color: Get.theme.primaryColor,
                    width: !player.value.fullScreen && duration > 0
                        ? constraints.maxWidth *
                            (currentValue / duration).clamp(0.0, 1.0)
                        : 0)));
      }
      final extras = <Widget>[
        if (!_controlsLocked &&
            player.value.fullScreen &&
            widget.showSubtitleDrawerBtn)
          _labelButton('fijkplayer_subtitle'.tr,
              () => widget.changeSubtitleDrawerState(true)),
        if (!_controlsLocked &&
            player.value.fullScreen &&
            widget.showAudioDrawerBtn)
          _labelButton('fijkplayer_audio_track'.tr,
              () => widget.changeAudioDrawerState(true)),
        if (!_controlsLocked &&
            player.value.fullScreen &&
            widget.showNextEpisodeBtn)
          _labelButton('fijkplayer_next'.tr, () async {
            if (await widget.onSwitchVideo?.call(1) != true)
              _hint('已到列表末尾，或正在切换');
          }),
        if (!_controlsLocked && player.value.fullScreen)
          _labelButton(
              '$_speed X', () => setState(() => _hideSpeedStu = !_hideSpeedStu),
              width: 64),
      ];
      return SafeArea(
          top: false,
          child: DecoratedBox(
              decoration: const BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black54])),
              child: VideoPanelControls(
                  play: _buildPlayStateBtn(
                      _playing
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill,
                      _playOrPause),
                  fullscreen: _buildPlayStateBtn(
                      player.value.fullScreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen, () {
                    if (player.value.fullScreen) {
                      player.exitFullScreen();
                    } else {
                      player.enterFullScreen();
                      widget.changeSubtitleDrawerState(false);
                      widget.changeAudioDrawerState(false);
                      widget.changePlaylistDrawerState(false);
                    }
                  }),
                  current: FijkHelper.formatDuration(displayPos),
                  total: FijkHelper.formatDuration(displayDuration),
                  extras: extras,
                  slider: IgnorePointer(
                      ignoring: _controlsLocked,
                      child: NewFijkSlider(
                          value: currentValue,
                          cacheValue: cacheValue,
                          max: duration,
                          colors: NewFijkSliderColors(
                              cursorColor: Get.theme.primaryColor,
                              playedColor: Get.theme.primaryColor),
                          onChanged: (value) {
                            if (_controlsLocked) return;
                            _startHideTimer();
                            setState(() => _seekPos = value);
                          },
                          onChangeCancel: () => setState(() => _seekPos = -1),
                          onChangeEnd: (value) {
                            if (_controlsLocked || duration <= 0) return;
                            player.seekTo(value.toInt());
                            setState(() {
                              _currentPos =
                                  Duration(milliseconds: value.toInt());
                              _seekPos = -1;
                            });
                          })))));
    });
  }

  // 返回按钮
  Widget _buildTopBackBtn() {
    return IconButton(
      icon: Icon(CupertinoIcons.chevron_back),
      iconSize: 28,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      padding: EdgeInsets.only(
        left: 10.0,
        right: 10.0,
      ),
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      color: Colors.white,
      onPressed: () => player.exitFullScreen(),
    );
  }

  // 播放器顶部 返回 + 标题
  Widget _buildTopBar() {
    return AnimatedOpacity(
      opacity: _hideStuff ? 0.0 : 0.8,
      duration: Duration(milliseconds: 400),
      child: SafeArea(
          bottom: false,
          child: Container(
            height: barHeight,
            alignment: Alignment.bottomLeft,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomLeft,
                colors: [
                  Color.fromRGBO(0, 0, 0, 0.5),
                  Color.fromRGBO(0, 0, 0, 0),
                ],
              ),
            ),
            child: Container(
              height: barHeight,
              child: Row(
                children: <Widget>[
                  _buildTopBackBtn(),
                  Expanded(
                    child: Container(
                      child: Text(
                        widget.playerTitle,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        textAlign: TextAlign.left,
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                  if (widget.onEnterPip != null)
                    IconButton(
                      tooltip: '小窗播放',
                      iconSize: 28,
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      color: Colors.white,
                      icon: const Icon(Icons.picture_in_picture_alt_rounded),
                      onPressed: () {
                        final render = context.findRenderObject();
                        widget.onEnterPip!(render is RenderBox && render.hasSize
                            ? render.localToGlobal(Offset.zero) & render.size
                            : null);
                      },
                    ),
                ],
              ),
            ),
          )),
    );
  }

  // 居中播放按钮
  Widget _buildCenterPlayBtn() {
    final showButton = !widget.restoring &&
        (widget.suspended ||
            (_prepared && !_buffering) ||
            player.state == FijkState.initialized);
    return Container(
      color: Colors.transparent,
      height: double.infinity,
      width: double.infinity,
      child: Center(
        child: showButton
            ? AnimatedOpacity(
                opacity: _hideStuff ? 0.0 : 0.7,
                duration: Duration(milliseconds: 400),
                child: GestureDetector(
                  child: Container(
                    height: 72.0,
                    width: 72.0,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.grey[800]?.withOpacity(0.6),
                      borderRadius: BorderRadius.circular(30.0),
                    ),
                    child: Icon(
                      _playing
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill,
                      color: Colors.white,
                      size: 40.0,
                    ),
                  ),
                  onTap: _playOrPause,
                ),
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: barHeight * (player.value.fullScreen ? 0.6 : 0.5),
                    height: barHeight * (player.value.fullScreen ? 0.6 : 0.5),
                    child: CircularProgressIndicator(
                      strokeWidth: 3.0,
                      valueColor:
                          AlwaysStoppedAnimation(Colors.white.withOpacity(0.7)),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  // build 滑动进度时间显示
  Widget _buildDargProgressTime() {
    return _isTouch
        ? Container(
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.all(
                Radius.circular(5),
              ),
              color: Color.fromRGBO(0, 0, 0, 0.8),
            ),
            child: Padding(
              padding: EdgeInsets.only(left: 10, right: 10),
              child: Text(
                '${FijkHelper.formatDuration(_dargPos)} / ${FijkHelper.formatDuration(_duration)}',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                ),
              ),
            ),
          )
        : Container();
  }

  // build 显示垂直亮度，音量
  Widget _buildDargVolumeAndBrightness() {
    // 不显示
    if (!varTouchInitSuc) return Container();

    IconData iconData;
    // 判断当前值范围，显示的图标
    if (updateDargVarVal! <= 0) {
      iconData = !isDargVerLeft!
          ? CupertinoIcons.volume_mute
          : CupertinoIcons.brightness_solid;
    } else if (updateDargVarVal! < 0.5) {
      iconData = !isDargVerLeft!
          ? CupertinoIcons.volume_down
          : CupertinoIcons.brightness_solid;
    } else {
      iconData = !isDargVerLeft!
          ? CupertinoIcons.volume_up
          : CupertinoIcons.brightness_solid;
    }
    // 显示，亮度 || 音量
    return Card(
      color: Color.fromRGBO(0, 0, 0, 0.8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(iconData, color: Colors.white),
            Container(
              width: 100,
              height: 3,
              margin: EdgeInsets.only(left: 8),
              child: LinearProgressIndicator(
                value: updateDargVarVal,
                backgroundColor: Colors.white54,
                valueColor: AlwaysStoppedAnimation(Get.theme.primaryColor),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // build 倍数列表
  List<Widget> _buildSpeedListWidget() {
    List<Widget> columnChild = [];
    speedList.forEach((String mapKey, double speedVals) {
      columnChild.add(
        Ink(
          child: InkWell(
            onTap: () {
              if (_speed == speedVals) return null;
              setState(() {
                _speed = speed = speedVals;
                _hideSpeedStu = true;
                player.setSpeed(speedVals);
              });
            },
            child: Container(
              alignment: Alignment.center,
              constraints: const BoxConstraints(minWidth: 88, minHeight: 48),
              child: Text(
                mapKey + " X",
                style: TextStyle(
                  color: _speed == speedVals
                      ? Get.theme.primaryColor
                      : Colors.white,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ),
      );
      columnChild.add(
        Padding(
          padding: EdgeInsets.only(top: 5, bottom: 5),
          child: Container(
            width: 50,
            height: 1,
            color: Colors.white54,
          ),
        ),
      );
    });
    columnChild.removeAt(columnChild.length - 1);
    return columnChild;
  }

  // 播放器控制器 ui
  Widget _buildGestureBody() {
    return Listener(
        onPointerDown: (_) => _pointerCancelled = false,
        onPointerCancel: (_) {
          _pointerCancelled = true;
          _cancelVerticalDrag();
        },
        child: GestureDetector(
          onTap: _cancelAndRestartTimer,
          onDoubleTap: () {
            if (!player.value.fullScreen) {
              player.enterFullScreen();
            } else {
              _playOrPause();
            }
          },
          onLongPressStart: _onLongPressStart,
          onLongPressEnd: _onLongPressEnd,
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart:
              _gestureConfig.enabled && _gestureConfig.horizontalSeek
                  ? _onHorizontalDragStart
                  : null,
          onHorizontalDragUpdate:
              _gestureConfig.enabled && _gestureConfig.horizontalSeek
                  ? _onHorizontalDragUpdate
                  : null,
          onHorizontalDragEnd:
              _gestureConfig.enabled && _gestureConfig.horizontalSeek
                  ? _onHorizontalDragEnd
                  : null,
          onHorizontalDragCancel:
              !_gestureConfig.enabled || !_gestureConfig.horizontalSeek
                  ? null
                  : () {
                      if (mounted)
                        setState(() {
                          _isHorizontalMove = false;
                          _isTouch = false;
                        });
                    },
          onVerticalDragDown: _gestureConfig.enabled
              ? (d) => _verticalDown = d.localPosition
              : null,
          onVerticalDragStart:
              _gestureConfig.enabled ? _onVerticalDragStart : null,
          onVerticalDragUpdate:
              _gestureConfig.enabled ? _onVerticalDragUpdate : null,
          onVerticalDragEnd: _gestureConfig.enabled ? _onVerticalDragEnd : null,
          onVerticalDragCancel:
              _gestureConfig.enabled ? _cancelVerticalDrag : null,
          child: AbsorbPointer(
            absorbing: _hideStuff,
            child: Column(
              children: <Widget>[
                // 播放器顶部控制器
                widget.player.value.fullScreen ? _buildTopBar() : SizedBox(),
                // 中间按钮
                Expanded(
                  child: Stack(
                    children: <Widget>[
                      // 顶部显示
                      Positioned(
                        top: widget.player.value.fullScreen ? 20 : 0,
                        left: 0,
                        right: 0,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // 显示左右滑动快进时间的块
                            _buildDargProgressTime(),
                            // 显示上下滑动音量亮度
                            _buildDargVolumeAndBrightness(),
                            if (_gestureHint.isNotEmpty)
                              Flexible(
                                  child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                    color: Colors.black54,
                                    borderRadius: BorderRadius.circular(14)),
                                child: Text(_gestureHint,
                                    style: const TextStyle(
                                        color: Colors.white, fontSize: 13)),
                              ))
                          ],
                        ),
                      ),
                      // 中间按钮
                      Align(
                        alignment: Alignment.center,
                        child: _buildCenterPlayBtn(),
                      ),
                      // 倍数选择
                      Positioned(
                        right: 35,
                        top: 0,
                        bottom: 0,
                        child: !_hideSpeedStu
                            ? Container(
                                child: Padding(
                                  padding: EdgeInsets.all(10),
                                  child: ConstrainedBox(
                                      constraints:
                                          const BoxConstraints(minWidth: 88),
                                      child: SingleChildScrollView(
                                          child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children:
                                                  _buildSpeedListWidget()))),
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black45,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              )
                            : Container(),
                      ),
                    ],
                  ),
                ),
                // 播放器底部控制器
                _buildBottomBar(context),
              ],
            ),
          ),
        ));
  }

  @override
  Widget build(BuildContext context) {
    return _buildGestureBody();
  }
}

/// Uses the actual panel width, including a player's split-view constraints.
/// Extra actions scroll horizontally on compact screens instead of overflowing.
class VideoPanelControls extends StatelessWidget {
  const VideoPanelControls(
      {super.key,
      required this.play,
      required this.fullscreen,
      required this.slider,
      required this.current,
      required this.total,
      this.extras = const []});
  final Widget play, fullscreen, slider;
  final String current, total;
  final List<Widget> extras;
  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        const timeStyle = TextStyle(fontSize: 14, color: Colors.white);
        final scaler = MediaQuery.textScalerOf(context);
        double timeWidth(String label) {
          final painter = TextPainter(
              text: TextSpan(
                  text: label,
                  style: DefaultTextStyle.of(context).style.merge(timeStyle)),
              textDirection: Directionality.of(context),
              textScaler: scaler,
              maxLines: 1)
            ..layout();
          final width = min(96.0, painter.width);
          painter.dispose();
          return width;
        }

        final labelsWidth = timeWidth(current) + timeWidth(total);
        // The slider itself reserves 12 points on either side of its track.
        const minimumSliderWidth = 144.0;
        final remaining =
            constraints.maxWidth - 96 - labelsWidth - extras.length * 96;
        final compact = remaining < minimumSliderWidth ||
            (extras.isNotEmpty &&
                (constraints.maxWidth < 720 || scaler.scale(14) > 20));
        Widget time(String label) => ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 96),
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: timeStyle));
        final progress = Row(
            children: [time(current), Expanded(child: slider), time(total)]);
        if (compact) {
          return Column(mainAxisSize: MainAxisSize.min, children: [
            if (constraints.maxWidth - 16 - labelsWidth < minimumSliderWidth)
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    slider,
                    Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [time(current), time(total)])
                  ]))
            else
              SizedBox(
                  height: 48,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: progress)),
            SizedBox(
                height: 64,
                child: Row(children: [
                  play,
                  Expanded(
                      child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: extras))),
                  fullscreen
                ])),
          ]);
        }
        return SizedBox(
            height: 64,
            child: Row(children: [
              play,
              Expanded(child: progress),
              ...extras,
              fullscreen
            ]));
      });
}
