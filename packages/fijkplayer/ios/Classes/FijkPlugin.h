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

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

// Delivery and controls run on main. Finish after rendering (or dropping) the
// frame so the decoder can coalesce all intervening frames into one slot.
@protocol FijkPipFrameConsumer <NSObject>
- (void)consumePipFrame:(CVPixelBufferRef)frame completion:(void (^)(void))completion
    NS_SWIFT_NAME(consumePipFrame(_:completion:));
@end

@interface FijkPipSubscription : NSObject
@property(nonatomic, readonly) BOOL valid;
@property(nonatomic, readonly) BOOL playing;
@property(nonatomic, readonly) BOOL buffering;
@property(nonatomic, readonly) BOOL seeking;
@property(nonatomic, readonly) BOOL finished;
@property(nonatomic, readonly) BOOL failed;
@property(nonatomic, readonly) NSInteger videoWidth;
@property(nonatomic, readonly) NSInteger videoHeight;
@property(nonatomic, readonly) NSInteger rotation;
@property(nonatomic, readonly) int64_t durationMs;
@property(nonatomic, readonly) int64_t positionMs;
@property(nonatomic, readonly) double speed;
- (void)start;
- (void)pause;
- (void)seekToMs:(int64_t)position completion:(void (^)(void))completion
    NS_SWIFT_NAME(seek(toMs:completion:));
- (void)requestCurrentFrame;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END

#import <Flutter/Flutter.h>

NS_ASSUME_NONNULL_BEGIN

@interface FijkPlugin : NSObject <FlutterPlugin, FlutterStreamHandler>

@property int playingCnt;
@property int playableCnt;

+ (nullable FijkPlugin *)singleInstance;

+ (nullable FijkPipSubscription *)subscribePipForPlayerId:(NSInteger)playerId
                                                consumer:(id<FijkPipFrameConsumer>)consumer
    NS_SWIFT_NAME(subscribePip(playerId:consumer:));

@end

NS_ASSUME_NONNULL_END
