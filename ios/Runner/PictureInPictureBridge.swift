import Foundation
import UIKit
import AVFoundation
import AVKit
import Flutter
import CoreImage
import CoreMedia
import CoreVideo

private final class PipHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.sublayers?.forEach { $0.frame = bounds }
    }
}

// Only this adapter knows about the iOS 15 content source. Its controller is
// owned by the bridge, and the subscription holds its consumer weakly.
@available(iOS 15.0, *)
private final class SamplePipPlayback: NSObject, SamplePlayback, FijkPipFrameConsumer,
                                       AVPictureInPictureSampleBufferPlaybackDelegate {
    private let layer = AVSampleBufferDisplayLayer()
    private weak var pip: AVPictureInPictureController?
    private(set) var subscription: FijkPipSubscription?
    private(set) var ready = false
    private(set) var wasPlaying = false
    private(set) var lastPosition: Int64 = 0
    private var onReady: (() -> Void)?
    private var onCompleted: (() -> Void)?
    private var onFailure: ((String) -> Void)?
    private var timebase: CMTimebase?
    private var format: CMVideoFormatDescription?
    private var notifications: [NSObjectProtocol] = []
    private var monitor: Timer?
    private var lastFrame = CACurrentMediaTime()
    private var flushes: [CFTimeInterval] = []
    private var lastDuration: Int64 = -1
    private var lastRate: Double = -1
    private var lastRotation = 0
    private var renderSize = CGSize(width: 1280, height: 1280)
    private let converter = PipFrameConverter()
    private let conversionQueue = DispatchQueue(label: "io.xlist.pip.rotate", qos: .userInitiated)

    func attach(playerId: Int, host: UIView, ready: @escaping () -> Void,
                completed: @escaping () -> Void,
                failure: @escaping (String) -> Void) throws -> AVPictureInPictureController {
        onReady = ready
        onCompleted = completed
        onFailure = failure
        guard let token = FijkPlugin.subscribePip(playerId: playerId, consumer: self) else {
            throw NativeFailure("NO_VIDEO_TRACK")
        }
        subscription = token
        guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                              timebaseOut: &timebase) == noErr else {
            throw NativeFailure("DECODE_FAILED")
        }
        layer.controlTimebase = timebase
        layer.frame = host.bounds
        layer.videoGravity = .resizeAspect
        host.layer.addSublayer(layer)
        synchronize(force: true)
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        pip = controller
        if #available(iOS 17.0, *) {
            observe(layer.sampleBufferRenderer,
                    flush: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
                    failed: AVSampleBufferVideoRenderer.didFailToDecodeNotification)
        } else {
            observe(layer, flush: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
                    failed: .AVSampleBufferDisplayLayerFailedToDecode)
        }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
        return controller
    }

    private var renderer: AVQueuedSampleBufferRendering {
        if #available(iOS 17.0, *) { return layer.sampleBufferRenderer }
        return layer
    }

    private var requiresFlush: Bool {
        if #available(iOS 17.0, *) {
            let video = layer.sampleBufferRenderer
            return video.requiresFlushToResumeDecoding || video.status == .failed
        }
        return layer.requiresFlushToResumeDecoding || layer.status == .failed
    }

    private func observe(_ object: AnyObject, flush: Notification.Name, failed: Notification.Name) {
        for name in [flush, failed] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
                [weak self] notification in
                let decodeFailure = notification.name == failed
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, decodeFailure || self.requiresFlush else { return }
                    self.recoverRenderer()
                }
            }
            notifications.append(observer)
        }
    }

    private func recoverRenderer() {
        guard let token = subscription, token.valid else { return }
        let now = CACurrentMediaTime()
        flushes.removeAll { now - $0 > 5 }
        guard flushes.count < 3 else { onFailure?("PIP_RENDER_FAILED"); return }
        flushes.append(now)
        renderer.flush()
        format = nil
        token.requestCurrentFrame()
    }

    private func tick() {
        guard let token = subscription else { return }
        if !token.valid || token.failed { onFailure?("PIP_DECODE_FAILED"); return }
        if token.finished {
            monitor?.invalidate()
            onCompleted?()
            return
        }
        synchronize()
        if requiresFlush {
            recoverRenderer()
        } else if !ready && !token.playing && renderer.isReadyForMoreMediaData {
            token.requestCurrentFrame()
        }
        let now = CACurrentMediaTime()
        if !token.playing || token.buffering || token.seeking {
            lastFrame = now
        } else if now - lastFrame > 8 {
            onFailure?("PIP_FRAME_TIMEOUT")
        }
    }

    private func synchronize(force: Bool = false) {
        guard let token = subscription, token.valid, let clock = timebase else { return }
        let duration = token.durationMs
        let position = max(0, token.positionMs)
        lastPosition = position
        let current = CMTime(value: duration > 0 ? min(position, duration) : position, timescale: 1000)
        let rate = token.playing && !token.buffering && !token.seeking ? token.speed : 0
        let changed = force || lastRate != rate || lastDuration != duration || wasPlaying != token.playing
        let drift = abs(CMTimebaseGetTime(clock).seconds - current.seconds)
        if changed || drift > 0.35 {
            CMTimebaseSetTime(clock, time: current)
            CMTimebaseSetRate(clock, rate: rate)
            wasPlaying = token.playing
            lastRate = rate
            lastDuration = duration
            pip?.invalidatePlaybackState()
        }
        if lastRotation != token.rotation {
            lastRotation = token.rotation
            token.requestCurrentFrame()
        }
    }

    func consumePipFrame(_ frame: CVPixelBuffer, completion: @escaping () -> Void) {
        guard let token = subscription, token.valid else { completion(); return }
        if requiresFlush { recoverRenderer(); completion(); return }
        guard renderer.isReadyForMoreMediaData else { completion(); return }
        let rotation = token.rotation
        if rotation == 0 && PipFrameConverter.canDisplay(frame) {
            enqueue(frame)
            completion()
            return
        }
        let target = renderSize
        let worker = converter
        conversionQueue.async { [weak self] in
            let output = worker.convert(frame, rotation: rotation, target: target)
            DispatchQueue.main.async { [weak self] in
                defer { completion() }
                guard let self = self, self.subscription?.rotation == rotation, let output = output else { return }
                self.enqueue(output)
            }
        }
    }

    private func enqueue(_ image: CVPixelBuffer) {
        guard subscription?.valid == true, renderer.isReadyForMoreMediaData, let clock = timebase else { return }
        if format.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: image) }) != true {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                                formatDescriptionOut: &format) == noErr else { return }
        }
        guard let description = format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTimebaseGetTime(clock),
                                        decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                  formatDescription: description, sampleTiming: &timing, sampleBufferOut: &result) == noErr,
              let sample = result,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        renderer.enqueue(sample)
        lastFrame = CACurrentMediaTime()
        if !ready {
            ready = true
            pip?.invalidatePlaybackState()
            onReady?()
        }
    }

    func stop() {
        monitor?.invalidate()
        monitor = nil
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications.removeAll()
        onReady = nil
        onCompleted = nil
        onFailure = nil
        pip = nil
        subscription?.cancel()
        subscription = nil
        renderer.flush()
        layer.controlTimebase = nil
        layer.removeFromSuperlayer()
        timebase = nil
        format = nil
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        guard let token = subscription, token.valid else { return }
        if playing { token.start() } else { token.pause() }
        synchronize(force: true)
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        guard let token = subscription, token.valid, !token.failed, ready else { return .invalid }
        let duration = token.durationMs
        return CMTimeRange(start: .zero, duration: duration > 0 ? CMTime(value: duration, timescale: 1000) : .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        return subscription?.playing != true
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        guard newRenderSize.width > 0, newRenderSize.height > 0 else { return }
        renderSize = CGSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height))
        subscription?.requestCurrentFrame()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        guard let token = subscription, token.valid, !token.seeking, token.durationMs > 0,
              skipInterval.seconds.isFinite else { completionHandler(); return }
        let target = Double(token.positionMs) + skipInterval.seconds * 1000
        let end = min(token.durationMs, Int64.max / 2)
        let position = Int64(max(0, min(Double(end), target)))
        token.seek(toMs: position) { [weak self] in
            self?.synchronize(force: true)
            completionHandler()
        }
        synchronize(force: true)
    }
}

// Used only on the conversion queue. Software CI also works while the app is
// backgrounded. The pool threshold bounds the number of in-flight surfaces.
@available(iOS 15.0, *)
private final class PipFrameConverter {
    private lazy var context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 3] as CFDictionary

    static func canDisplay(_ frame: CVPixelBuffer) -> Bool {
        switch CVPixelBufferGetPixelFormatType(frame) {
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            return CVPixelBufferGetIOSurface(frame) != nil
        default: return false
        }
    }

    func convert(_ frame: CVPixelBuffer, rotation: Int, target: CGSize) -> CVPixelBuffer? {
        let orientation: Int32
        switch rotation {
        case 90: orientation = 6
        case 180: orientation = 3
        case 270: orientation = 8
        default: orientation = 1
        }
        let image = CIImage(cvPixelBuffer: frame).oriented(forExifOrientation: orientation)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1, min(target.width, 1280) / extent.width, min(target.height, 1280) / extent.height)
        let size = CGSize(width: max(1, floor(extent.width * scale)), height: max(1, floor(extent.height * scale)))
        if size != poolSize || pool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
            poolSize = size
        }
        var buffer: CVPixelBuffer?
        guard let pool = pool,
              CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &buffer) == kCVReturnSuccess,
              let output = buffer else { return nil }
        let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        context.render(normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), to: output)
        return output
    }
}

private protocol SamplePlayback: AnyObject {
    var subscription: FijkPipSubscription? { get }
    var ready: Bool { get }
    var wasPlaying: Bool { get }
    var lastPosition: Int64 { get }
    func stop()
}

final class PictureInPictureBridge: NSObject, AVPictureInPictureControllerDelegate {
    private enum State { case idle, preparing, starting, active, restoring }
    private weak var controller: FlutterViewController?
    private let channel: FlutterMethodChannel
    private var state: State = .idle
    private var id = ""
    private var generation = 0
    private var attempt = 0
    private var sample: SamplePlayback?
    private var wantsSample = false
    private var canFallback = false
    private var requestedSpeed: Float = 1
    private var factory: MediaAssetFactory?
    private var player: AVPlayer?
    private var item: AVPlayerItem?
    private var host: UIView?
    private var layer: AVPlayerLayer?
    private var pip: AVPictureInPictureController?
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var timeout: DispatchWorkItem?
    private var enterReply: NativeReply?
    private var restoreRequested = false
    private var sampleCompleted = false
    private var seekComplete = false
    private var seeking = false
    private var requestedPlaying = false
    private var positionMs: Int64 = 0
    private var requestedPositionMs: Int64 = 0
    private var epoch = 0
    private var stoppingData: [String: Any]?

    init(controller: FlutterViewController) {
        self.controller = controller
        channel = FlutterMethodChannel(name: "io.xlist/picture_in_picture", binaryMessenger: controller.binaryMessenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, callback in
            let reply = NativeReply(callback)
            guard let self = self else { reply.fail(NativeFailure("CANCELLED")); return }
            do { try self.handle(call, reply: reply) } catch { reply.fail(error) }
        }
    }
    deinit {
        enterReply?.fail(NativeFailure("CANCELLED"))
        cleanup()
    }
    private func handle(_ call: FlutterMethodCall, reply: NativeReply) throws {
        if call.method == "supported" {
            let supported = AVPictureInPictureController.isPictureInPictureSupported()
            if (call.arguments as? [String: Any])?["includeEngines"] as? Bool == true {
                var sampleBuffer = false
                if #available(iOS 15.0, *) { sampleBuffer = supported }
                reply.send(["supported": supported, "sampleBuffer": sampleBuffer])
            } else {
                reply.send(supported)
            }
            return
        }
        guard let args = call.arguments as? [String: Any], let identifier = args["id"] as? String else { throw NativeFailure("INVALID_ARGS") }
        let source = (args["sourceGeneration"] as? NSNumber)?.intValue ?? 0
        let request = (args["attempt"] as? NSNumber)?.intValue ?? 0
        if call.method == "detach" {
            if identifier == id && source == generation && request == attempt {
                enterReply?.fail(NativeFailure("CANCELLED")); enterReply = nil
                cleanup()
            }
            reply.send(nil); return
        }
        if call.method == "update" { reply.send(nil); return }
        guard call.method == "enter" else { reply.send(FlutterMethodNotImplemented); return }
        guard state == .idle else { throw NativeFailure("BUSY") }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { throw NativeFailure("PIP_UNSUPPORTED") }
        guard let raw = args["url"] as? String, let controller = controller, controller.view.window != nil,
              let rect = args["rect"] as? [NSNumber], rect.count == 4,
              rect.allSatisfy({ $0.doubleValue.isFinite }) else { throw NativeFailure("INVALID_ARGS") }
        let requested = CGRect(x: CGFloat(rect[0].doubleValue), y: CGFloat(rect[1].doubleValue),
            width: CGFloat(rect[2].doubleValue - rect[0].doubleValue),
            height: CGFloat(rect[3].doubleValue - rect[1].doubleValue)).intersection(controller.view.bounds)
        guard !requested.isNull, requested.width >= 2, requested.height >= 2 else { throw NativeFailure("INVALID_ARGS") }
        id = identifier; generation = source; attempt = request; state = .preparing
        wantsSample = args["engine"] as? String == "sampleBuffer"
        let headers = args["headers"] as? [String: String] ?? [:]
        let speed = (args["speed"] as? NSNumber)?.floatValue ?? 1
        requestedSpeed = speed.isFinite && speed > 0 ? speed : 1
        epoch += 1
        let expectedEpoch = epoch
        enterReply = reply
        requestedPlaying = args["playing"] as? Bool ?? false
        requestedPositionMs = max(0, (args["positionMs"] as? NSNumber)?.int64Value ?? 0)
        positionMs = requestedPositionMs
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback, options: [])
            try audio.setActive(true)
            let host = PipHostView(frame: requested)
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleRightMargin, .flexibleBottomMargin]
            host.backgroundColor = .black
            host.isUserInteractionEnabled = false
            controller.view.addSubview(host)
            self.host = host
            if wantsSample {
                if #available(iOS 15.0, *) {
                    canFallback = Self.canUseAVPlayer(raw, headers: headers)
                    guard let playerId = (args["playerId"] as? NSNumber)?.intValue, playerId >= 0 else {
                        throw NativeFailure("NO_VIDEO_TRACK")
                    }
                    let playback = SamplePipPlayback()
                    sample = playback
                    let pip = try playback.attach(playerId: playerId, host: host, ready: { [weak self] in
                        self?.tryStart(expectedEpoch)
                    }, completed: { [weak self] in
                        self?.completeSample(expectedEpoch)
                    }, failure: { [weak self] code in
                        guard let self = self, self.epoch == expectedEpoch, self.state != .restoring else { return }
                        self.fail(code)
                    })
                    let hasFrame = args["hasFirstFrame"] as? Bool == true
                    observe(pip, epoch: expectedEpoch, seconds: hasFrame || !canFallback ? 4 : 2)
                } else {
                    canFallback = true
                    fail("PIP_UNSUPPORTED")
                }
                return
            }
            factory = try MediaAssetFactory(url: raw, headers: headers, localAccessId: args["localAccessId"] as? String)
            guard let asset = factory?.asset else { throw NativeFailure("DECODE_FAILED") }
            let item = AVPlayerItem(asset: asset)
            self.item = item
            let player = AVPlayer(playerItem: item)
            self.player = player
            let layer = AVPlayerLayer(player: player)
            layer.frame = host.bounds
            layer.videoGravity = .resizeAspect
            host.layer.addSublayer(layer)
            self.layer = layer
            guard let pip = AVPictureInPictureController(playerLayer: layer) else { throw NativeFailure("PIP_UNSUPPORTED") }
            observe(pip, epoch: expectedEpoch, seconds: 12)
            observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.checkItem(expectedEpoch) }
            })
            observations.append(layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.tryStart(expectedEpoch) }
            })
            notifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item, queue: .main) { [weak self] _ in
                    guard let self = self, self.epoch == expectedEpoch else { return }
                    self.fail("DECODE_FAILED")
                })
            notifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                object: item, queue: .main) { [weak self] _ in
                    guard let self = self, self.epoch == expectedEpoch else { return }
                    self.pip?.stopPictureInPicture()
                })
        } catch {
            fail((error as? NativeFailure)?.code ?? "DECODE_FAILED")
        }
    }
    private static func canUseAVPlayer(_ raw: String, headers: [String: String]) -> Bool {
        guard let url = URL(string: raw),
              ["http", "https", "file", "xlist-local"].contains(url.scheme?.lowercased() ?? "") else { return false }
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" && !headers.isEmpty { return false }
        return !["mkv", "flv", "webm", "avi", "wmv", "rmvb"].contains(ext)
    }

    private func observe(_ pip: AVPictureInPictureController, epoch expectedEpoch: Int, seconds: Double) {
        self.pip = pip
        pip.delegate = self
        let timer = DispatchWorkItem { [weak self] in
            guard let self = self, self.epoch == expectedEpoch,
                  self.state == .preparing || self.state == .starting else { return }
            self.fail("TIMEOUT")
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
        observations.append(pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.tryStart(expectedEpoch) }
        })
    }

    private func checkItem(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, state == .preparing, let item = item else { return }
        if item.status == .failed { fail(factory?.failureCode ?? NativeFailure.code(in: item.error) ?? "UNSUPPORTED_FORMAT"); return }
        guard item.status == .readyToPlay, !seeking else { return }
        // Track inspection happens only after AVFoundation reports readyToPlay.
        guard !item.asset.tracks(withMediaType: .video).isEmpty else { fail("NO_VIDEO_TRACK"); return }
        seeking = true // Prevent duplicate seeks from KVO notifications.
        player?.seek(to: CMTime(value: requestedPositionMs, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] complete in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.epoch == expectedEpoch, self.state == .preparing else { return }
                guard complete else { self.fail("DECODE_FAILED"); return }
                self.seekComplete = true
                if self.requestedPlaying { self.player?.rate = self.requestedSpeed }
                self.tryStart(expectedEpoch)
            }
        }
    }
    private func tryStart(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, state == .preparing, pip?.isPictureInPicturePossible == true else { return }
        if wantsSample {
            guard sample?.ready == true else { return }
        } else {
            guard seekComplete, item?.status == .readyToPlay, layer?.isReadyForDisplay == true else { return }
        }
        state = .starting
        pip?.startPictureInPicture()
    }
    private func payload(reason: String = "") -> [String: Any] {
        let seconds = player.map { CMTimeGetSeconds($0.currentTime()) } ?? .nan
        if seconds.isFinite && seconds >= 0 { positionMs = Int64(min(seconds * 1000, Double(Int64.max / 2))) }
        var playing = (player?.rate ?? 0) > 0
        if let sample = sample, let token = sample.subscription {
            let failed = !token.valid || token.failed
            let current = failed ? sample.lastPosition : token.positionMs
            if current >= 0 { positionMs = current }
            playing = failed ? sample.wasPlaying : token.playing
        }
        return ["id": id, "sourceGeneration": generation, "attempt": attempt,
                "engine": wantsSample ? "sampleBuffer" : "avPlayer",
                "positionMs": positionMs, "playing": playing, "reason": reason]
    }
    private func send(_ method: String, reason: String = "", active: Bool? = nil) {
        var data = stoppingData ?? payload(reason: reason)
        data["reason"] = reason
        if let active = active { data["active"] = active }
        channel.invokeMethod(method, arguments: data)
    }
    private func completeSample(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, wantsSample, state != .restoring, !sampleCompleted else { return }
        sampleCompleted = true
        if state == .active {
            state = .restoring
            pip?.stopPictureInPicture()
        } else {
            // A short clip can end while the system is still starting PiP.
            send("completed", reason: "completed")
            enterReply?.send("sampleBuffer")
            enterReply = nil
            cleanup()
        }
    }
    private func fail(_ code: String) {
        guard state != .idle else { return }
        if wantsSample && canFallback && code != "PIP_DECODE_FAILED" &&
            (state == .preparing || state == .starting) {
            // Dart pauses Fijk only after our layer and subscription are gone.
            let reply = enterReply
            enterReply = nil
            cleanup()
            reply?.fail(NativeFailure("PIP_USE_AVPLAYER"))
            return
        }
        send("error", reason: code)
        enterReply?.fail(NativeFailure(code)); enterReply = nil
        cleanup()
    }
    private func cleanup() {
        epoch += 1
        let starting = state == .starting
        state = .idle
        timeout?.cancel(); timeout = nil
        observations.forEach { $0.invalidate() }; observations.removeAll()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }; notifications.removeAll()
        pip?.delegate = nil
        if starting || pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        pip = nil
        sample?.stop()
        sample = nil
        wantsSample = false
        sampleCompleted = false
        canFallback = false
        player?.pause(); player?.replaceCurrentItem(with: nil)
        layer?.player = nil; layer?.removeFromSuperlayer(); layer = nil
        host?.removeFromSuperview(); host = nil
        player = nil; item = nil
        factory?.invalidate(); factory = nil
        restoreRequested = false; seekComplete = false; seeking = false; stoppingData = nil
        // The shared audio session belongs to the app; Fijk resumes using it.
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip, state == .starting else { return }
        state = .active
        timeout?.cancel(); timeout = nil
        send("state", active: true)
        if attempt == 0 {
            enterReply?.send(true)
        } else {
            enterReply?.send(wantsSample ? "sampleBuffer" : "avPlayer")
        }
        enterReply = nil
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard pictureInPictureController === pip else { return }
        fail("PIP_START_FAILED")
    }
    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        if state == .starting { fail("PIP_START_FAILED"); return }
        if state == .active && sample?.subscription?.finished == true { sampleCompleted = true }
        if !wantsSample { stoppingData = payload() }
        state = .restoring
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        if state == .starting { fail("PIP_START_FAILED"); return }
        let reason = sampleCompleted ? "completed" : (restoreRequested ? "restore" : "closed")
        send(reason, reason: reason)
        enterReply?.fail(NativeFailure("CANCELLED")); enterReply = nil
        cleanup()
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard pictureInPictureController === pip else { completionHandler(false); return }
        state = .restoring
        restoreRequested = true
        // Flutter's original route remains mounted underneath the visible host.
        completionHandler(controller?.view.window != nil)
    }
}
