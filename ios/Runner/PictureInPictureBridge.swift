import Foundation
import UIKit
import AVFoundation
import AVKit
import Flutter

private final class PipHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.sublayers?.forEach { $0.frame = bounds }
    }
}

final class PictureInPictureBridge: NSObject, AVPictureInPictureControllerDelegate {
    private enum State { case idle, preparing, starting, active, restoring }
    private weak var controller: FlutterViewController?
    private let channel: FlutterMethodChannel
    private var state: State = .idle
    private var id = ""
    private var generation = 0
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
            guard let self = self else { return }
            let reply = NativeReply(callback)
            do { try self.handle(call, reply: reply) } catch { reply.fail(error) }
        }
    }
    private func handle(_ call: FlutterMethodCall, reply: NativeReply) throws {
        if call.method == "supported" { reply.send(AVPictureInPictureController.isPictureInPictureSupported()); return }
        guard let args = call.arguments as? [String: Any], let identifier = args["id"] as? String else { throw NativeFailure("INVALID_ARGS") }
        let source = (args["sourceGeneration"] as? NSNumber)?.intValue ?? 0
        if call.method == "detach" {
            if identifier == id && source == generation {
                enterReply?.fail(NativeFailure("CANCELLED")); enterReply = nil
                cleanup()
            }
            reply.send(nil); return
        }
        if call.method == "update" { reply.send(nil); return }
        guard call.method == "enter" else { reply.send(FlutterMethodNotImplemented); return }
        guard state == .idle else { throw NativeFailure("BUSY") }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { throw NativeFailure("PIP_UNSUPPORTED") }
        guard let raw = args["url"] as? String, let controller = controller,
              let rect = args["rect"] as? [NSNumber], rect.count == 4,
              rect.allSatisfy({ $0.doubleValue.isFinite }) else { throw NativeFailure("INVALID_ARGS") }
        let requested = CGRect(x: CGFloat(rect[0].doubleValue), y: CGFloat(rect[1].doubleValue),
            width: CGFloat(rect[2].doubleValue - rect[0].doubleValue),
            height: CGFloat(rect[3].doubleValue - rect[1].doubleValue)).intersection(controller.view.bounds)
        guard !requested.isNull, requested.width >= 2, requested.height >= 2 else { throw NativeFailure("INVALID_ARGS") }
        id = identifier; generation = source; state = .preparing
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
            factory = try MediaAssetFactory(url: raw, headers: args["headers"] as? [String: String] ?? [:],
                                             localAccessId: args["localAccessId"] as? String)
            guard let asset = factory?.asset else { throw NativeFailure("DECODE_FAILED") }
            let item = AVPlayerItem(asset: asset)
            self.item = item
            let player = AVPlayer(playerItem: item)
            self.player = player
            let host = PipHostView(frame: requested)
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleRightMargin, .flexibleBottomMargin]
            host.backgroundColor = .black
            host.isUserInteractionEnabled = false
            controller.view.addSubview(host)
            self.host = host
            let layer = AVPlayerLayer(player: player)
            layer.frame = host.bounds
            layer.videoGravity = .resizeAspect
            host.layer.addSublayer(layer)
            self.layer = layer
            guard let pip = AVPictureInPictureController(playerLayer: layer) else { throw NativeFailure("PIP_UNSUPPORTED") }
            self.pip = pip
            pip.delegate = self
            let timer = DispatchWorkItem { [weak self] in
                guard let self = self, self.epoch == expectedEpoch, self.state != .active else { return }
                self.fail("TIMEOUT")
            }
            timeout = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
            observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.checkItem(expectedEpoch) }
            })
            observations.append(layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.tryStart(expectedEpoch) }
            })
            observations.append(pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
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
                if self.requestedPlaying { self.player?.play() }
                self.tryStart(expectedEpoch)
            }
        }
    }
    private func tryStart(_ expectedEpoch: Int) {
        guard epoch == expectedEpoch, state == .preparing, seekComplete,
              item?.status == .readyToPlay, layer?.isReadyForDisplay == true,
              pip?.isPictureInPicturePossible == true else { return }
        state = .starting
        pip?.startPictureInPicture()
    }
    private func payload(reason: String = "") -> [String: Any] {
        let seconds = player.map { CMTimeGetSeconds($0.currentTime()) } ?? .nan
        if seconds.isFinite && seconds >= 0 { positionMs = Int64(min(seconds * 1000, Double(Int64.max / 2))) }
        return ["id": id, "sourceGeneration": generation, "positionMs": positionMs,
                "playing": (player?.rate ?? 0) > 0, "reason": reason]
    }
    private func send(_ method: String, reason: String = "", active: Bool? = nil) {
        var data = stoppingData ?? payload(reason: reason)
        data["reason"] = reason
        if let active = active { data["active"] = active }
        channel.invokeMethod(method, arguments: data)
    }
    private func fail(_ code: String) {
        guard state != .idle else { return }
        send("error", reason: code)
        enterReply?.fail(NativeFailure(code)); enterReply = nil
        cleanup()
    }
    private func cleanup() {
        epoch += 1
        state = .idle
        timeout?.cancel(); timeout = nil
        observations.forEach { $0.invalidate() }; observations.removeAll()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }; notifications.removeAll()
        pip?.delegate = nil
        if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        pip = nil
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
        enterReply?.send(true); enterReply = nil
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard pictureInPictureController === pip else { return }
        fail("PIP_START_FAILED")
    }
    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        stoppingData = payload()
        state = .restoring
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pip else { return }
        send(restoreRequested ? "restore" : "closed", reason: restoreRequested ? "restore" : "closed")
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
