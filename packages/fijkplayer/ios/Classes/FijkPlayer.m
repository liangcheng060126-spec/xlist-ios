// MIT License
//
// Copyright (c) [2019] [Befovy]
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#import "FijkPlayer.h"
#import "FijkHostOption.h"
#import "FijkPlugin.h"
#import "FijkQueuingEventSink.h"

#import <Flutter/Flutter.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <IJKMediaPlayer/IJKMediaPlayer.h>
#import <os/lock.h>
#import <QuartzCore/QuartzCore.h>
#import <stdatomic.h>

@interface FijkPlugin ()

- (void)onPlayingChange:(int)delta;
- (void)onPlayableChange:(int)delta;
- (void)setScreenOn:(BOOL)on;

@end

static atomic_int atomicId = 0;

@interface FijkPipSubscription ()
@property(nonatomic, weak) FijkPlayer *owner;
@property(atomic, readwrite) double lastSourceFrame;
@property(nonatomic, strong, readonly) dispatch_queue_t queue;
- (instancetype)initWithConsumer:(id<FijkPipFrameConsumer>)consumer;
@property(nonatomic, weak) id<FijkPipFrameConsumer> consumer;
@property(nonatomic, readwrite) BOOL playing;
@property(nonatomic, readwrite) BOOL buffering;
@property(nonatomic, readwrite) BOOL finished;
@property(nonatomic, readwrite) BOOL failed;
@property(nonatomic, readwrite) NSInteger videoWidth;
@property(nonatomic, readwrite) NSInteger videoHeight;
@property(nonatomic, readwrite) NSInteger rotation;
@property(nonatomic, readwrite) double speed;
@end

@interface FijkPlayer ()
- (void)setTextureSuppressed:(BOOL)suppress forToken:(FijkPipSubscription *)token;
- (void)refreshSubscription;
- (void)cancelPip:(FijkPipSubscription *)token;
- (void)requestFrame:(FijkPipSubscription *)token;
- (void)seekToMs:(int64_t)position completion:(void (^)(void))completion;
- (void)finishSeek;
- (BOOL)isSeeking;
- (IJKFFMediaPlayer *)pipPlayer;
@end

@implementation FijkPipSubscription {
    atomic_int_fast64_t _sourceFrameCount;
}
- (int64_t)sourceFrameCount {
    return atomic_load_explicit(&_sourceFrameCount, memory_order_relaxed);
}
- (void)recordSourceFrame {
    self.lastSourceFrame = CACurrentMediaTime();
    atomic_fetch_add_explicit(&_sourceFrameCount, 1, memory_order_relaxed);
}
- (instancetype)initWithConsumer:(id<FijkPipFrameConsumer>)consumer {
    self = [super init];
    if (self) {
        atomic_init(&_sourceFrameCount, 0);
        _queue = consumer.deliveryQueue;
        _consumer = consumer;
    }
    return self;
}
- (void)suppressTexture:(BOOL)suppress { [self.owner setTextureSuppressed:suppress forToken:self]; }
- (BOOL)valid { return self.owner != nil; }
- (BOOL)seeking { return [self.owner isSeeking]; }
- (int64_t)durationMs { return [[self.owner pipPlayer] getDuration]; }
- (int64_t)positionMs { return [[self.owner pipPlayer] getCurrentPosition]; }
- (void)start { [[self.owner pipPlayer] start]; }
- (void)pause { [[self.owner pipPlayer] pause]; }
- (void)seekToMs:(int64_t)position completion:(void (^)(void))completion {
    FijkPlayer *owner = self.owner;
    if (owner) [owner seekToMs:position completion:completion];
    else completion();
}
- (void)requestCurrentFrame { [self.owner requestFrame:self]; }
- (void)cancel { [self.owner cancelPip:self]; }
@end

// Each slot owns one reference. Flutter takes its frame by exchange.
// Snapshot readers retain under the same lock that guards replacement.
static void clearBuffer(_Atomic(CVPixelBufferRef) *slot) {
    CVPixelBufferRef old = atomic_exchange(slot, NULL);
    if (old) CVPixelBufferRelease(old);
}

// Publish only into the source that produced this frame. A concurrent reset
// either clears the published reference or prevents the exchange.
static inline void publishFrame(_Atomic(CVPixelBufferRef) *slot, CVPixelBufferRef frame,
                                atomic_uint *sourceEpoch, unsigned epoch) {
    CVPixelBufferRef old = atomic_load(slot);
    CVPixelBufferRetain(frame);
    do {
        if (atomic_load(sourceEpoch) != epoch) {
            CVPixelBufferRelease(frame);
            return;
        }
    } while (!atomic_compare_exchange_weak(slot, &old, frame));
    if (old) CVPixelBufferRelease(old);
    if (atomic_load(sourceEpoch) != epoch && atomic_compare_exchange_strong(slot, &frame, NULL)) {
        CVPixelBufferRelease(frame);
    }
}

@implementation FijkPlayer {
    IJKFFMediaPlayer *_ijkMediaPlayer;

    FijkQueuingEventSink *_eventSink;
    FlutterMethodChannel *_methodChannel;
    FlutterEventChannel *_eventChannel;

    id<FlutterPluginRegistrar> _registrar;
    id<FlutterTextureRegistry> _textureRegistry;

    _Atomic(CVPixelBufferRef) _latestPixelBuffer;
    _Atomic(CVPixelBufferRef) _lastBuffer;
    atomic_bool _pipEnabled, _textureSuppressed;
    atomic_uint _sourceEpoch; // Odd while accepting frames, even during reset.
    os_unfair_lock _pipLock;
    FijkPipSubscription *_subscription;
    CVPixelBufferRef _pendingFrame;
    BOOL _scheduled, _pendingSnapshot;
    uint64_t _lastBufferSerial;
    uint64_t _offeredFrameSerial;
    BOOL _shutDown;
    BOOL _buffering, _decodeFailed;
    double _speed;
    atomic_uint _seekGeneration; // Odd while seeking. Only the main thread advances it.
    os_unfair_lock _snapshotLock;
    void (^_seekCompletion)(void);

    int _width;
    int _height;
    int _rotate;

    FijkHostOption *_hostOption;
    int _state;
    int _pid;
    _Atomic(int64_t) _vid;
}

static const int idle = 0;
static const int initialized = 1;
static const int asyncPreparing = 2;
static const int __attribute__((unused)) prepared = 3;
static const int __attribute__((unused)) started = 4;
static const int paused = 5;
static const int completed = 6;
static const int stopped = 7;
static const int __attribute__((unused)) error = 8;
static const int end = 9;

static int renderType = 0;

// static int debugLeak = 0;

- (instancetype)initJustTexture {
    self = [super init];
    if (self) {
        int pid = atomic_fetch_add(&atomicId, 1);
        _playerId = @(pid);
        _pid = pid;
        _vid = -1;
    }
    return self;
}

- (instancetype)initWithRegistrar:(id<FlutterPluginRegistrar>)registrar {
    self = [super init];
    if (self) {
        _registrar = registrar;
        int pid = atomic_fetch_add(&atomicId, 1);
        _playerId = @(pid);
        _pid = pid;
        _eventSink = [[FijkQueuingEventSink alloc] init];
        _speed = 1;
        _vid = -1;
        _rotate = -1;
        _state = 0;

        [IJKFFMoviePlayerController setLogLevel:k_IJK_LOG_ERROR];
        _hostOption = [[FijkHostOption alloc] init];
        if (renderType == 0) {
            _ijkMediaPlayer = [[IJKFFMediaPlayer alloc] init];
            [_ijkMediaPlayer setOptionValue:@"fcc-bgra"
                                     forKey:@"overlay-format"
                                 ofCategory:kIJKFFOptionCategoryPlayer];
        } else {
            // _ijkMediaPlayer = [[IJKFFMediaPlayer alloc] initWithFbo];
        }
        // if (debugLeak) {
        //    [_ijkMediaPlayer setLoop:0];
        //    [_ijkMediaPlayer setSpeed:4.0];
        //}

        [_ijkMediaPlayer setOptionIntValue:0
                                    forKey:@"start-on-prepared"
                                ofCategory:kIJKFFOptionCategoryPlayer];
        [_ijkMediaPlayer setOptionIntValue:1
                                    forKey:@"enable-position-notify"
                                ofCategory:kIJKFFOptionCategoryPlayer];
        [_ijkMediaPlayer setOptionIntValue:1
                                    forKey:@"videotoolbox"
                                ofCategory:kIJKFFOptionCategoryPlayer];

        [_ijkMediaPlayer addIJKMPEventHandler:self];

        _methodChannel = [FlutterMethodChannel
            methodChannelWithName:[@"befovy.com/fijkplayer/"
                                      stringByAppendingString:[_playerId
                                                                  stringValue]]
                  binaryMessenger:[registrar messenger]];

        __weak typeof(self) weakSelf = self;
        [_methodChannel setMethodCallHandler:^(FlutterMethodCall *call,
                                               FlutterResult result) {
          [weakSelf handleMethodCall:call result:result];
        }];

        _eventChannel = [FlutterEventChannel
            eventChannelWithName:[@"befovy.com/fijkplayer/event/"
                                     stringByAppendingString:[_playerId
                                                                 stringValue]]
                 binaryMessenger:[registrar messenger]];

        [_eventChannel setStreamHandler:self];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(applicationDidBecomeActive:)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
    }

    return self;
}

- (void)setup {
    _ijkMediaPlayer.cacheSnapshot = ([_hostOption getIntValue:FIJK_HOST_OPTION_ENABLE_SNAPSHOT defalt:@(0)] > 0);
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf applicationDidBecomeActive:notification];
        });
        return;
    }
    if (_shutDown || !_ijkMediaPlayer || _decodeFailed || (_state != paused && _state != prepared) ||
        !_textureRegistry || atomic_load(&_vid) < 0 || !(atomic_load(&_sourceEpoch) & 1) ||
        atomic_load(&_pipEnabled) || atomic_load(&_textureSuppressed) || [self isSeeking]) return;
    [self republishTexture];
}

- (void)shutdown {
    if (_shutDown) return;
    _shutDown = YES;
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:UIApplicationDidBecomeActiveNotification
                                                  object:nil];
    [self clearSource];
    [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED
              andArg1:end
              andArg2:_state
             andExtra:nil];
    if (_ijkMediaPlayer) {
        [_ijkMediaPlayer shutdown];
        _ijkMediaPlayer = nil;
    }
    int64_t texture = atomic_exchange(&_vid, -1);
    if (texture >= 0) {
        [_textureRegistry unregisterTexture:texture];
    }

    [self clearFrames];
    [_methodChannel setMethodCallHandler:nil];
    _methodChannel = nil;

    [_eventSink setDelegate:nil];
    _eventSink = nil;
    [_eventChannel setStreamHandler:nil];
    _eventChannel = nil;
}

- (FlutterError *_Nullable)onCancelWithArguments:(id _Nullable)arguments {
    [_eventSink setDelegate:nil];
    return nil;
}

- (FlutterError *_Nullable)onListenWithArguments:(id _Nullable)arguments
                                       eventSink:
                                           (nonnull FlutterEventSink)events {
    [_eventSink setDelegate:events];
    return nil;
}

- (void)clearFrames {
    os_unfair_lock_lock(&_snapshotLock);
    clearBuffer(&_lastBuffer);
    os_unfair_lock_unlock(&_snapshotLock);
    clearBuffer(&_latestPixelBuffer);
}

- (void)clearSource {
    if (atomic_load(&_sourceEpoch) & 1) atomic_fetch_add(&_sourceEpoch, 1);
    os_unfair_lock_lock(&_pipLock);
    FijkPipSubscription *token = _subscription;
    os_unfair_lock_unlock(&_pipLock);
    [token cancel];
    [self finishSeek];
    [self clearFrames];
    _width = _height = 0;
    _rotate = -1;
    _buffering = _decodeFailed = NO;
    _speed = 1;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:UIApplicationDidBecomeActiveNotification
                                                  object:nil];
    [self clearFrames];
    os_unfair_lock_lock(&_pipLock);
    CVPixelBufferRef pending = _pendingFrame;
    _pendingFrame = NULL;
    os_unfair_lock_unlock(&_pipLock);
    if (pending) CVPixelBufferRelease(pending);
    if (_seekCompletion) dispatch_async(dispatch_get_main_queue(), _seekCompletion);
}

- (IJKFFMediaPlayer *)pipPlayer { return _ijkMediaPlayer; }
- (BOOL)isSeeking { return (atomic_load(&_seekGeneration) & 1) != 0; }

- (void)finishSeek {
    if (![self isSeeking]) return;
    atomic_fetch_add(&_seekGeneration, 1);
    [self refreshSubscription];
    void (^completion)(void) = _seekCompletion;
    _seekCompletion = nil;
    if (completion) completion();
}

- (void)seekToMs:(int64_t)position completion:(void (^)(void))completion {
    BOOL replacing = [self isSeeking];
    if (!_ijkMediaPlayer || ![self isPlayable:_state] || (replacing && completion)) {
        if (completion) completion();
        return;
    }
    // Serialize invalidation with the decoder's generation check and snapshot swap.
    // A replacement seek keeps the gate closed through the previous completion.
    os_unfair_lock_lock(&_snapshotLock);
    unsigned generation = atomic_load(&_seekGeneration) + (replacing ? 2 : 1);
    atomic_store(&_seekGeneration, generation);
    clearBuffer(&_lastBuffer);
    os_unfair_lock_unlock(&_snapshotLock);
    os_unfair_lock_lock(&_pipLock);
    CVPixelBufferRef stale = _pendingFrame;
    _pendingFrame = NULL;
    _offeredFrameSerial = 0;
    os_unfair_lock_unlock(&_pipLock);
    if (stale) CVPixelBufferRelease(stale);
    void (^previousCompletion)(void) = _seekCompletion;
    _seekCompletion = [completion copy];
    if (_state == completed) {
        [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED andArg1:paused andArg2:-1 andExtra:nil];
    }
    [self refreshSubscription];
    if (previousCompletion) previousCompletion();
    [_ijkMediaPlayer seekTo:(long)position];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        FijkPlayer *player = weakSelf;
        if (player && atomic_load(&player->_seekGeneration) == generation) [player finishSeek];
    });
}

- (void)refreshSubscription {
    os_unfair_lock_lock(&_pipLock);
    FijkPipSubscription *token = _subscription;
    os_unfair_lock_unlock(&_pipLock);
    if (token) [self populateSubscription:token];
}

// All playback properties are main-thread-only. Pass values to the consumer
// before publishing the subscription to the decoder.
- (void)populateSubscription:(FijkPipSubscription *)token {
    token.playing = _state == started;
    token.finished = _state == completed;
    token.failed = _decodeFailed || _state == error || _state == stopped;
    token.buffering = _buffering;
    token.speed = _speed;
    token.videoWidth = _width;
    token.videoHeight = _height;
    int angle = ((_rotate % 360) + 360) % 360;
    token.rotation = angle % 90 == 0 ? angle : 0;
    [token.consumer updatePipRotation:token.rotation playing:token.playing seeking:[self isSeeking]];
}

- (FijkPipSubscription *)subscribePip:(id<FijkPipFrameConsumer>)consumer {
    if (_shutDown || !_ijkMediaPlayer || ![self isPlayable:_state] || _decodeFailed) return nil;
    FijkPipSubscription *token = [[FijkPipSubscription alloc] initWithConsumer:consumer];
    token.owner = self;
    [self populateSubscription:token];
    os_unfair_lock_lock(&_pipLock);
    if (_subscription) {
        os_unfair_lock_unlock(&_pipLock);
        return nil;
    }
    _subscription = token;
    _offeredFrameSerial = 0;
    atomic_store(&_pipEnabled, true);
    os_unfair_lock_unlock(&_pipLock);
    [self requestFrame:token];
    return token;
}

- (void)setTextureSuppressed:(BOOL)suppress forToken:(FijkPipSubscription *)token {
    os_unfair_lock_lock(&_pipLock);
    BOOL resume = _subscription == token && atomic_exchange(&_textureSuppressed, suppress) && !suppress;
    os_unfair_lock_unlock(&_pipLock);
    if (resume) [self republishTexture];
}

- (CVPixelBufferRef _Nullable)copyLastBuffer {
    os_unfair_lock_lock(&_snapshotLock);
    CVPixelBufferRef frame = atomic_load(&_lastBuffer);
    if (frame) CVPixelBufferRetain(frame);
    os_unfair_lock_unlock(&_snapshotLock);
    return frame;
}

- (void)republishTexture {
    int64_t texture = atomic_load(&_vid);
    if (texture < 0 || !(atomic_load(&_sourceEpoch) & 1)) return;
    CVPixelBufferRef frame = [self copyLastBuffer];
    if (frame) {
        CVPixelBufferRef empty = NULL;
        if (!atomic_compare_exchange_strong(&_latestPixelBuffer, &empty, frame)) CVPixelBufferRelease(frame);
    }
    if (atomic_load(&_latestPixelBuffer)) [_textureRegistry textureFrameAvailable:texture];
}

- (void)cancelPip:(FijkPipSubscription *)token {
    os_unfair_lock_lock(&_pipLock);
    if (_subscription != token) {
        os_unfair_lock_unlock(&_pipLock);
        return;
    }
    atomic_store(&_pipEnabled, false);
    atomic_store(&_textureSuppressed, false);
    _subscription = nil;
    CVPixelBufferRef pending = _pendingFrame;
    _pendingFrame = NULL;
    _scheduled = NO;
    _offeredFrameSerial = 0;
    id<FijkPipFrameConsumer> consumer = token.consumer;
    token.consumer = nil;
    token.owner = nil;
    os_unfair_lock_unlock(&_pipLock);
    [consumer invalidatePipFrames];
    if (pending) CVPixelBufferRelease(pending);
    [self republishTexture];
    if (_seekCompletion) [self finishSeek];
}

- (void)requestFrame:(FijkPipSubscription *)token {
    unsigned generation = atomic_load(&_seekGeneration);
    if (generation & 1) return;
    unsigned epoch = atomic_load(&_sourceEpoch);
    uint64_t serial = 0;
    os_unfair_lock_lock(&_snapshotLock);
    CVPixelBufferRef snapshot = atomic_load(&_lastBuffer);
    if (snapshot) {
        CVPixelBufferRetain(snapshot);
        serial = _lastBufferSerial;
    }
    os_unfair_lock_unlock(&_snapshotLock);
    if (!snapshot) return;
    [self offerFrame:snapshot snapshotFor:token epoch:epoch seekGeneration:generation serial:serial];
    CVPixelBufferRelease(snapshot);
}

- (void)offerFrame:(CVPixelBufferRef)frame snapshotFor:(FijkPipSubscription *)token
             epoch:(unsigned)epoch seekGeneration:(unsigned)generation serial:(uint64_t)serial {
    CVPixelBufferRef pending = CVPixelBufferRetain(frame);
    FijkPipSubscription *schedule = nil;
    os_unfair_lock_lock(&_pipLock);
    BOOL newerOrPausedSnapshot = !token || (token == _subscription && !_pendingFrame && serial >= _offeredFrameSerial);
    if (_subscription && epoch == atomic_load(&_sourceEpoch) && generation == atomic_load(&_seekGeneration) &&
        newerOrPausedSnapshot) {
        if (!token) [_subscription recordSourceFrame];
        if (serial > _offeredFrameSerial) _offeredFrameSerial = serial;
        CVPixelBufferRef old = _pendingFrame;
        _pendingFrame = pending;
        _pendingSnapshot = token != nil;
        pending = old;
        if (!_scheduled) {
            _scheduled = YES;
            schedule = _subscription;
        }
    }
    os_unfair_lock_unlock(&_pipLock);
    if (pending) CVPixelBufferRelease(pending);
    if (schedule) [self scheduleDelivery:schedule];
}

- (void)scheduleDelivery:(FijkPipSubscription *)token {
    __weak typeof(self) weakSelf = self;
    dispatch_async(token.queue, ^{
        [weakSelf deliverFrame:token];
    });
}

- (void)deliverFrame:(FijkPipSubscription *)token {
    os_unfair_lock_lock(&_pipLock);
    if (_subscription != token) {
        os_unfair_lock_unlock(&_pipLock);
        return;
    }
    id<FijkPipFrameConsumer> consumer = token.consumer;
    CVPixelBufferRef frame = _pendingFrame;
    BOOL snapshot = _pendingSnapshot;
    _pendingFrame = NULL;
    if (!frame || !consumer) _scheduled = NO;
    os_unfair_lock_unlock(&_pipLock);
    if (!consumer) {
        if (frame) CVPixelBufferRelease(frame);
        dispatch_async(dispatch_get_main_queue(), ^{ [token cancel]; });
        return;
    }
    if (!frame) return;
    __weak typeof(self) weakSelf = self;
    [consumer consumePipFrame:frame snapshot:snapshot completion:^{
        [weakSelf deliveryFinished:token];
    }];
    CVPixelBufferRelease(frame);
}

- (void)deliveryFinished:(FijkPipSubscription *)token {
    os_unfair_lock_lock(&_pipLock);
    BOOL again = _subscription == token && _pendingFrame != NULL;
    if (_subscription == token) _scheduled = again;
    os_unfair_lock_unlock(&_pipLock);
    if (again) [self scheduleDelivery:token];
}

// IJKCVPBViewProtocol delegate. The normal texture path takes no PiP lock.
- (void)display_pixelbuffer:(CVPixelBufferRef)pixelbuffer {
    unsigned generation = atomic_load(&_seekGeneration);
    unsigned epoch = atomic_load(&_sourceEpoch);
    if (!pixelbuffer || !(epoch & 1)) return;
    publishFrame(&_latestPixelBuffer, pixelbuffer, &_sourceEpoch, epoch);
    if (!(generation & 1)) {
        CVPixelBufferRef snapshot = CVPixelBufferRetain(pixelbuffer);
        uint64_t serial = 0;
        os_unfair_lock_lock(&_snapshotLock);
        if (generation == atomic_load(&_seekGeneration) && epoch == atomic_load(&_sourceEpoch)) {
            serial = ++_lastBufferSerial;
            snapshot = atomic_exchange(&_lastBuffer, snapshot);
        }
        os_unfair_lock_unlock(&_snapshotLock);
        if (snapshot) CVPixelBufferRelease(snapshot);
        if (serial > 0 && atomic_load(&_pipEnabled)) {
            [self offerFrame:pixelbuffer snapshotFor:nil epoch:epoch seekGeneration:generation serial:serial];
        }
    }
    int64_t texture = atomic_load(&_vid);
    if (texture >= 0 && !atomic_load(&_textureSuppressed)) {
        [_textureRegistry textureFrameAvailable:texture];
    }
}

- (CVPixelBufferRef _Nullable)copyPixelBuffer {
    return atomic_exchange(&_latestPixelBuffer, NULL);
}

- (NSNumber *)setupSurface {
    [self setup];
    if (_vid < 0) {
        _textureRegistry = [_registrar textures];
        int64_t vid = [_textureRegistry registerTexture:self];
        _vid = vid;
        [_ijkMediaPlayer setupCVPixelBufferView:self];
    }
    return [NSNumber numberWithLongLong:atomic_load(&_vid)];
}

- (BOOL)isPlayable:(int)state {
    return state == started || state == paused || state == completed ||
           state == prepared;
}

- (void)onStateChangedWithNew:(int)newState andOld:(int)oldState {
    FijkPlugin *plugin = [FijkPlugin singleInstance];
    if (plugin == nil)
        return;
    if (newState == started && oldState != started) {
        [plugin onPlayingChange:1];
        if ([[_hostOption getIntValue:FIJK_HOST_OPTION_REQUEST_SCREENON
                               defalt:@(0)] intValue] == 1) {
            [plugin setScreenOn:YES];
        }
    } else if (newState != started && oldState == started) {
        [plugin onPlayingChange:-1];
        if ([[_hostOption getIntValue:FIJK_HOST_OPTION_REQUEST_SCREENON
                               defalt:@(0)] intValue] == 1) {
            [plugin setScreenOn:NO];
        }
    }

    if ([self isPlayable:newState] && ![self isPlayable:oldState]) {
        [plugin onPlayableChange:1];
    } else if (![self isPlayable:newState] && [self isPlayable:oldState]) {
        [plugin onPlayableChange:-1];
    }
}

- (void)handleEvent:(int)what
            andArg1:(int)arg1
            andArg2:(int)arg2
           andExtra:(void *)extra {
    switch (what) {
    case IJKMPET_PREPARED:
        [_eventSink success:@{
            @"event" : @"prepared",
            @"duration" : @([_ijkMediaPlayer getDuration]),
        }];
        break;
    case IJKMPET_PLAYBACK_STATE_CHANGED:
        _state = arg1;
        [_eventSink success:@{
            @"event" : @"state_change",
            @"new" : @(arg1),
            @"old" : @(arg2),
        }];
        [self onStateChangedWithNew:arg1 andOld:arg2];
        break;
    case IJKMPET_VIDEO_RENDERING_START:
    case IJKMPET_AUDIO_RENDERING_START:
        [_eventSink success:@{
            @"event" : @"rendering_start",
            @"type" : what == IJKMPET_VIDEO_RENDERING_START ? @"video"
                                                            : @"audio",
        }];
        break;
    case IJKMPET_BUFFERING_START:
    case IJKMPET_BUFFERING_END:
        _buffering = what == IJKMPET_BUFFERING_START;
        [_eventSink success:@{
            @"event" : @"freeze",
            @"value" :
                [NSNumber numberWithBool:what == IJKMPET_BUFFERING_START],
        }];
        break;
    case IJKMPET_BUFFERING_UPDATE:
        [_eventSink success:@{
            @"event" : @"buffering",
            @"head" : @(arg1),
            @"percent" : @(arg2),
        }];
        break;
    case IJKMPET_CURRENT_POSITION_UPDATE:
        [_eventSink success:@{
            @"event" : @"pos",
            @"pos" : @(arg1),
        }];
        break;
    case IJKMPET_VIDEO_ROTATION_CHANGED:
        [_eventSink success:@{@"event" : @"rotate", @"degree" : @(arg1)}];
        _rotate = arg1;
        if (_height > 0 && _width > 0) {
            [self handleEvent:IJKMPET_VIDEO_SIZE_CHANGED
                      andArg1:_width
                      andArg2:_height
                     andExtra:nil];
        }
        break;
    case IJKMPET_VIDEO_SIZE_CHANGED:
        if (_rotate == 0 || _rotate == 180) {
            [_eventSink success:@{
                @"event" : @"size_changed",
                @"width" : @(arg1),
                @"height" : @(arg2),
            }];
        } else if (_rotate == 90 || _rotate == 270) {
            [_eventSink success:@{
                @"event" : @"size_changed",
                @"width" : @(arg2),
                @"height" : @(arg1),
            }];
        }
        _width = arg1;
        _height = arg2;
        break;
    case IJKMPET_SEEK_COMPLETE:
        [self finishSeek];
        [_eventSink success:@{
            @"event" : @"seek_complete",
            @"pos" : @(arg1),
            @"err" : @(arg2),
        }];
        break;
    case IJKMPET_TIMED_TEXT:
        [_eventSink success:@{
            @"event" : @"timed_text",
            @"content" : [self getExtraString:extra],
        }];
        break;
    case IJKMPET_ERROR:
        _decodeFailed = YES;
        [self finishSeek];
        [_eventSink error:[NSString stringWithFormat:@"%d", arg1]
                  message:extra ? [NSString stringWithUTF8String:extra] : nil
                  details:@(arg2)];
        break;
    default:
        break;
    }
    [self refreshSubscription];
}

- (NSString *)getExtraString:(void *) extra {
    if (extra == nil)
        return @"";
    NSString *str = [NSString stringWithUTF8String:extra];
    return str ? str : @"";
}

- (void)onEvent4Player:(IJKFFMediaPlayer *)player
              withType:(int)what
               andArg1:(int)arg1
               andArg2:(int)arg2
              andExtra:(void *)extra {
    if (![NSThread isMainThread]) {
        unsigned epoch = atomic_load(&_sourceEpoch);
        NSString *message = extra && (what == IJKMPET_TIMED_TEXT || what == IJKMPET_ERROR)
            ? [self getExtraString:extra] : nil;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            FijkPlayer *owner = weakSelf;
            if (!owner || epoch != atomic_load(&owner->_sourceEpoch)) return;
            [owner onEvent4Player:player withType:what andArg1:arg1 andArg2:arg2
                         andExtra:(void *)message.UTF8String];
        });
        return;
    }
    if (player != _ijkMediaPlayer || _shutDown) return;
    switch (what) {
    case IJKMPET_PREPARED:
    case IJKMPET_PLAYBACK_STATE_CHANGED:
    case IJKMPET_BUFFERING_START:
    case IJKMPET_BUFFERING_END:
    case IJKMPET_BUFFERING_UPDATE:
    case IJKMPET_VIDEO_SIZE_CHANGED:
    case IJKMPET_VIDEO_RENDERING_START:
    case IJKMPET_AUDIO_RENDERING_START:
    case IJKMPET_ERROR:
    case IJKMPET_CURRENT_POSITION_UPDATE:
    case IJKMPET_SEEK_COMPLETE:
    case IJKMPET_TIMED_TEXT:
    case IJKMPET_VIDEO_ROTATION_CHANGED:
        [self handleEvent:what andArg1:arg1 andArg2:arg2 andExtra:extra];
        break;
    default:
        break;
    }
}

- (void)setOptions:(NSDictionary *)options {
    for (id cat in options) {
        NSDictionary *option = [options objectForKey:cat];
        for (NSString *key in option) {
            id optValue = [option objectForKey:key];
            if ([optValue isKindOfClass:[NSNumber class]]) {
                if ([cat intValue] == 0) {
                    [_hostOption setIntValue:optValue forKey:key];
                } else {
                    [_ijkMediaPlayer
                        setOptionIntValue:[optValue longLongValue]
                                   forKey:key
                               ofCategory:(IJKFFOptionCategory)[cat intValue]];
                }
            } else if ([optValue isKindOfClass:[NSString class]]) {
                if ([cat intValue] == 0) {
                    [_hostOption setStrValue:optValue forKey:key];
                } else {
                    [_ijkMediaPlayer
                        setOptionValue:optValue
                                forKey:key
                            ofCategory:(IJKFFOptionCategory)[cat intValue]];
                }
            }
        }
    }
}

- (void) takeSnapshot{

    [_ijkMediaPlayer takeSnapshot:^(UIImage * _Nullable image, NSError * _Nullable error) {
        if (image != nil) {
            NSDictionary *args = @{@"data":UIImageJPEGRepresentation(image, 1.0), @"w": @(image.size.width), @"h": @(image.size.height)};
            [self->_methodChannel invokeMethod:@"_onSnapshot" arguments:args];
        } else {
            [self->_methodChannel invokeMethod:@"_onSnapshot" arguments:@"snapshot error"];
        }
    }];
}

- (void)handleMethodCall:(FlutterMethodCall *)call
                  result:(FlutterResult)result {

    NSDictionary *argsMap = call.arguments;
    if ([@"setupSurface" isEqualToString:call.method]) {
        result([self setupSurface]);
    } else if ([@"setOption" isEqualToString:call.method]) {
        int category = [argsMap[@"cat"] intValue];
        NSString *key = argsMap[@"key"];
        if (argsMap[@"long"] != nil) {
            int64_t value = [argsMap[@"long"] longLongValue];
            if (category == 0) {
                [_hostOption setIntValue:argsMap[@"long"] forKey:key];
            } else {
                [_ijkMediaPlayer
                    setOptionIntValue:value
                               forKey:key
                           ofCategory:(IJKFFOptionCategory)category];
            }
        } else if (argsMap[@"str"] != nil) {
            NSString *value = argsMap[@"str"];
            if (category == 0) {
                [_hostOption setStrValue:value forKey:key];
            } else {
                [_ijkMediaPlayer setOptionValue:value
                                         forKey:key
                                     ofCategory:(IJKFFOptionCategory)category];
            }
        } else {
            NSLog(@"FIJKPLAYER: error arguments for setOptions");
        }
        result(nil);
    } else if ([@"applyOptions" isEqualToString:call.method]) {
        [self setOptions:argsMap];
        result(nil);
    } else if ([@"setDataSource" isEqualToString:call.method]) {
        NSString *url = argsMap[@"url"];
        NSURL *aUrl =
            [NSURL URLWithString:[url stringByAddingPercentEscapesUsingEncoding:
                                          NSUTF8StringEncoding]];
        bool file404 = false;
        if ([@"asset" isEqualToString:aUrl.scheme]) {
            NSString *host = aUrl.host;
            NSString *asset = [host length] == 0
                                  ? [_registrar lookupKeyForAsset:aUrl.path]
                                  : [_registrar lookupKeyForAsset:aUrl.path
                                                      fromPackage:host];
            if ([asset length] > 0) {
                NSString *path = [[NSBundle mainBundle] pathForResource:asset
                                                                 ofType:nil];
                if ([path length] > 0)
                    url = path;
            }
            if ([url isEqualToString:argsMap[@"url"]]) {
                file404 = true;
            }
        } else if ([@"file" isEqualToString:aUrl.scheme] ||
                   [aUrl.scheme length] == 0) {
            NSFileManager *fileManager = [[NSFileManager alloc] init];
            if (![fileManager fileExistsAtPath:aUrl.path]) {
                file404 = true;
            }
        }
        if (file404) {
            result([FlutterError errorWithCode:@"-875574348"
                                       message:[@"Local File not found:"
                                                   stringByAppendingString:url]
                                       details:nil]);
        } else {
            [self clearSource];
            atomic_fetch_add(&_sourceEpoch, 1);
            [_ijkMediaPlayer setDataSource:url];
            [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED
                      andArg1:initialized
                      andArg2:-1
                     andExtra:nil];
            result(nil);
        }
    } else if ([@"prepareAsync" isEqualToString:call.method]) {
        [self setup];
        [_ijkMediaPlayer prepareAsync];
        [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED
                  andArg1:asyncPreparing
                  andArg2:-1
                 andExtra:nil];
        result(nil);
    } else if ([@"start" isEqualToString:call.method]) {
        [_ijkMediaPlayer start];
        result(nil);
    } else if ([@"pause" isEqualToString:call.method]) {
        [_ijkMediaPlayer pause];
        result(nil);
    } else if ([@"stop" isEqualToString:call.method]) {
        [_ijkMediaPlayer stop];
        [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED
                  andArg1:stopped
                  andArg2:-1
                 andExtra:nil];
        result(nil);
    } else if ([@"reset" isEqualToString:call.method]) {
        [self clearSource];
        [_ijkMediaPlayer reset];
        [self handleEvent:IJKMPET_PLAYBACK_STATE_CHANGED
                  andArg1:idle
                  andArg2:-1
                 andExtra:nil];
        result(nil);
    } else if ([@"getCurrentPosition" isEqualToString:call.method]) {
        long pos = [_ijkMediaPlayer getCurrentPosition];
        result(@(pos));
    } else if ([@"setVolume" isEqualToString:call.method]) {
        double volume = [argsMap[@"volume"] doubleValue];
        [_ijkMediaPlayer setPlaybackVolume:(float)volume];
        result(nil);
    } else if ([@"seekTo" isEqualToString:call.method]) {
        long pos = [argsMap[@"msec"] longValue];
        [self seekToMs:pos completion:nil];
        result(nil);
    } else if ([@"setLoop" isEqualToString:call.method]) {
        int loopCount = [argsMap[@"loop"] intValue];
        [_ijkMediaPlayer setLoop:loopCount];
        result(nil);
    } else if ([@"setSpeed" isEqualToString:call.method]) {
        float speed = [argsMap[@"speed"] doubleValue];
        [_ijkMediaPlayer setSpeed:speed];
        _speed = speed;
        [self refreshSubscription];
        result(nil);
    } else if ([@"snapshot" isEqualToString:call.method]) {
        [self takeSnapshot];
        result(nil);
    } else if ([@"getTrackInfo" isEqualToString:call.method]) {
        NSArray *tracks = [_ijkMediaPlayer getTrackInfo];
        NSMutableArray *ret = [[NSMutableArray alloc] init];
        for (NSDictionary *track in tracks) {
            NSMutableDictionary *map = [[NSMutableDictionary alloc] init];
            [map setObject:[NSNumber numberWithInt:[track[@"type"] intValue]] forKey:@"type"];
            [map setObject:(track[@"language"] ?: @"") forKey:@"language"];
            [map setObject:(track[@"title"] ?: @"und") forKey:@"title"];
            [map setObject:(track[@"info"] ?: @"") forKey:@"info"];

            [ret addObject:map];
        }
        result(ret);
    } else if ([@"selectTrack" isEqualToString:call.method]) {
        int track = [argsMap[@"track"] intValue];
        [_ijkMediaPlayer selectTrack:track];
        result(nil);
    } else if ([@"getSelectedTrack" isEqualToString:call.method]) {
        int trackType = [argsMap[@"type"] intValue];
        int64_t track = [_ijkMediaPlayer getSelectedTrack:trackType];
        result([NSNumber numberWithLongLong:track]);
    } else {
        result(FlutterMethodNotImplemented);
    }
}

@end
