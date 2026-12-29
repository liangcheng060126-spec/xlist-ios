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

// The renderer is captured on main. The decoder coalesces pending frames
// until completion, including the legacy main-thread enqueue.
@available(iOS 15.0, *)
private final class PipFramePump: NSObject, FijkPipFrameConsumer {
    struct State {
        var generation = 0
        var rotation = 0
        var target = CGSize(width: 864, height: 864)
        var playing = false
        var seeking = false
        var cancelled = false
        var framePath = "unknown"
        var lastEnqueuedFrame: CFTimeInterval = 0
        var lastSnapshot: CFTimeInterval = 0
        var lastLive: CFTimeInterval = 0
        var healthySince: CFTimeInterval = 0
        var conversionFailures = 0
        var faultPosted = false
    }

    let deliveryQueue = DispatchQueue(label: "io.xlist.pip.frames", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private let renderer: AVQueuedSampleBufferRendering
    private let clock: CMTimebase
    private let firstFrame: () -> Void
    private let fault: () -> Void
    // Only the delivery queue touches these objects.
    private let converter = PipFrameConverter()
    private var format: CMVideoFormatDescription?
    private var formatGeneration = -1

    init(renderer: AVQueuedSampleBufferRendering, clock: CMTimebase,
         firstFrame: @escaping () -> Void, fault: @escaping () -> Void) {
        self.renderer = renderer
        self.clock = clock
        self.firstFrame = firstFrame
        self.fault = fault
        super.init()
    }

    var snapshot: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func updatePipRotation(_ rotation: Int, playing: Bool, seeking: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if state.rotation != rotation || state.seeking != seeking {
            state.generation += 1
        }
        if !playing || seeking { state.healthySince = 0 }
        state.rotation = rotation
        state.playing = playing
        state.seeking = seeking
    }

    func resize(_ target: CGSize) {
        lock.lock()
        defer { lock.unlock() }
        if state.target != target {
            state.target = target
            state.generation += 1
        }
    }

    func invalidatePipFrames() {
        lock.lock()
        state.cancelled = true
        state.generation += 1
        lock.unlock()
    }

    // Serialize flush with enqueue. The next decode always observes the format
    // reset, including when an older conversion is still running.
    func flush() {
        lock.lock()
        state.generation += 1
        state.healthySince = 0
        state.faultPosted = false
        renderer.flush()
        lock.unlock()
    }

    var requiresFlush: Bool {
        if #available(iOS 17.0, *), let video = renderer as? AVSampleBufferVideoRenderer {
            return video.requiresFlushToResumeDecoding || video.status == .failed
        }
        guard let layer = renderer as? AVSampleBufferDisplayLayer else { return false }
        return layer.requiresFlushToResumeDecoding || layer.status == .failed
    }

    private func postFault(_ generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == state.generation, !state.cancelled, !state.faultPosted else { return }
        state.faultPosted = true
        DispatchQueue.main.async(execute: fault)
    }

    func consumePipFrame(_ frame: CVPixelBuffer, snapshot replay: Bool, completion: @escaping () -> Void) {
        let input = snapshot
        guard !input.cancelled, !input.seeking else { completion(); return }
        if replay {
            lock.lock()
            state.lastSnapshot = CACurrentMediaTime()
            lock.unlock()
        }
        if #available(iOS 17.0, *) {
            if requiresFlush { postFault(input.generation); completion(); return }
            guard renderer.isReadyForMoreMediaData else { completion(); return }
        }
        if formatGeneration != input.generation {
            format = nil
            formatGeneration = input.generation
        }
        let path = PipFrameConverter.path(frame, rotation: input.rotation)
        guard let image = converter.convert(frame, path: path, rotation: input.rotation, target: input.target),
              let sample = makeSample(image) else {
            lock.lock()
            if state.generation == input.generation {
                state.framePath = path.rawValue
                state.conversionFailures = converter.poolBusy ? 0 : state.conversionFailures + 1
                state.healthySince = 0
            }
            lock.unlock()
            completion()
            return
        }
        if #available(iOS 17.0, *) {
            defer { completion() }
            enqueue(sample, input: input, path: path, replay: replay)
        } else {
            DispatchQueue.main.async { [weak self] in
                defer { completion() }
                self?.enqueue(sample, input: input, path: path, replay: replay)
            }
        }
    }

    private func enqueue(_ sample: CMSampleBuffer, input: State, path: PipFrameConverter.Path, replay: Bool) {
        if requiresFlush { postFault(input.generation); return }
        lock.lock()
        defer { lock.unlock() }
        guard input.generation == state.generation, !state.cancelled else { return }
        state.conversionFailures = 0
        guard renderer.isReadyForMoreMediaData else { return }
        renderer.enqueue(sample)
        state.faultPosted = false
        let now = CACurrentMediaTime()
        let first = state.lastEnqueuedFrame == 0
        state.lastEnqueuedFrame = now
        state.framePath = path.rawValue
        if !replay && input.playing && state.playing {
            if state.healthySince == 0 || now - state.lastLive > 1 { state.healthySince = now }
            state.lastLive = now
        }
        if first { DispatchQueue.main.async(execute: firstFrame) }
    }

    private func makeSample(_ image: CVPixelBuffer) -> CMSampleBuffer? {
        if format.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: image) }) != true {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                                formatDescriptionOut: &format) == noErr else { return nil }
        }
        guard let description = format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTimebaseGetTime(clock),
                                        decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                  formatDescription: description, sampleTiming: &timing, sampleBufferOut: &result) == noErr,
              let sample = result,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return nil }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        return sample
    }
}

// Only this adapter knows about the iOS 15 content source. Its controller is
// owned by the bridge, and the subscription holds its consumer weakly.
@available(iOS 15.0, *)
private final class SamplePipPlayback: NSObject, SamplePlayback,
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
    private var notifications: [NSObjectProtocol] = []
    private var monitor: Timer?
    private var pump: PipFramePump?
    private var recovery: DispatchWorkItem?
    private var recoveryCount = 0
    private var interrupted = false
    private var monitoringSince = CACurrentMediaTime()
    private var lastDuration: Int64 = -1
    private var lastRate: Double = -1
    private var lastRotation = 0
    private var driftChecks = 0
    private var lastAnchor: CFTimeInterval = 0

    var framePath: String { pump?.snapshot.framePath ?? "unknown" }

    func attach(playerId: Int, host: UIView, ready: @escaping () -> Void,
                completed: @escaping () -> Void,
                failure: @escaping (String) -> Void) throws -> AVPictureInPictureController {
        onReady = ready
        onCompleted = completed
        onFailure = failure
        guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                              timebaseOut: &timebase) == noErr, let clock = timebase else {
            throw NativeFailure("DECODE_FAILED")
        }
        layer.controlTimebase = clock
        layer.frame = host.bounds
        layer.videoGravity = .resizeAspect
        host.layer.addSublayer(layer)
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        pip = controller
        let renderer: AVQueuedSampleBufferRendering
        if #available(iOS 17.0, *) {
            let video = layer.sampleBufferRenderer
            renderer = video
            observe(video, flush: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
                    failed: AVSampleBufferVideoRenderer.didFailToDecodeNotification)
        } else {
            renderer = layer
            observe(layer, flush: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
                    failed: .AVSampleBufferDisplayLayerFailedToDecode)
        }
        let pump = PipFramePump(renderer: renderer, clock: clock, firstFrame: { [weak self] in
            guard let self = self, self.subscription?.valid == true else { return }
            self.ready = true
            self.pip?.invalidatePlaybackState()
            self.onReady?()
        }, fault: { [weak self] in
            guard self?.pump?.snapshot.faultPosted == true else { return }
            self?.scheduleRecovery()
        })
        self.pump = pump
        guard let token = FijkPlugin.subscribePip(playerId: playerId, consumer: pump) else {
            throw NativeFailure("NO_VIDEO_TRACK")
        }
        subscription = token
        lastRotation = token.rotation
        synchronize(force: true)
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
                guard let self = self, let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber else { return }
                self.interrupted = kind.uintValue == AVAudioSession.InterruptionType.began.rawValue
                self.monitoringSince = CACurrentMediaTime()
                if !self.interrupted { self.subscription?.requestCurrentFrame() }
            })
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            notifications.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.monitoringSince = CACurrentMediaTime()
            })
        }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
        return controller
    }

    private func observe(_ object: AnyObject, flush: Notification.Name, failed: Notification.Name) {
        for name in [flush, failed] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
                [weak self] notification in
                let decodeFailure = notification.name == failed
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, decodeFailure || self.pump?.requiresFlush == true else { return }
                    self.scheduleRecovery()
                }
            }
            notifications.append(observer)
        }
    }

    // All fault signals converge here on main. Keep the gate closed across
    // flush, replay and the entire observation interval.
    private func scheduleRecovery(stalled: Bool = false) {
        guard recovery == nil, !interrupted, let token = subscription, token.valid,
              let pump = pump else { return }
        let delays = [100, 250, 500]
        guard recoveryCount < delays.count else {
            onFailure?(stalled ? "PIP_RENDERER_STALLED" : "PIP_RENDER_FAILED")
            return
        }
        let delay = delays[recoveryCount]
        recoveryCount += 1
        let retry = DispatchWorkItem { [weak self] in
            guard let self = self, let pump = self.pump else { return }
            self.recovery = nil
            if pump.requiresFlush || pump.snapshot.faultPosted {
                self.scheduleRecovery()
            }
        }
        recovery = retry
        pump.flush()
        token.requestCurrentFrame()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: retry)
    }

    private func tick() {
        guard let token = subscription, let pump = pump else { return }
        guard token.valid else { onFailure?("PIP_SUBSCRIPTION_LOST"); return }
        if token.failed { onFailure?("PIP_DECODE_FAILED"); return }
        if token.finished {
            monitor?.invalidate()
            onCompleted?()
            return
        }
        synchronize()
        let now = CACurrentMediaTime()
        let stats = pump.snapshot
        let tracking = token.playing && !token.buffering && !token.seeking && !interrupted
        if !tracking { monitoringSince = now }
        if interrupted { return }
        if pump.requiresFlush || stats.faultPosted {
            scheduleRecovery()
            return
        }
        if !ready && now - stats.lastSnapshot >= 0.4 { token.requestCurrentFrame() }
        if stats.healthySince > 0 && stats.lastLive - stats.healthySince >= 2 && now - stats.lastLive < 1 {
            recoveryCount = 0
        }
        guard tracking, recovery == nil else { return }
        if now - max(monitoringSince, token.lastSourceFrame) > 8 {
            onFailure?("PIP_SOURCE_STALLED")
        } else if stats.conversionFailures >= 3 && now - max(monitoringSince, stats.lastEnqueuedFrame) > 1 {
            onFailure?("PIP_CONVERSION_FAILED")
        } else if now - max(monitoringSince, stats.lastEnqueuedFrame) > 8 {
            scheduleRecovery(stalled: true)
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
        let now = CACurrentMediaTime()
        driftChecks = drift > 0.35 ? driftChecks + 1 : 0
        if changed || (driftChecks >= 2 && now - lastAnchor >= 1) {
            lastAnchor = now
            driftChecks = 0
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
        recovery?.cancel()
        recovery = nil
        pump?.flush()
        pump = nil
        layer.controlTimebase = nil
        layer.removeFromSuperlayer()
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
        guard newRenderSize.width > 0, newRenderSize.height > 0 else { return }
        pump?.resize(CGSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height)))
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
            self?.subscription?.requestCurrentFrame()
            completionHandler()
        }
        synchronize(force: true)
    }
}

// Only used by one subscription's serial delivery queue.
@available(iOS 15.0, *)
private final class PipFrameConverter {
    enum Path: String { case direct, copy, rotate, ciFallback }
    private lazy var context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolKey = (0, 0, OSType(0))
    private let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 4] as CFDictionary
    private var scaled = Data()
    private var workspace = Data()
    private(set) var poolBusy = false

    static func path(_ frame: CVPixelBuffer, rotation: Int) -> Path {
        switch CVPixelBufferGetPixelFormatType(frame) {
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            if rotation != 0 { return .rotate }
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            if rotation != 0 { return .ciFallback }
        default: return .ciFallback
        }
        return CVPixelBufferGetIOSurface(frame) == nil ? .copy : .direct
    }

    private func allocate(width: Int, height: Int, type: OSType) -> CVPixelBuffer? {
        if poolKey != (width, height, type) || pool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: type,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
            poolKey = (width, height, type)
        }
        var buffer: CVPixelBuffer?
        guard let pool = pool else { return nil }
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &buffer)
        poolBusy = result == kCVReturnWouldExceedAllocationThreshold
        guard result == kCVReturnSuccess, let output = buffer,
              CVPixelBufferGetIOSurface(output) != nil else { return nil }
        CVBufferRemoveAllAttachments(output)
        return output
    }

    func convert(_ frame: CVPixelBuffer, path: Path, rotation: Int, target: CGSize) -> CVPixelBuffer? {
        poolBusy = false
        if path == .direct { return frame }
        let type = CVPixelBufferGetPixelFormatType(frame)
        let swap = rotation == 90 || rotation == 270
        let width = CVPixelBufferGetWidth(frame)
        let height = CVPixelBufferGetHeight(frame)
        guard width > 0, height > 0 else { return nil }
        let oriented = CGSize(width: swap ? height : width, height: swap ? width : height)
        let scale = path == .copy ? 1 : min(1, min(target.width, 1280) / oriented.width,
                                              min(target.height, 1280) / oriented.height)
        let outputWidth = max(1, Int(oriented.width * scale))
        let outputHeight = max(1, Int(oriented.height * scale))
        let outputType = path == .ciFallback ? kCVPixelFormatType_32BGRA : type
        guard let output = allocate(width: outputWidth, height: outputHeight, type: outputType),
              CVPixelBufferGetPixelFormatType(output) == outputType,
              CVPixelBufferGetWidth(output) == outputWidth, CVPixelBufferGetHeight(output) == outputHeight else { return nil }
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
            return output
        }
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        let packed = type == kCVPixelFormatType_32BGRA
        let tenBit = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                     type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let count = packed ? 0 : 2
        guard CVPixelBufferGetPlaneCount(frame) == count, CVPixelBufferGetPlaneCount(output) == count else { return nil }
        for plane in 0..<max(1, count) {
            let bytes = packed ? 4 : (plane == 0 ? 1 : 2) * (tenBit ? 2 : 1)
            guard let src = buffer(frame, packed: packed, plane: plane, bytes: bytes),
                  let dst = buffer(output, packed: packed, plane: plane, bytes: bytes) else { return nil }
            if path == .copy {
                guard src.width == dst.width, src.height == dst.height else { return nil }
                let rowSize = Int(src.width) * bytes
                for row in 0..<Int(src.height) {
                    memcpy(dst.data.advanced(by: row * dst.rowBytes), src.data.advanced(by: row * src.rowBytes), rowSize)
                }
            } else if !rotate(src, into: dst, bytes: bytes, degrees: rotation) {
                return nil
            }
        }
        CVBufferPropagateAttachments(frame, output)
        return output
    }

    private func buffer(_ image: CVPixelBuffer, packed: Bool, plane: Int, bytes: Int) -> vImage_Buffer? {
        let base = packed ? CVPixelBufferGetBaseAddress(image) : CVPixelBufferGetBaseAddressOfPlane(image, plane)
        let width = packed ? CVPixelBufferGetWidth(image) : CVPixelBufferGetWidthOfPlane(image, plane)
        let height = packed ? CVPixelBufferGetHeight(image) : CVPixelBufferGetHeightOfPlane(image, plane)
        let stride = packed ? CVPixelBufferGetBytesPerRow(image) : CVPixelBufferGetBytesPerRowOfPlane(image, plane)
        guard let data = base, width > 0, height > 0, width <= stride / bytes else { return nil }
        return vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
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
        let scale = bytes == 4 ? vImageScale_ARGB8888 : (bytes == 2 ? vImageScale_CbCr8 : vImageScale_Planar8)
        return scaled.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) -> Bool in
            var input = src
            var small = vImage_Buffer(data: pixels.baseAddress, height: height, width: width, rowBytes: stride)
            let required = scale(&input, &small, nil, vImage_Flags(kvImageGetTempBufferSize))
            guard required >= 0 else { return false }
            if workspace.count < required { workspace = Data(count: required) }
            return workspace.withUnsafeMutableBytes { (temp: UnsafeMutableRawBufferPointer) -> Bool in
                scale(&input, &small, temp.baseAddress, 0) == 0 && turn(small)
            }
        }
    }
}

private protocol SamplePlayback: AnyObject {
    var subscription: FijkPipSubscription? { get }
    var ready: Bool { get }
    var framePath: String { get }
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
    private var audioActivated = false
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
            let host = PipHostView(frame: requested)
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleRightMargin, .flexibleBottomMargin]
            host.isOpaque = false
            host.backgroundColor = .clear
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
                    observe(pip, epoch: expectedEpoch, seconds: canFallback ? (hasFrame ? 3 : 1.5) : 5)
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
            observe(pip, epoch: expectedEpoch, seconds: 10)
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
        DispatchQueue.main.asyncAfter(deadline: min(deadline, .now() + seconds), execute: timer)
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.epoch == expectedEpoch, self.state == .active else { return }
                self.sample?.subscription?.suppressTexture(true)
            })
        notifications.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.epoch == expectedEpoch else { return }
                self.sample?.subscription?.suppressTexture(false)
            })
        notifications.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in self?.tryStart(expectedEpoch) })
        observations.append(pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.tryStart(expectedEpoch) }
        })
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
            guard sample?.ready == true else { return }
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
    private func diagnostics(_ code: String) -> [String: String] {
        let reason: String
        switch code {
        case "": reason = "started"
        case "PIP_RENDER_FAILED": reason = "renderer_failed"
        case "PIP_RENDERER_STALLED": reason = "renderer_stalled"
        case "PIP_SOURCE_STALLED": reason = "source_stalled"
        case "PIP_CONVERSION_FAILED": reason = "conversion_failed"
        case "PIP_DECODE_FAILED", "DECODE_FAILED": reason = "decoder_failed"
        case "PIP_SUBSCRIPTION_LOST": reason = "subscription_lost"
        case "AUDIO_SESSION": reason = "audio_session"
        case "TIMEOUT": reason = "timeout"
        case "PIP_START_FAILED": reason = "start_failed"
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
        let phase: String
        switch state {
        case .starting: phase = "starting"
        case .active: phase = "active"
        case .preparing where code == "AUDIO_SESSION": phase = "audio_session"
        case .preparing where wantsSample && sample?.ready != true: phase = "first_frame"
        case .preparing where !wantsSample && !seeking: phase = "loading"
        case .preparing where !wantsSample && !seekComplete: phase = "seeking"
        case .preparing where !wantsSample && layer?.isReadyForDisplay != true: phase = "first_frame"
        case .preparing: phase = "possible"
        case .restoring: phase = "restoring"
        case .idle: phase = "unknown"
        }
        return ["reason": reason, "phase": phase, "appState": appState,
                "framePath": wantsSample ? sample?.framePath ?? "unknown" : "avPlayer"]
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
        if method == "error" || method == "state" {
            data["diagnostics"] = diagnostics(reason)
            data["canFallback"] = canFallback
        }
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
        if wantsSample && canFallback && code != "PIP_DECODE_FAILED" && code != "PIP_SUBSCRIPTION_LOST" &&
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
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip, state == .preparing else { return }
        state = .starting
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip, state == .starting || state == .preparing else { return }
        state = .active
        sample?.subscription?.suppressTexture(UIApplication.shared.applicationState == .background)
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
        sample?.subscription?.suppressTexture(false)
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
