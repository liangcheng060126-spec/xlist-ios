import Foundation
import UIKit
import AVFoundation
import AVKit
import Flutter
import CoreImage
import Accelerate
import CoreMedia
import CoreVideo

private final class PipHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.sublayers?.forEach { $0.frame = bounds }
    }
}

@available(iOS 15.0, *)
private final class SamplePipHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

private func frameBucket(_ count: Int64) -> String {
    switch count {
    case 0: return "zero"
    case 1...5: return "low"
    case 6...30: return "medium"
    case 31...: return "high"
    default: return "unknown"
    }
}

private func captureProtection(_ displayLayer: AVSampleBufferDisplayLayer) -> (preventsCapture: String, outputObscured: String) {
    var preventsCapture = "unknown"
    if #available(iOS 13.0, *) {
        preventsCapture = displayLayer.preventsCapture ? "yes" : "no"
    }
    var outputObscured = "unavailable"
    if #available(iOS 14.5, *) {
        outputObscured = displayLayer.isOutputObscuredDueToInsufficientExternalProtection ? "yes" : "no"
    }
    return (preventsCapture, outputObscured)
}

@available(iOS 15.0, *)
private struct PipPixelStats {
    var alpha = "unavailable"
    var luma = "unavailable"

    init(_ frame: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        self = PipPixelStats(locked: frame)
    }

    init(locked frame: CVPixelBuffer) {
        let type = CVPixelBufferGetPixelFormatType(frame)
        let packed = type == kCVPixelFormatType_32BGRA
        let tenBit = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                     type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        guard packed || tenBit || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              packed || CVPixelBufferGetPlaneCount(frame) > 0 else { return }
        let base = packed ? CVPixelBufferGetBaseAddress(frame) : CVPixelBufferGetBaseAddressOfPlane(frame, 0)
        let width = packed ? CVPixelBufferGetWidth(frame) : CVPixelBufferGetWidthOfPlane(frame, 0)
        let height = packed ? CVPixelBufferGetHeight(frame) : CVPixelBufferGetHeightOfPlane(frame, 0)
        let stride = packed ? CVPixelBufferGetBytesPerRow(frame) : CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let bytes = packed ? 4 : (tenBit ? 2 : 1)
        guard let data = base?.assumingMemoryBound(to: UInt8.self),
              width > 0, height > 0, width <= stride / bytes else { return }
        var opaque = true
        var transparent = true
        var dark = true
        for row in 0..<5 {
            let y = row * (height - 1) / 4
            for column in 0..<5 {
                let x = column * (width - 1) / 4
                let pixel = data.advanced(by: y * stride + x * bytes)
                if packed {
                    opaque = opaque && pixel[3] >= 250
                    transparent = transparent && pixel[3] <= 5
                    let brightness = 0.299 * Double(pixel[2]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[0])
                    dark = dark && brightness <= 16
                } else {
                    // x420 and xf20 store the ten significant bits at the top of each little-endian word.
                    dark = dark && pixel[tenBit ? 1 : 0] <= 20
                }
            }
        }
        if packed { alpha = opaque ? "opaque" : (transparent ? "zero" : "mixed") }
        luma = dark ? "nearBlack" : "nonBlack"
    }

    static func format(_ frame: CVPixelBuffer) -> String {
        switch CVPixelBufferGetPixelFormatType(frame) {
        case kCVPixelFormatType_32BGRA: return "bgra"
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return "420v"
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return "420f"
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: return "x420"
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: return "xf20"
        default: return "other"
        }
    }
}

// The decoder coalesces pending frames until completion, including the
// legacy main-thread enqueue. Publish the renderer before opening the gate.
@available(iOS 15.0, *)
private final class PipFramePump: NSObject, FijkPipFrameConsumer {
    struct State {
        var generation = 0
        var armed = false
        var rotation = 0
        var playing = false
        var seeking = false
        var cancelled = false
        var fallbackPosition: Int64 = 0
        var lastPts = CMTime.invalid
        var firstPts = "unknown"
        var firstFrameKind = "none"
        var framePath = "unknown"
        var pixelFormat = "unknown"
        var surface = "unknown"
        var dropReason = "none"
        var lastEnqueuedFrame: CFTimeInterval = 0
        var lastSnapshot: CFTimeInterval = 0
        var lastLive: CFTimeInterval = 0
        var healthySince: CFTimeInterval = 0
        var enqueueCount: Int64 = 0
        var snapshotCount: Int64 = 0
        var conversionFailures = 0
        var faultPosted = false
        var firstPixels: PipPixelStats?
        var latestPixels: PipPixelStats?
    }

    let deliveryQueue = DispatchQueue(label: "io.xlist.pip.frames", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private var renderer: AVQueuedSampleBufferRendering?
    private let clock: CMTimebase
    private let firstFrame: (Int) -> Void
    private let fault: (Int) -> Void
    private let playbackChanged: () -> Void
    // Only the serial delivery queue touches these objects.
    private let converter = PipFrameConverter()
    private var format: CMVideoFormatDescription?
    private var formatGeneration = -1

    init(clock: CMTimebase, firstFrame: @escaping (Int) -> Void,
         fault: @escaping (Int) -> Void, playbackChanged: @escaping () -> Void) {
        self.clock = clock
        self.firstFrame = firstFrame
        self.fault = fault
        self.playbackChanged = playbackChanged
        super.init()
    }

    var snapshot: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func bind(_ renderer: AVQueuedSampleBufferRendering) {
        self.renderer = renderer
    }

    func arm() {
        lock.lock()
        state.armed = renderer != nil && !state.cancelled && !state.seeking
        lock.unlock()
    }

    func updatePosition(_ position: Int64) {
        lock.lock()
        state.fallbackPosition = position
        lock.unlock()
    }

    func updatePipRotation(_ rotation: Int, playing: Bool, seeking: Bool) {
        lock.lock()
        let changed = state.rotation != rotation || state.seeking != seeking || state.playing != playing
        if state.rotation != rotation || state.seeking != seeking { state.armed = false }
        if !playing || seeking { state.healthySince = 0 }
        state.rotation = rotation
        state.playing = playing
        state.seeking = seeking
        lock.unlock()
        if changed {
            if Thread.isMainThread { playbackChanged() }
            else { DispatchQueue.main.async(execute: playbackChanged) }
        }
    }

    func invalidatePipFrames() {
        lock.lock()
        state.cancelled = true
        state.armed = false
        state.generation += 1
        state.latestPixels = nil
        lock.unlock()
    }

    // Serialize flush with enqueue. Keep the next generation gated until
    // the playback adapter anchors the clock and installs its observers.
    func flush() {
        lock.lock()
        state.armed = false
        state.generation += 1
        state.lastEnqueuedFrame = 0
        state.lastSnapshot = 0
        state.lastLive = 0
        state.healthySince = 0
        state.lastPts = .invalid
        state.firstPts = "unknown"
        state.firstFrameKind = "none"
        state.firstPixels = nil
        state.framePath = "unknown"
        state.pixelFormat = "unknown"
        state.surface = "unknown"
        state.faultPosted = false
        state.conversionFailures = 0
        state.dropReason = "none"
        state.latestPixels = nil
        lock.unlock()
        renderer?.flush()
    }

    var status: AVQueuedSampleBufferRenderingStatus {
        if #available(iOS 17.0, *), let video = renderer as? AVSampleBufferVideoRenderer {
            return video.status
        }
        return (renderer as? AVSampleBufferDisplayLayer)?.status ?? .unknown
    }

    var requiresFlush: Bool {
        if #available(iOS 17.0, *), let video = renderer as? AVSampleBufferVideoRenderer {
            return video.requiresFlushToResumeDecoding
        }
        return (renderer as? AVSampleBufferDisplayLayer)?.requiresFlushToResumeDecoding ?? false
    }

    private func drop(_ reason: String, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == state.generation, !state.cancelled else { return }
        state.dropReason = reason
        if reason == "conversion" || reason == "poolBusy" {
            state.conversionFailures = reason == "conversion" ? state.conversionFailures + 1 : 0
            state.healthySince = 0
        }
    }

    private func accepts(_ input: State) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !state.cancelled else { return false }
        guard state.armed else {
            state.dropReason = state.seeking ? "seeking" : "gated"
            return false
        }
        guard input.generation == state.generation else {
            state.dropReason = "stale"
            return false
        }
        return true
    }

    private func rendererAvailable(_ input: State) -> Bool {
        if requiresFlush || status == .failed {
            lock.lock()
            defer { lock.unlock() }
            if input.generation == state.generation && !state.cancelled && !state.faultPosted {
                state.faultPosted = true
                DispatchQueue.main.async { [weak self] in self?.fault(input.generation) }
            }
            return false
        }
        guard renderer?.isReadyForMoreMediaData == true else {
            drop("backpressure", generation: input.generation)
            return false
        }
        return true
    }

    func consumePipFrame(_ frame: CVPixelBuffer, snapshot replay: Bool, completion: @escaping () -> Void) {
        lock.lock()
        if replay {
            state.lastSnapshot = CACurrentMediaTime()
            state.snapshotCount += 1
        }
        let input = state
        if !input.armed { state.dropReason = input.seeking ? "seeking" : "gated" }
        lock.unlock()
        guard input.armed, !input.cancelled else { completion(); return }
        if #available(iOS 17.0, *) {
            guard rendererAvailable(input) else { completion(); return }
        }
        if formatGeneration != input.generation {
            format = nil
            formatGeneration = input.generation
        }
        let path = PipFrameConverter.path(frame, rotation: input.rotation)
        guard let output = converter.convert(frame, path: path, rotation: input.rotation) else {
            drop(converter.poolBusy ? "poolBusy" : "conversion", generation: input.generation)
            completion()
            return
        }
        guard let sample = makeSample(output.image, input: input) else {
            if accepts(input) { drop("conversion", generation: input.generation) }
            completion()
            return
        }
        if #available(iOS 17.0, *) {
            defer { completion() }
            enqueue(sample, output: output, input: input, replay: replay)
        } else {
            DispatchQueue.main.async { [weak self] in
                defer { completion() }
                self?.enqueue(sample, output: output, input: input, replay: replay)
            }
        }
    }

    private func enqueue(_ sample: CMSampleBuffer, output: PipFrameConverter.Output, input: State, replay: Bool) {
        guard accepts(input), rendererAvailable(input), let renderer = renderer else { return }
        lock.lock()
        defer { lock.unlock() }
        guard state.armed, !state.cancelled, input.generation == state.generation else {
            state.dropReason = state.armed ? "stale" : "gated"
            return
        }
        renderer.enqueue(sample)
        let now = CACurrentMediaTime()
        state.lastPts = CMSampleBufferGetPresentationTimeStamp(sample)
        if state.lastEnqueuedFrame == 0 {
            state.firstPts = state.lastPts.isNumeric ? (state.lastPts.seconds > 0 ? "positive" : "zero") : "invalid"
            state.firstFrameKind = replay ? "snapshot" : "live"
            state.firstPixels = output.pixels
            DispatchQueue.main.async { [weak self] in self?.firstFrame(input.generation) }
        }
        state.latestPixels = output.pixels
        state.conversionFailures = 0
        state.faultPosted = false
        state.lastEnqueuedFrame = now
        state.enqueueCount += 1
        state.framePath = output.path.rawValue
        state.pixelFormat = PipPixelStats.format(output.image)
        state.surface = "copied"
        if !replay && input.playing && state.playing {
            if state.healthySince == 0 || now - state.lastLive > 1 { state.healthySince = now }
            state.lastLive = now
        }
    }

    private func makeSample(_ image: CVPixelBuffer, input: State) -> CMSampleBuffer? {
        guard accepts(input) else { return nil }
        if format.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: image) }) != true {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                                formatDescriptionOut: &format) == noErr else { return nil }
        }
        guard let description = format else { return nil }
        let nowPts = CMTimebaseGetTime(clock)
        let rate = CMTimebaseGetRate(clock)
        var pts = nowPts.isNumeric && nowPts.seconds >= 0 ? nowPts : CMTime(value: input.fallbackPosition, timescale: 1000)
        if rate.isFinite && rate > 0 {
            // Leave ~35ms cushion so app-switcher CPU spikes do not make
            // enqueued frames arrive past due on AVSampleBufferVideoRenderer.
            let leadMs = Int64((35.0 * max(1.0, min(rate, 2.5))).rounded())
            let ahead = CMTimeAdd(pts, CMTime(value: leadMs, timescale: 1000))
            if ahead.isNumeric { pts = ahead }
        }
        if input.lastPts.isNumeric {
            let step = rate == 0 ? CMTime.zero : CMTime(value: 1, timescale: 1000)
            let minimum = CMTimeAdd(input.lastPts, step)
            guard minimum.isNumeric else { return nil }
            if CMTimeCompare(pts, minimum) < 0 { pts = minimum }
        }
        guard pts.isNumeric else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                  formatDescription: description, sampleTiming: &timing, sampleBufferOut: &result) == noErr else { return nil }
        return result
    }
}

// Only this adapter knows about the iOS 15 content source. Its controller is
// owned by the bridge, and the subscription holds its consumer weakly.
@available(iOS 15.0, *)
private final class SamplePipPlayback: NSObject, SamplePlayback,
                                       AVPictureInPictureSampleBufferPlaybackDelegate {
    private let displayLayer: AVSampleBufferDisplayLayer
    private weak var pip: AVPictureInPictureController?
    private(set) var subscription: FijkPipSubscription?
    private(set) var wasPlaying = false
    private(set) var lastPosition: Int64 = 0
    private var onReady: (() -> Void)?
    private var onCompleted: (() -> Void)?
    private var onFailure: ((String) -> Void)?
    private var onDiagnostic: ((String, String, String) -> Void)?
    private var timebase: CMTimebase?
    private var observers: [NSObjectProtocol] = []
    private var audioObserver: NSObjectProtocol?
    private var monitor: Timer?
    private var pump: PipFramePump?
    private var recovery: DispatchWorkItem?
    private var recoveryCount = 0
    private var interrupted = false
    private var active = false
    private var monitoringSince = CACurrentMediaTime()
    private var rendererSince = CACurrentMediaTime()
    private var lastDuration: Int64 = -1
    private var lastRate: Double = -1
    private var appliedClockRate: Double = -1
    private var lastRotation = 0
    private var wasSeeking = false
    private var lastObservedPos: Int64?
    private var lastObservedPosTime: CFTimeInterval = 0
    private var clockSetResult = "unknown"
    private var clockAnchored = false
    private var positionState = "unknown"
    private var clockState = "unknown"
    private var previousClock = Double.nan
    private var previousPosition: Int64?
    private var clockStallSince: CFTimeInterval?
    private var retriedClock = false
    private var displayReadyGeneration: Int?
    private var renderSize: CMVideoDimensions?
    private var announcedReady = false
    private var displayMissingSince: CFTimeInterval?
    private var noDisplayProgressSince: CFTimeInterval?
    private var reportedSource: Int64 = 0
    private var reportedEnqueues: Int64 = 0
    private var reportedSnapshots: Int64 = 0

    private struct Metrics {
        let time: CFTimeInterval
        let source: Int64
        let enqueued: Int64
        let total: Int
        let dropped: Int
        let corrupted: Int
    }
    private var metricsEpoch = 0
    private var metricsPending = false
    private var nextMetricsTime: CFTimeInterval = 0
    private var lastMetrics: Metrics?
    private var perfDisplayed = "unavailable"
    private var perfDropped = "unavailable"

    init(host: SamplePipHostView) {
        displayLayer = host.displayLayer
        super.init()
    }

    var hasEnqueued: Bool { (pump?.snapshot.lastEnqueuedFrame ?? 0) > 0 }

    private var displayReady: String {
        if #available(iOS 17.4, *) { return displayLayer.isReadyForDisplay ? "yes" : "no" }
        return "unavailable"
    }

    private var pipRenderSize: String {
        guard let renderSize = renderSize else { return "unknown" }
        guard renderSize.width > 0, renderSize.height > 0 else { return "zero" }
        switch max(renderSize.width, renderSize.height) {
        case ..<400: return "small"
        case 400...900: return "medium"
        default: return "large"
        }
    }

    var ready: Bool {
        guard let pump = pump, subscription?.valid == true, clockAnchored else { return false }
        let stats = pump.snapshot
        return displayReadyGeneration == stats.generation && stats.armed && stats.lastEnqueuedFrame > 0 &&
            displayReady != "no" && pump.status != .failed && !pump.requiresFlush
    }

    func attach(playerId: Int, host: SamplePipHostView, ready: @escaping () -> Void,
                completed: @escaping () -> Void, diagnostic: @escaping (String, String, String) -> Void,
                failure: @escaping (String) -> Void) throws -> AVPictureInPictureController {
        guard host.window != nil, host.bounds.width >= 2, host.bounds.height >= 2 else {
            throw NativeFailure("PIP_START_FAILED")
        }
        displayLayer.videoGravity = .resizeAspect
        onReady = ready
        onCompleted = completed
        onDiagnostic = diagnostic
        onFailure = failure
        guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                              timebaseOut: &timebase) == noErr, let clock = timebase else {
            throw NativeFailure("DECODE_FAILED")
        }
        displayLayer.controlTimebase = clock
        let pump = PipFramePump(clock: clock, firstFrame: { [weak self] generation in
            self?.refreshReady(generation)
        }, fault: { [weak self] generation in
            guard let self = self, let pump = self.pump, pump.snapshot.generation == generation,
                  pump.snapshot.faultPosted else { return }
            self.scheduleRecovery(reason: pump.requiresFlush ? "requires_flush" : "decode_failed")
        }, playbackChanged: { [weak self] in
            self?.synchronize(force: true)
        })
        self.pump = pump
        guard let token = FijkPlugin.subscribePip(playerId: playerId, consumer: pump) else {
            throw NativeFailure("NO_VIDEO_TRACK")
        }
        subscription = token
        lastRotation = token.rotation
        wasSeeking = token.seeking
        synchronize(force: true)
        guard clockAnchored else { throw NativeFailure("PIP_CLOCK_STALLED") }

        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        pip = controller
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        if #available(iOS 17.0, *) {
            pump.bind(displayLayer.sampleBufferRenderer)
        } else {
            pump.bind(displayLayer)
        }
        observeRenderer(generation: pump.snapshot.generation)
        audioObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
                guard let self = self, let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber else { return }
                self.interrupted = kind.uintValue == AVAudioSession.InterruptionType.began.rawValue
                self.resetMonitoring()
                if !self.interrupted {
                    let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
                    let shouldResume = (options & AVAudioSession.InterruptionOptions.shouldResume.rawValue) != 0
                    try? AVAudioSession.sharedInstance().setActive(true)
                    if shouldResume && self.wasPlaying { self.subscription?.start() }
                    self.subscription?.requestCurrentFrame()
                }
                self.synchronize(force: true)
            }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
        token.suppressTexture(false)
        pump.arm()
        token.requestCurrentFrame()
        return controller
    }

    private func observeRenderer(generation: Int) {
        let center = NotificationCenter.default
        let object: AnyObject
        let flush: Notification.Name
        let failed: Notification.Name
        if #available(iOS 17.0, *) {
            object = displayLayer.sampleBufferRenderer
            flush = AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification
            failed = AVSampleBufferVideoRenderer.didFailToDecodeNotification
        } else {
            object = displayLayer
            flush = .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange
            failed = .AVSampleBufferDisplayLayerFailedToDecode
        }
        for name in [flush, failed] {
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, let pump = self.pump, pump.snapshot.generation == generation,
                          name == failed || pump.requiresFlush else { return }
                    self.scheduleRecovery(reason: name == failed ? "decode_failed" : "requires_flush")
                }
            })
        }
        if #available(iOS 17.4, *) {
            // readyForDisplay is notification-only. Never synchronously enter
            // the pump from an AVFoundation callback during enqueue.
            observers.append(center.addObserver(forName: .AVSampleBufferDisplayLayerReadyForDisplayDidChange,
                object: displayLayer, queue: nil) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.refreshReady(generation) }
                })
        }
    }

    private func refreshReady(_ generation: Int) {
        guard let pump = pump, subscription?.valid == true else { return }
        let stats = pump.snapshot
        guard stats.generation == generation else { return }
        guard stats.armed, stats.lastEnqueuedFrame > 0, clockAnchored,
              displayReady != "no", pump.status != .failed, !pump.requiresFlush else {
            if displayReadyGeneration != nil {
                displayReadyGeneration = nil
                pip?.canStartPictureInPictureAutomaticallyFromInline = false
                pip?.invalidatePlaybackState()
            }
            return
        }
        guard displayReadyGeneration != generation else { return }
        displayReadyGeneration = generation
        displayMissingSince = nil
        if !announcedReady {
            announcedReady = true
            onDiagnostic?("pip_display_ready", "display_ready", "display_ready")
        }
        pip?.invalidatePlaybackState()
        onReady?()
    }

    private func flushTimeline(_ pump: PipFramePump) {
        pip?.canStartPictureInPictureAutomaticallyFromInline = false
        displayReadyGeneration = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        pump.flush()
        rendererSince = CACurrentMediaTime()
        displayMissingSince = nil
        lastObservedPos = nil
        lastObservedPosTime = 0
        appliedClockRate = -1
        resetMetrics()
        observeRenderer(generation: pump.snapshot.generation)
    }

    private func scheduleRecovery(reason: String) {
        guard monitor?.isValid == true, recovery == nil, !interrupted, let token = subscription, token.valid, !token.seeking,
              let pump = pump else { return }
        let delays = [100, 250, 500]
        guard recoveryCount < delays.count else {
            switch reason {
            case "display_stalled": onFailure?("PIP_DISPLAY_STALLED")
            case "renderer_stalled": onFailure?("PIP_RENDERER_STALLED")
            default: onFailure?("PIP_RENDER_FAILED")
            }
            return
        }
        let delay = delays[recoveryCount]
        recoveryCount += 1
        onDiagnostic?("pip_recovery", reason, "recovery")
        flushTimeline(pump)
        let generation = pump.snapshot.generation
        let retry = DispatchWorkItem { [weak self] in
            guard let self = self, let pump = self.pump, pump.snapshot.generation == generation,
                  self.subscription?.valid == true else { return }
            self.synchronize(force: true, reanchor: true)
            self.recovery = nil
            if pump.requiresFlush || pump.status == .failed {
                self.scheduleRecovery(reason: pump.requiresFlush ? "requires_flush" : "decode_failed")
            } else if self.clockAnchored {
                pump.arm()
                self.subscription?.requestCurrentFrame()
            }
        }
        recovery = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: retry)
    }

    func setActive(_ value: Bool) {
        active = value
        if value {
            resetMonitoring()
            synchronize(force: true)
        } else {
            monitor?.invalidate()
            recovery?.cancel()
            recovery = nil
        }
    }

    func appTransition() {
        resetMonitoring()
        synchronize(force: true)
    }

    private func resetMonitoring() {
        monitoringSince = CACurrentMediaTime()
        previousPosition = nil
        lastObservedPos = nil
        lastObservedPosTime = 0
        previousClock = .nan
        clockStallSince = nil
        retriedClock = false
        displayMissingSince = nil
        resetMetrics()
    }

    private func resetMetrics() {
        metricsEpoch += 1
        metricsPending = false
        nextMetricsTime = 0
        lastMetrics = nil
        noDisplayProgressSince = nil
        perfDisplayed = "unavailable"
        perfDropped = "unavailable"
    }

    // Compare counters over the same interval. A nil result means the
    // renderer has no metrics and must never be counted as zero displays.
    private func pollMetrics(_ now: CFTimeInterval, token: FijkPipSubscription, stats: PipFramePump.State) {
        guard !metricsPending, now >= nextMetricsTime else { return }
        if #available(iOS 17.4, *) {
            metricsPending = true
            nextMetricsTime = now + 1
            let epoch = metricsEpoch
            let source = token.sourceFrameCount
            displayLayer.sampleBufferRenderer.loadVideoPerformanceMetrics(completionHandler: { [weak self] metrics in
                let total = metrics?.totalNumberOfFrames
                let dropped = metrics?.numberOfDroppedFrames
                let corrupted = metrics?.numberOfCorruptedFrames
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.metricsEpoch == epoch,
                          self.pump?.snapshot.generation == stats.generation else { return }
                    self.metricsPending = false
                    guard let total = total, let dropped = dropped, let corrupted = corrupted else {
                        self.lastMetrics = nil
                        self.noDisplayProgressSince = nil
                        self.perfDisplayed = "unavailable"
                        self.perfDropped = "unavailable"
                        return
                    }
                    let current = Metrics(time: now, source: source, enqueued: stats.enqueueCount,
                                          total: total, dropped: dropped, corrupted: corrupted)
                    self.recordMetrics(current)
                }
            })
        }
    }

    private func recordMetrics(_ current: Metrics) {
        defer { lastMetrics = current }
        // A renderer reset can restart any cumulative counter. Corruption
        // does not necessarily imply a drop, so only use it to detect resets.
        guard let old = lastMetrics, current.total >= old.total, current.dropped >= old.dropped,
              current.corrupted >= old.corrupted else {
            perfDisplayed = "unknown"
            perfDropped = "unknown"
            noDisplayProgressSince = nil
            return
        }
        let dropped = current.dropped - old.dropped
        let displayed = max(0, current.total - old.total - dropped)
        perfDropped = frameBucket(Int64(dropped))
        perfDisplayed = frameBucket(Int64(displayed))
        if current.source > old.source && current.enqueued > old.enqueued && displayed == 0 {
            if noDisplayProgressSince == nil { noDisplayProgressSince = old.time }
        } else {
            noDisplayProgressSince = nil
        }
    }

    private func tick() {
        guard let token = subscription, let pump = pump, let clock = timebase else { return }
        guard token.valid else { onFailure?("PIP_SUBSCRIPTION_LOST"); return }
        if token.failed { onFailure?("PIP_DECODE_FAILED"); return }
        if token.finished {
            monitor?.invalidate()
            onCompleted?()
            return
        }
        let now = CACurrentMediaTime()
        let tracking = token.playing && !token.buffering && !token.seeking && !interrupted
        if !tracking {
            monitoringSince = now
            if previousPosition != nil { resetMonitoring() }
            if token.buffering { displayMissingSince = nil }
        } else if !checkClock(now, position: token.positionMs, clock: clock) {
            return
        }
        synchronize()
        // Compare the next reading against the post-correction clock, so
        // setting the time by hand cannot disguise a stopped timebase.
        previousClock = CMTimebaseGetTime(clock).seconds
        guard !interrupted, recovery == nil, !token.seeking else { return }
        let stats = pump.snapshot
        if pump.requiresFlush || pump.status == .failed || stats.faultPosted {
            scheduleRecovery(reason: pump.requiresFlush ? "requires_flush" : "decode_failed")
            return
        }
        if stats.conversionFailures >= 3 { onFailure?("PIP_CONVERSION_FAILED"); return }
        refreshReady(stats.generation)
        if !ready && now - stats.lastSnapshot >= 0.4 { token.requestCurrentFrame() }
        if tracking && now - max(monitoringSince, token.lastSourceFrame) > 8 {
            onFailure?("PIP_SOURCE_STALLED")
            return
        }
        if tracking && now - max(monitoringSince, rendererSince, stats.lastEnqueuedFrame) > 8 {
            scheduleRecovery(reason: "renderer_stalled")
            return
        }
        if #available(iOS 17.4, *), active, !token.buffering {
            if tracking { pollMetrics(now, token: token, stats: stats) }
            if !displayLayer.isReadyForDisplay {
                if displayMissingSince == nil { displayMissingSince = now }
            } else {
                displayMissingSince = nil
            }
            let missing = displayMissingSince.map { now - $0 > 2 } ?? false
            let stalled = noDisplayProgressSince.map { start in
                guard let last = lastMetrics else { return false }
                return last.time - start >= 6
            } ?? false
            if missing || stalled {
                scheduleRecovery(reason: "display_stalled")
                return
            }
        }
        // Live enqueues alone do not prove a display recovery.
        if tracking, ready, noDisplayProgressSince == nil, stats.healthySince > 0,
           stats.lastLive - stats.healthySince >= 8, now - stats.lastLive < 1 {
            recoveryCount = 0
        }
    }

    private func checkClock(_ now: CFTimeInterval, position: Int64, clock: CMTimebase) -> Bool {
        let seconds = CMTimebaseGetTime(clock).seconds
        let advancing = previousPosition.map { position > $0 } ?? false
        if advancing { positionState = "advancing" }
        else if position <= 0 { positionState = "zero" }
        else { positionState = previousPosition == nil ? "positive" : "stalled" }
        previousPosition = position
        if !seconds.isFinite { clockState = "invalid" }
        else if !previousClock.isFinite { clockState = "unknown" }
        else if seconds > previousClock { clockState = "advancing" }
        else { clockState = seconds == 0 ? "zero" : "stalled" }
        guard advancing, clockSetResult == "failed" || !seconds.isFinite || seconds <= previousClock else {
            clockStallSince = nil
            retriedClock = false
            return true
        }
        let start = clockStallSince ?? now
        clockStallSince = start
        if !retriedClock && now - start >= 3 {
            retriedClock = true
            onDiagnostic?("pip_recovery", "clock_stalled", "recovery")
            synchronize(force: true, reanchor: true)
        } else if retriedClock && now - start >= 6 {
            onFailure?("PIP_CLOCK_STALLED")
            return false
        }
        return true
    }

    private func synchronize(force: Bool = false, reanchor: Bool = false) {
        guard let token = subscription, token.valid, let clock = timebase, let pump = pump else { return }
        let duration = token.durationMs
        let position = max(0, token.positionMs)
        lastPosition = position
        pump.updatePosition(position)
        let current = CMTime(value: duration > 0 ? min(position, duration) : position, timescale: 1000)
        let rate = token.playing && !token.buffering && !token.seeking && !interrupted ? token.speed : 0
        let changed = lastRate != rate || lastDuration != duration || wasPlaying != token.playing
        let clockTime = CMTimebaseGetTime(clock)
        let drift = abs(clockTime.seconds - current.seconds)
        let now = CACurrentMediaTime()
        var largeJump = false
        if position > 0 {
            if let previous = lastObservedPos, previous > 0, lastObservedPosTime > 0, rate > 0 {
                let expected = Double(previous) / 1000.0 + max(0, now - lastObservedPosTime) * rate
                let actual = Double(position) / 1000.0
                if abs(actual - expected) > 4.0 { largeJump = true }
            }
            lastObservedPos = position
            lastObservedPosTime = now
        }
        let lastPts = pump.snapshot.lastPts
        let shouldReanchor = reanchor || !clockAnchored || !drift.isFinite
        // Flush only on explicit seek/rotation, backward re-anchor, or genuine
        // multi-second timeline jumps—never on temporary position==0 or app-switch drift.
        let backwardReanchor = shouldReanchor && ((clockTime.isNumeric && CMTimeCompare(current, clockTime) < 0) ||
            (lastPts.isNumeric && CMTimeCompare(current, lastPts) < 0))
        let seekChanged = wasSeeking != token.seeking
        let reset = pip != nil && (seekChanged || lastRotation != token.rotation ||
            ((backwardReanchor || (largeJump && clockAnchored)) && recovery == nil && !token.seeking))
        if reset {
            recovery?.cancel()
            recovery = nil
            flushTimeline(pump)
            if seekChanged { resetMonitoring() }
        }
        wasSeeking = token.seeking
        lastRotation = token.rotation
        let needsTimeAnchor = reset || shouldReanchor
        // Gently nudge playback rate (+/-3%) to close progress-bar drift without
        // flushing the renderer or dropping frames during background app switches.
        var targetRate = rate
        if rate > 0 && position > 0 && clockAnchored && !needsTimeAnchor && drift.isFinite {
            let signedDrift = current.seconds - clockTime.seconds
            if signedDrift > 0.5 {
                targetRate = rate * 1.03
            } else if signedDrift < -0.5 {
                targetRate = rate * 0.97
            } else if !changed && abs(signedDrift) > 0.2 && appliedClockRate > 0 && abs(appliedClockRate - rate) > 0.001 {
                targetRate = appliedClockRate
            }
        }
        let rateChanged = abs(appliedClockRate - targetRate) > 0.001
        guard force || needsTimeAnchor || changed || rateChanged else { return }
        let rateResult = CMTimebaseSetRate(clock, rate: targetRate)
        let timeResult: OSStatus = needsTimeAnchor ? CMTimebaseSetTime(clock, time: current) : OSStatus(noErr)
        clockAnchored = timeResult == noErr && rateResult == noErr
        clockSetResult = clockAnchored ? "ok" : "failed"
        wasPlaying = token.playing
        lastRate = rate
        appliedClockRate = rateResult == noErr ? targetRate : -1
        lastDuration = duration
        if pip != nil, clockAnchored, !token.seeking, recovery == nil, !pump.snapshot.armed {
            pump.arm()
            token.requestCurrentFrame()
        }
        if force || needsTimeAnchor || changed { pip?.invalidatePlaybackState() }
    }

    func diagnostics(checkpoint: String) -> [String: String] {
        guard let pump = pump, let clock = timebase else { return [:] }
        let stats = pump.snapshot
        let source = subscription?.sourceFrameCount ?? 0
        let renderer: String
        if #available(iOS 17.0, *) { renderer = "videoRenderer" } else { renderer = "layer" }
        let status: String
        switch pump.status {
        case .rendering: status = "rendering"
        case .failed: status = "failed"
        default: status = "unknown"
        }
        let playback: String
        if subscription?.seeking == true { playback = "seeking" }
        else if subscription?.buffering == true { playback = "buffering" }
        else if let token = subscription { playback = token.playing ? "playing" : "paused" }
        else { playback = "unknown" }
        let rate = CMTimebaseGetEffectiveRate(clock)
        var displayedBuffer = "unavailable"
        var displayedLuma = "unavailable"
        var displayedFormat = "unavailable"
        if #available(iOS 17.4, *) {
            if rate != 0 {
                displayedBuffer = "rateNonZero"
            } else if let displayed = displayLayer.sampleBufferRenderer.displayedPixelBuffer() {
                displayedBuffer = "yes"
                displayedLuma = PipPixelStats(displayed).luma
                displayedFormat = PipPixelStats.format(displayed)
            } else {
                displayedBuffer = "no"
            }
        }
        let protection = captureProtection(displayLayer)
        let effectiveRate: String
        if !rate.isFinite || rate < 0 { effectiveRate = "invalid" }
        else if rate == 0 { effectiveRate = "zero" }
        else if rate == 1 { effectiveRate = "normal" }
        else { effectiveRate = rate < 1 ? "slow" : "fast" }
        let seconds = CMTimebaseGetTime(clock).seconds
        let drift = abs(seconds - Double(lastPosition) / 1000)
        let clockDrift: String
        if !drift.isFinite { clockDrift = "unknown" }
        else if drift < 0.1 { clockDrift = "lt100ms" }
        else if drift < 0.35 { clockDrift = "lt350ms" }
        else { clockDrift = drift < 1 ? "lt1s" : "gte1s" }
        let summary = checkpoint.hasPrefix("bg_") || checkpoint == "recovery" || checkpoint == "end"
        let pixels = summary ? stats.latestPixels : stats.firstPixels
        let result: [String: String] = [
            "renderer": renderer, "rendererStatus": status, "requiresFlush": pump.requiresFlush ? "yes" : "no",
            "framePath": stats.framePath, "firstFrameKind": stats.firstFrameKind, "firstPts": stats.firstPts,
            "surface": stats.surface, "pixelFormat": stats.pixelFormat, "dropReason": stats.dropReason,
            "alphaState": pixels?.alpha ?? "unknown", "lumaState": pixels?.luma ?? "unknown",
            "clockAnchored": clockAnchored ? "yes" : "no", "clockSetResult": clockSetResult,
            "positionState": previousPosition == nil ? (lastPosition > 0 ? "positive" : "zero") : positionState,
            "clockState": seconds == 0 ? "zero" : clockState, "clockDrift": clockDrift, "effectiveRate": effectiveRate,
            "displayReady": displayReady, "playbackState": playback,
            "displayedBuffer": displayedBuffer, "displayedLuma": displayedLuma, "displayedFormat": displayedFormat,
            "preventsCapture": protection.preventsCapture, "outputObscured": protection.outputObscured,
            "pipRenderSize": pipRenderSize,
            "sourceDelta": frameBucket(source - reportedSource),
            "enqueueDelta": frameBucket(stats.enqueueCount - reportedEnqueues),
            "snapshotDelta": frameBucket(stats.snapshotCount - reportedSnapshots),
            "perfDisplayed": perfDisplayed, "perfDropped": perfDropped,
            "recoveryCount": ["0", "1", "2", "3plus"][min(recoveryCount, 3)]
        ]
        if summary || checkpoint == "display_ready" {
            reportedSource = source
            reportedEnqueues = stats.enqueueCount
            reportedSnapshots = stats.snapshotCount
        }
        return result
    }

    var healthy: Bool {
        guard let stats = pump?.snapshot, ready, recovery == nil, clockStallSince == nil,
              !interrupted, stats.conversionFailures == 0, !stats.faultPosted else { return false }
        if let token = subscription, token.playing && !token.seeking && !token.buffering {
            let now = CACurrentMediaTime()
            return now - token.lastSourceFrame <= 2 && now - stats.lastEnqueuedFrame <= 2 && noDisplayProgressSince == nil
        }
        return true
    }

    func stop() {
        monitor?.invalidate()
        monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let observer = audioObserver { NotificationCenter.default.removeObserver(observer) }
        audioObserver = nil
        onReady = nil
        onCompleted = nil
        onDiagnostic = nil
        onFailure = nil
        pip = nil
        subscription?.cancel()
        subscription = nil
        recovery?.cancel()
        recovery = nil
        pump?.flush()
        pump = nil
        displayLayer.controlTimebase = nil
        timebase = nil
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
        // Keep output dimensions locked to the source video so even-rounding
        // never changes CMVideoFormatDescription aspect ratio and triggers a
        // PiP render-size oscillation loop.
        renderSize = newRenderSize
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        guard let token = subscription, token.valid, !token.seeking, token.durationMs > 0,
              skipInterval.seconds.isFinite else { completionHandler(); return }
        let target = Double(token.positionMs) + skipInterval.seconds * 1000
        let end = min(token.durationMs, Int64.max / 2)
        let position = Int64(max(0, min(Double(end), target)))
        token.seek(toMs: position) { [weak self] in
            self?.synchronize(force: true, reanchor: true)
            self?.subscription?.requestCurrentFrame()
            completionHandler()
        }
        synchronize(force: true)
    }
}

// Only used by one subscription's serial delivery queue.
@available(iOS 15.0, *)
private final class PipFrameConverter {
    enum Path: String { case direct, copy, rotate, nv12, ciFallback }
    struct Output {
        let image: CVPixelBuffer
        let path: Path
        let pixels: PipPixelStats
    }

    private static let conversion: vImage_ARGBToYpCbCr? = {
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240,
                                           YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var info = vImage_ARGBToYpCbCr()
        let error = vImageConvert_ARGBToYpCbCr_GenerateConversion(
            kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2, &range, &info,
            kvImageARGB8888, kvImage420Yp8_CbCr8, vImage_Flags(kvImageNoFlags))
        return error == kvImageNoError ? info : nil
    }()

    private lazy var context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    // Keep the BGRA fallback separate so a busy NV12 pool retains its allocation limit.
    private var pools: [OSType: (width: Int, height: Int, pool: CVPixelBufferPool)] = [:]
    private let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary
    private var scaled = Data()
    private var workspace = Data()
    private(set) var poolBusy = false

    static func path(_ frame: CVPixelBuffer, rotation: Int) -> Path {
        switch CVPixelBufferGetPixelFormatType(frame) {
        case kCVPixelFormatType_32BGRA: return .nv12
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return rotation == 0 ? .copy : .rotate
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return rotation == 0 ? .copy : .ciFallback
        default: return .ciFallback
        }
    }

    private func allocate(width: Int, height: Int, type: OSType) -> CVPixelBuffer? {
        if pools[type]?.width != width || pools[type]?.height != height {
            var attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: type,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            if type == kCVPixelFormatType_32BGRA {
                attributes[kCVPixelBufferCGImageCompatibilityKey as String] = true
                attributes[kCVPixelBufferCGBitmapContextCompatibilityKey as String] = true
            }
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created) == kCVReturnSuccess,
                  let pool = created else { return nil }
            pools[type] = (width, height, pool)
        }
        var buffer: CVPixelBuffer?
        guard let pool = pools[type]?.pool else { return nil }
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &buffer)
        poolBusy = result == kCVReturnWouldExceedAllocationThreshold
        guard result == kCVReturnSuccess, let output = buffer,
              CVPixelBufferGetPixelFormatType(output) == type,
              CVPixelBufferGetWidth(output) == width, CVPixelBufferGetHeight(output) == height,
              CVPixelBufferGetIOSurface(output) != nil else { return nil }
        CVBufferRemoveAllAttachments(output)
        return output
    }

    func convert(_ frame: CVPixelBuffer, path: Path, rotation: Int) -> Output? {
        poolBusy = false
        let type = CVPixelBufferGetPixelFormatType(frame)
        let swap = rotation == 90 || rotation == 270
        let width = CVPixelBufferGetWidth(frame)
        let height = CVPixelBufferGetHeight(frame)
        guard width > 0, height > 0 else { return nil }
        let oriented = CGSize(width: swap ? height : width, height: swap ? width : height)
        let cap: CGFloat = path == .nv12 ? 864 : 1280
        let scale = path == .copy ? 1 : min(1, cap / max(oriented.width, oriented.height))
        if path == .nv12 {
            let evenWidth = max(2, Int((oriented.width * scale / 2).rounded()) * 2)
            let evenHeight = max(2, Int((oriented.height * scale / 2).rounded()) * 2)
            return convertBGRA(frame, width: evenWidth, height: evenHeight, rotation: rotation)
        }
        let outputWidth = max(1, Int((oriented.width * scale).rounded()))
        let outputHeight = max(1, Int((oriented.height * scale).rounded()))
        let outputType = path == .ciFallback ? kCVPixelFormatType_32BGRA : type
        guard let output = allocate(width: outputWidth, height: outputHeight, type: outputType) else { return nil }
        if path == .ciFallback {
            let orientation: Int32
            switch rotation {
            case 90: orientation = 6
            case 180: orientation = 3
            case 270: orientation = 8
            default: orientation = 1
            }
            let image = CIImage(cvPixelBuffer: frame).oriented(forExifOrientation: orientation)
            let normalized = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            context.render(normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), to: output)
            return Output(image: output, path: path, pixels: PipPixelStats(output))
        }
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        let tenBit = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                     type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        guard CVPixelBufferGetPlaneCount(frame) == 2, CVPixelBufferGetPlaneCount(output) == 2 else { return nil }
        for plane in 0..<2 {
            let bytes = (plane == 0 ? 1 : 2) * (tenBit ? 2 : 1)
            guard let src = buffer(frame, packed: false, plane: plane, bytes: bytes),
                  let dst = buffer(output, packed: false, plane: plane, bytes: bytes) else { return nil }
            if path == .copy {
                guard copy(src, into: dst, bytes: bytes) else { return nil }
            } else if !rotate(src, into: dst, bytes: bytes, degrees: rotation) {
                return nil
            }
        }
        CVBufferPropagateAttachments(frame, output)
        return Output(image: output, path: path, pixels: PipPixelStats(locked: output))
    }

    private func convertBGRA(_ frame: CVPixelBuffer, width: Int, height: Int, rotation: Int) -> Output? {
        guard CVPixelBufferGetPlaneCount(frame) == 0,
              CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let source = buffer(frame, packed: true, plane: 0, bytes: 4) else { return nil }
        let alpha = PipPixelStats(locked: frame).alpha
        let swap = rotation == 90 || rotation == 270
        let nativeWidth = Int(swap ? source.height : source.width)
        let nativeHeight = Int(swap ? source.width : source.height)
        let resize = width != nativeWidth || height != nativeHeight
        if !resize && rotation == 0 {
            if let result = nv12(source, alpha: alpha) { return result }
        } else {
            if let result = prepareBGRA(source, width: width, height: height, rotation: rotation,
                                        alpha: alpha, convertToNV12: true) { return result }
            guard resize, !poolBusy else { return nil }
        }
        // A failed scale or allocation can still leave a usable source, including a one-pixel edge.
        return prepareBGRA(source, width: nativeWidth, height: nativeHeight, rotation: rotation,
                           alpha: alpha, convertToNV12: false)
    }

    private func prepareBGRA(_ source: vImage_Buffer, width: Int, height: Int, rotation: Int,
                             alpha: String, convertToNV12: Bool) -> Output? {
        guard let output = allocate(width: width, height: height, type: kCVPixelFormatType_32BGRA),
              CVPixelBufferGetPlaneCount(output) == 0,
              CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let destination = buffer(output, packed: true, plane: 0, bytes: 4) else { return nil }
        if rotation != 0 {
            guard rotate(source, into: destination, bytes: 4, degrees: rotation) else { return nil }
        } else if source.width != destination.width || source.height != destination.height {
            guard scale(source, into: destination, bytes: 4) else { return nil }
        } else {
            guard copy(source, into: destination, bytes: 4) else { return nil }
        }
        if convertToNV12, let result = nv12(destination, alpha: alpha) { return result }

        // The transformed BGRA image is already isolated and can be enqueued if vImage fails.
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        var pixels = PipPixelStats(locked: output)
        pixels.alpha = alpha
        return Output(image: output, path: rotation == 0 ? .copy : .rotate, pixels: pixels)
    }

    private func nv12(_ source: vImage_Buffer, alpha: String) -> Output? {
        let width = Int(source.width)
        let height = Int(source.height)
        guard var info = Self.conversion, width >= 2, height >= 2, width % 2 == 0, height % 2 == 0,
              let output = allocate(width: width, height: height, type: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
              CVPixelBufferGetPlaneCount(output) == 2,
              CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard var y = buffer(output, packed: false, plane: 0, bytes: 1),
              var cbcr = buffer(output, packed: false, plane: 1, bytes: 2),
              y.width == source.width, y.height == source.height,
              cbcr.width == y.width / 2, cbcr.height == y.height / 2 else { return nil }
        var bgra = source
        let permute: [UInt8] = [3, 2, 1, 0]
        guard vImageConvert_ARGB8888To420Yp8_CbCr8(&bgra, &y, &cbcr, &info, permute,
                                                   vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        var pixels = PipPixelStats(locked: output)
        pixels.alpha = alpha
        return Output(image: output, path: .nv12, pixels: pixels)
    }

    private func buffer(_ image: CVPixelBuffer, packed: Bool, plane: Int, bytes: Int) -> vImage_Buffer? {
        let base = packed ? CVPixelBufferGetBaseAddress(image) : CVPixelBufferGetBaseAddressOfPlane(image, plane)
        let width = packed ? CVPixelBufferGetWidth(image) : CVPixelBufferGetWidthOfPlane(image, plane)
        let height = packed ? CVPixelBufferGetHeight(image) : CVPixelBufferGetHeightOfPlane(image, plane)
        let stride = packed ? CVPixelBufferGetBytesPerRow(image) : CVPixelBufferGetBytesPerRowOfPlane(image, plane)
        guard let data = base, width > 0, height > 0, width <= stride / bytes else { return nil }
        return vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
    }

    private func copy(_ src: vImage_Buffer, into dst: vImage_Buffer, bytes: Int) -> Bool {
        guard src.width == dst.width, src.height == dst.height else { return false }
        let rowSize = Int(src.width) * bytes
        for row in 0..<Int(src.height) {
            memcpy(dst.data.advanced(by: row * dst.rowBytes), src.data.advanced(by: row * src.rowBytes), rowSize)
        }
        return true
    }

    private func scale(_ src: vImage_Buffer, into dst: vImage_Buffer, bytes: Int) -> Bool {
        var input = src
        var output = dst
        let resize = bytes == 4 ? vImageScale_ARGB8888 : (bytes == 2 ? vImageScale_CbCr8 : vImageScale_Planar8)
        let required = resize(&input, &output, nil, vImage_Flags(kvImageGetTempBufferSize))
        guard required >= 0 else { return false }
        if workspace.count < required { workspace = Data(count: required) }
        return workspace.withUnsafeMutableBytes { (temp: UnsafeMutableRawBufferPointer) -> Bool in
            resize(&input, &output, temp.baseAddress, 0) == 0
        }
    }

    private func rotate(_ src: vImage_Buffer, into dst: vImage_Buffer, bytes: Int, degrees: Int) -> Bool {
        let angle: UInt8
        switch degrees {
        case 90: angle = UInt8(kRotate90DegreesClockwise)
        case 180: angle = UInt8(kRotate180DegreesClockwise)
        case 270: angle = UInt8(kRotate270DegreesClockwise)
        default: return false
        }
        func turn(_ input: vImage_Buffer) -> Bool {
            var source = input
            var destination = dst
            switch bytes {
            case 4: return vImageRotate90_ARGB8888(&source, &destination, angle, [0, 0, 0, 255], 0) == 0
            // Each interleaved CbCr pair rotates as one opaque 16-bit pixel.
            case 2: return vImageRotate90_Planar16U(&source, &destination, angle, 0, 0) == 0
            default: return vImageRotate90_Planar8(&source, &destination, angle, 0, 0) == 0
            }
        }
        let width = degrees == 180 ? dst.width : dst.height
        let height = degrees == 180 ? dst.height : dst.width
        if src.width == width && src.height == height { return turn(src) }
        let stride = Int(width) * bytes
        let size = stride * Int(height)
        if scaled.count < size { scaled = Data(count: size) }
        return scaled.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) -> Bool in
            guard let base = pixels.baseAddress else { return false }
            let small = vImage_Buffer(data: base, height: height, width: width, rowBytes: stride)
            return scale(src, into: small, bytes: bytes) && turn(small)
        }
    }
}

private protocol SamplePlayback: AnyObject {
    var subscription: FijkPipSubscription? { get }
    var ready: Bool { get }
    var hasEnqueued: Bool { get }
    var healthy: Bool { get }
    func diagnostics(checkpoint: String) -> [String: String]
    func setActive(_ value: Bool)
    func appTransition()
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
    private var allowFallback = true
    private var canFallback = false
    private var canFallbackToSample = false
    private var healthChecks: [DispatchWorkItem] = []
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
    private var playbackCompleted = false
    private var seekComplete = false
    private var seeking = false
    private var requestedPlaying = false
    private var positionMs: Int64 = 0
    private var requestedPositionMs: Int64 = 0
    private var epoch = 0
    private var stoppingData: [String: Any]?
    private var audioActivated = false
    private var textureSuppressed = false
    private var audioObservers: [NSObjectProtocol] = []
    private var deadline: DispatchTime = .now()
    private var detailedReply = false

    init(controller: FlutterViewController) {
        self.controller = controller
        channel = FlutterMethodChannel(name: "io.xlist/picture_in_picture", binaryMessenger: controller.binaryMessenger)
        super.init()
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            audioObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.audioActivated = false
            })
        }
        channel.setMethodCallHandler { [weak self] call, callback in
            let reply = NativeReply(callback)
            guard let self = self else { reply.fail(NativeFailure("CANCELLED")); return }
            do { try self.handle(call, reply: reply) } catch { reply.fail(error) }
        }
    }
    deinit {
        audioObservers.forEach { NotificationCenter.default.removeObserver($0) }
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
        detailedReply = args["remainingMs"] != nil
        let remaining = (args["remainingMs"] as? NSNumber)?.intValue ?? 10000
        guard remaining > 0 else { throw NativeFailure("TIMEOUT") }
        // Leave room for the final diagnostic callback before Dart's deadline.
        deadline = .now() + .milliseconds(max(1, min(remaining, 10000) - 100))
        id = identifier; generation = source; attempt = request; state = .preparing
        wantsSample = args["engine"] as? String == "sampleBuffer"
        let allowFallback = (args["allowFallback"] as? Bool) ?? true
        self.allowFallback = allowFallback
        canFallbackToSample = args["canFallbackToSample"] as? Bool == true
        let headers = args["headers"] as? [String: String] ?? [:]
        let containerHint = args["containerHint"] as? String
        canFallback = Self.canUseAVPlayer(raw, headers: headers, containerHint: containerHint)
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
            if audio.category != .playback || audio.mode != .moviePlayback {
                audioActivated = false
                try audio.setCategory(.playback, mode: .moviePlayback, options: [])
            }
            if !audioActivated {
                try audio.setActive(true)
                audioActivated = true
            }
        } catch {
            fail("AUDIO_SESSION")
            return
        }
        do {
            let host: UIView
            if #available(iOS 15.0, *), wantsSample {
                host = SamplePipHostView(frame: requested)
            } else {
                host = PipHostView(frame: requested)
            }
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleRightMargin, .flexibleBottomMargin]
            host.isOpaque = true
            host.backgroundColor = .black
            host.isUserInteractionEnabled = false
            controller.view.addSubview(host)
            host.layoutIfNeeded()
            self.host = host
            guard host.window != nil, host.bounds.width >= 2, host.bounds.height >= 2 else {
                throw NativeFailure("PIP_START_FAILED")
            }
            if wantsSample {
                if #available(iOS 15.0, *) {
                    guard let playerId = (args["playerId"] as? NSNumber)?.intValue, playerId >= 0 else {
                        throw NativeFailure("NO_VIDEO_TRACK")
                    }
                    guard let host = host as? SamplePipHostView else { throw NativeFailure("PIP_START_FAILED") }
                    let playback = SamplePipPlayback(host: host)
                    sample = playback
                    let pip = try playback.attach(playerId: playerId, host: host, ready: { [weak self] in
                        self?.tryStart(expectedEpoch)
                    }, completed: { [weak self] in
                        self?.completeSample(expectedEpoch)
                    }, diagnostic: { [weak self] event, reason, checkpoint in
                        guard let self = self, self.epoch == expectedEpoch, self.state != .restoring else { return }
                        self.diagnostic(event, reason: reason, checkpoint: checkpoint)
                    }, failure: { [weak self] code in
                        guard let self = self, self.epoch == expectedEpoch, self.state != .restoring else { return }
                        self.fail(code)
                    })
                    let hasFrame = args["hasFirstFrame"] as? Bool == true
                    observe(pip, epoch: expectedEpoch, seconds: canFallback && allowFallback ? (hasFrame ? 3 : 1.5) : 5)
                } else {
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
            observe(pip, epoch: expectedEpoch, seconds: canFallbackToSample && allowFallback ? 5 : 10)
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
                    if self.state == .active { self.playbackCompleted = true }
                    self.pip?.stopPictureInPicture()
                })
        } catch {
            fail((error as? NativeFailure)?.code ?? "DECODE_FAILED")
        }
    }
    private static func canUseAVPlayer(_ raw: String, headers: [String: String], containerHint: String?) -> Bool {
        guard let url = URL(string: raw),
              ["http", "https", "file", "xlist-local"].contains(url.scheme?.lowercased() ?? "") else { return false }
        var ext = url.pathExtension.lowercased()
        if ext.isEmpty, let hint = containerHint?.lowercased(), !hint.isEmpty, hint != "unknown", hint != "other",
           hint.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) == nil {
            ext = hint
        }
        if ext == "m3u8" && !headers.isEmpty { return false }
        return !["mkv", "flv", "webm", "avi", "wmv", "rmvb"].contains(ext)
    }

    private func observe(_ pip: AVPictureInPictureController, epoch expectedEpoch: Int, seconds: Double) {
        self.pip = pip
        pip.delegate = self
        let timer = DispatchWorkItem { [weak self] in
            guard let self = self, self.epoch == expectedEpoch,
                  self.state == .preparing || self.state == .starting else { return }
            let waitingForDisplay = self.wantsSample && self.sample?.hasEnqueued == true && self.sample?.ready != true
            self.fail(waitingForDisplay ? "PIP_DISPLAY_TIMEOUT" : "TIMEOUT")
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: min(deadline, .now() + seconds), execute: timer)
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.epoch == expectedEpoch else { return }
                self.sample?.appTransition()
                let suppress = self.state == .active && self.wantsSample
                self.textureSuppressed = suppress
                self.sample?.subscription?.suppressTexture(suppress)
                if self.state == .active { self.scheduleHealthChecks(expectedEpoch) }
            })
        notifications.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.epoch == expectedEpoch else { return }
                self.cancelHealthChecks()
                self.sample?.appTransition()
                self.textureSuppressed = false
                self.sample?.subscription?.suppressTexture(false)
            })
        notifications.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in self?.tryStart(expectedEpoch) })
        observations.append(pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.tryStart(expectedEpoch) }
        })
    }

    private func cancelHealthChecks() {
        healthChecks.forEach { $0.cancel() }
        healthChecks.removeAll()
    }

    private func scheduleHealthChecks(_ expectedEpoch: Int) {
        cancelHealthChecks()
        for (seconds, checkpoint) in [(1, "bg_1s"), (3, "bg_3s"), (8, "bg_8s")] {
            let check = DispatchWorkItem { [weak self] in
                guard let self = self, self.epoch == expectedEpoch, self.state == .active,
                      UIApplication.shared.applicationState == .background else { return }
                let healthy = self.sample?.healthy ?? (self.item?.status == .readyToPlay && self.item?.error == nil && self.player?.error == nil)
                self.diagnostic("pip_health", reason: healthy ? "healthy" : "degraded", checkpoint: checkpoint)
            }
            healthChecks.append(check)
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: check)
        }
    }

    private func checkItem(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, state == .preparing, let item = item else { return }
        if item.status == .failed {
            // Errors can wrap third-party NSError payloads. Only our control
            // codes are permitted to cross the channel.
            switch factory?.failureCode ?? NativeFailure.code(in: item.error) {
            case "INVALID_ARGS": fail("INVALID_ARGS")
            case "INVALID_RANGE": fail("INVALID_RANGE")
            case "RANGE_UNSUPPORTED": fail("RANGE_UNSUPPORTED")
            case "REDIRECT_UNSUPPORTED": fail("REDIRECT_UNSUPPORTED")
            case "AUTH_HLS_UNSUPPORTED": fail("AUTH_HLS_UNSUPPORTED")
            case "ACCESS_FAILED": fail("ACCESS_FAILED")
            case "DECODE_FAILED": fail("DECODE_FAILED")
            default: fail("UNSUPPORTED_FORMAT")
            }
            return
        }
        guard item.status == .readyToPlay, !seeking else { return }
        // Track inspection happens only after AVFoundation reports readyToPlay.
        guard !item.asset.tracks(withMediaType: .video).isEmpty else { fail("NO_VIDEO_TRACK"); return }
        seeking = true // Prevent duplicate seeks from KVO notifications.
        if requestedPositionMs == 0 || (requestedPlaying && requestedPositionMs <= 250) {
            finishPositioning(expectedEpoch)
            return
        }
        let tolerance = requestedPlaying ? CMTime(value: 250, timescale: 1000) : .zero
        player?.seek(to: CMTime(value: requestedPositionMs, timescale: 1000),
                     toleranceBefore: tolerance, toleranceAfter: tolerance) {
            [weak self] complete in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.epoch == expectedEpoch, self.state == .preparing else { return }
                guard complete else { self.fail("DECODE_FAILED"); return }
                self.finishPositioning(expectedEpoch)
            }
        }
    }
    private func finishPositioning(_ expectedEpoch: Int) {
        seekComplete = true
        if requestedPlaying { player?.rate = requestedSpeed }
        tryStart(expectedEpoch)
    }

    private func tryStart(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, state == .preparing, let pip = pip else { return }
        if wantsSample {
            guard sample?.ready == true else {
                if #available(iOS 14.2, *) { pip.canStartPictureInPictureAutomaticallyFromInline = false }
                return
            }
        } else {
            guard seekComplete, item?.status == .readyToPlay, layer?.isReadyForDisplay == true else { return }
        }
        if #available(iOS 14.2, *) {
            pip.canStartPictureInPictureAutomaticallyFromInline = sample?.subscription?.playing ?? requestedPlaying
        }
        guard state == .preparing, pip.isPictureInPicturePossible,
              UIApplication.shared.applicationState != .background else { return }
        state = .starting
        pip.startPictureInPicture()
    }
    private func diagnostic(_ event: String, reason: String, checkpoint: String) {
        channel.invokeMethod("diagnostic", arguments: [
            "id": id, "sourceGeneration": generation, "attempt": attempt,
            "engine": wantsSample ? "sampleBuffer" : "avPlayer", "event": event,
            "diagnostics": diagnostics(reason, checkpoint: checkpoint)
        ] as [String: Any])
    }

    private func diagnostics(_ code: String, checkpoint: String = "start") -> [String: String] {
        let reason: String
        switch code {
        case "": reason = "started"
        case "display_ready", "healthy", "degraded", "requires_flush", "decode_failed",
             "display_stalled", "renderer_stalled", "clock_stalled", "closed", "restore", "completed":
            reason = code
        case "PIP_DISPLAY_TIMEOUT": reason = "display_timeout"
        case "PIP_DISPLAY_STALLED": reason = "display_stalled"
        case "PIP_CLOCK_STALLED": reason = "clock_stalled"
        case "PIP_RENDER_FAILED": reason = "renderer_failed"
        case "PIP_RENDERER_STALLED": reason = "renderer_stalled"
        case "PIP_SOURCE_STALLED": reason = "source_stalled"
        case "PIP_CONVERSION_FAILED": reason = "conversion_failed"
        case "PIP_DECODE_FAILED", "DECODE_FAILED": reason = "decoder_failed"
        case "PIP_SUBSCRIPTION_LOST": reason = "subscription_lost"
        case "AUDIO_SESSION": reason = "audio_session"
        case "TIMEOUT": reason = "timeout"
        case "PIP_START_FAILED", "INVALID_ARGS", "BUSY": reason = "start_failed"
        case "NO_VIDEO_TRACK": reason = "no_video"
        case "PIP_UNSUPPORTED", "UNSUPPORTED_FORMAT", "AUTH_HLS_UNSUPPORTED": reason = "unsupported"
        case "ACCESS_FAILED", "INVALID_RANGE", "RANGE_UNSUPPORTED", "REDIRECT_UNSUPPORTED": reason = "access_failed"
        default: reason = "unknown"
        }
        let appState: String
        switch UIApplication.shared.applicationState {
        case .active: appState = "active"
        case .inactive: appState = "inactive"
        case .background: appState = "background"
        @unknown default: appState = "unknown"
        }
        let hostReady: String
        if let host = host, host.window != nil {
            hostReady = host.bounds.width >= 2 && host.bounds.height >= 2 ? "ready" : "zeroBounds"
        } else {
            hostReady = "detached"
        }
        let phase: String
        switch state {
        case .starting: phase = "starting"
        case .active: phase = "active"
        case .preparing where code == "AUDIO_SESSION": phase = "audio_session"
        case .preparing where hostReady != "ready": phase = "layout"
        case .preparing where wantsSample && (checkpoint == "display_ready" ||
                (sample?.hasEnqueued == true && sample?.ready != true)): phase = "display_ready"
        case .preparing where wantsSample && sample?.ready != true: phase = "first_frame"
        case .preparing where !wantsSample && !seeking: phase = "loading"
        case .preparing where !wantsSample && !seekComplete: phase = "seeking"
        case .preparing where !wantsSample && layer?.isReadyForDisplay != true: phase = "first_frame"
        case .preparing: phase = "possible"
        case .restoring: phase = "restoring"
        case .idle: phase = "unknown"
        }
        var result: [String: String] = [
            "engine": wantsSample ? "sampleBuffer" : "avPlayer",
            "reason": reason, "phase": phase, "appState": appState,
            "checkpoint": checkpoint, "hostReady": hostReady,
            "textureSuppressed": textureSuppressed ? "yes" : "no",
            "renderer": wantsSample ? "unknown" : "avPlayerLayer",
            "framePath": wantsSample ? "unknown" : "avPlayer",
            "pixelFormat": "unknown", "surface": "unknown", "firstFrameKind": "unknown",
            "clockAnchored": "unknown", "firstPts": "unknown", "positionState": "unknown",
            "clockState": "unknown", "effectiveRate": "unknown", "clockDrift": "unknown",
            "clockSetResult": "unknown", "displayReady": "unknown", "rendererStatus": "unknown",
            "displayedBuffer": "unavailable", "displayedLuma": "unavailable", "displayedFormat": "unavailable",
            "preventsCapture": "unknown", "outputObscured": "unavailable", "pipRenderSize": "unknown",
            "requiresFlush": "unknown", "sourceDelta": "unknown", "enqueueDelta": "unknown",
            "snapshotDelta": "unknown", "perfDisplayed": "unavailable", "perfDropped": "unavailable",
            "dropReason": "unknown", "playbackState": "unknown", "alphaState": "unknown",
            "lumaState": "unknown", "recoveryCount": "unknown"
        ]
        if let sample = sample {
            result.merge(sample.diagnostics(checkpoint: checkpoint)) { _, value in value }
        } else if !wantsSample {
            result["displayReady"] = layer?.isReadyForDisplay == true ? "yes" : "no"
            result["playbackState"] = seeking && !seekComplete ? "seeking" : ((player?.rate ?? 0) > 0 ? "playing" : "paused")
            result["rendererStatus"] = item?.status == .failed ? "failed" : (layer?.isReadyForDisplay == true ? "rendering" : "unknown")
        }
        return result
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
        let ended = method == "closed" || method == "restore" || method == "completed"
        data["diagnostics"] = diagnostics(reason, checkpoint: ended ? "end" : "start")
        data["canFallback"] = canFallback
        if let active = active { data["active"] = active }
        channel.invokeMethod(method, arguments: data)
    }
    private func completeSample(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, wantsSample, state != .restoring, !playbackCompleted else { return }
        playbackCompleted = true
        if state == .active {
            cancelHealthChecks()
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
        if !wantsSample && canFallbackToSample && allowFallback && (state == .preparing || state == .starting) &&
            code != "AUDIO_SESSION" && code != "PIP_UNSUPPORTED" {
            let reply = enterReply
            enterReply = nil
            let details = diagnostics(code)
            cleanup()
            reply?.send(FlutterError(code: "PIP_USE_SAMPLEBUFFER", message: nil, details: details))
            return
        }
        if wantsSample && canFallback && allowFallback && code != "PIP_DECODE_FAILED" && code != "PIP_SUBSCRIPTION_LOST" &&
            (state == .preparing || state == .starting) {
            // Dart pauses Fijk only after our layer and subscription are gone.
            let reply = enterReply
            enterReply = nil
            let details = diagnostics(code)
            cleanup()
            reply?.send(FlutterError(code: "PIP_USE_AVPLAYER", message: nil, details: details))
            return
        }
        send("error", reason: code)
        enterReply?.send(FlutterError(code: code, message: nil, details: diagnostics(code)))
        enterReply = nil
        cleanup()
    }
    private func cleanup() {
        epoch += 1
        let starting = state == .starting
        state = .idle
        cancelHealthChecks()
        timeout?.cancel(); timeout = nil
        observations.forEach { $0.invalidate() }; observations.removeAll()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }; notifications.removeAll()
        pip?.delegate = nil
        if starting || pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        pip = nil
        sample?.stop()
        sample = nil
        textureSuppressed = false
        wantsSample = false
        playbackCompleted = false
        allowFallback = true
        canFallback = false
        canFallbackToSample = false
        player?.pause(); player?.replaceCurrentItem(with: nil)
        layer?.player = nil; layer?.removeFromSuperlayer(); layer = nil
        host?.removeFromSuperview(); host = nil
        player = nil; item = nil
        factory?.invalidate(); factory = nil
        restoreRequested = false; seekComplete = false; seeking = false; stoppingData = nil
        // The shared audio session belongs to the app; Fijk resumes using it.
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip, state == .preparing || state == .starting else { return }
        state = .starting
        sample?.appTransition()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip, state == .starting || state == .preparing else { return }
        sample?.setActive(true)
        if wantsSample && sample?.ready != true {
            fail(sample?.hasEnqueued == true ? "PIP_DISPLAY_TIMEOUT" : "PIP_START_FAILED")
            return
        }
        state = .active
        let inBackground = UIApplication.shared.applicationState == .background
        let suppress = inBackground && wantsSample
        textureSuppressed = suppress
        sample?.subscription?.suppressTexture(suppress)
        if inBackground { scheduleHealthChecks(epoch) }
        timeout?.cancel(); timeout = nil
        send("state", active: true)
        if detailedReply {
            enterReply?.send(["engine": wantsSample ? "sampleBuffer" : "avPlayer",
                              "diagnostics": diagnostics("")] as [String: Any])
        } else if attempt == 0 {
            enterReply?.send(true)
        } else {
            enterReply?.send(wantsSample ? "sampleBuffer" : "avPlayer")
        }
        enterReply = nil
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard pictureInPictureController === pip, state == .preparing || state == .starting else { return }
        fail("PIP_START_FAILED")
    }
    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        if state == .starting { fail("PIP_START_FAILED"); return }
        cancelHealthChecks()
        sample?.setActive(false)
        textureSuppressed = false
        sample?.subscription?.suppressTexture(false)
        if state == .active && sample?.subscription?.finished == true { playbackCompleted = true }
        if !wantsSample { stoppingData = payload() }
        state = .restoring
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        if state == .starting { fail("PIP_START_FAILED"); return }
        let reason = playbackCompleted ? "completed" : (restoreRequested ? "restore" : "closed")
        send(reason, reason: reason)
        enterReply?.fail(NativeFailure("CANCELLED")); enterReply = nil
        cleanup()
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard pictureInPictureController === pip else { completionHandler(false); return }
        cancelHealthChecks()
        state = .restoring
        restoreRequested = true
        // Flutter's original route remains mounted underneath the visible host.
        completionHandler(controller?.view.window != nil)
    }
}
