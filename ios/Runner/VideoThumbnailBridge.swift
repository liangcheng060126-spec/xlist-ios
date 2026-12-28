import Foundation
import AVFoundation
import UIKit
import ImageIO
import Flutter

final class VideoThumbnailBridge {
    private let channel: FlutterMethodChannel
    private let queue = OperationQueue()
    private var jobs: [String: Job] = [:]
    private var waiting: [Job] = []
    private var running = 0
    private final class Job {
        let key: String
        let arguments: [String: Any]
        let reply: NativeReply
        var factory: MediaAssetFactory?
        var generator: AVAssetImageGenerator?
        var timeout: DispatchWorkItem?
        var done = false
        init(key: String, arguments: [String: Any], reply: NativeReply) {
            self.key = key; self.arguments = arguments; self.reply = reply
        }
    }
    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "io.xlist/video_thumbnail", binaryMessenger: messenger)
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        channel.setMethodCallHandler { [weak self] call, callback in
            guard let self = self else { return }
            let reply = NativeReply(callback)
            do { try self.handle(call, reply: reply) } catch { reply.fail(error) }
        }
    }
    private func directory() throws -> URL {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let url = caches.appendingPathComponent("video_thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url
    }
    private func handle(_ call: FlutterMethodCall, reply: NativeReply) throws {
        if call.method == "supported" { _ = try directory(); reply.send(true); return }
        if call.method == "cacheDirectory" { reply.send(try directory().path); return }
        guard let args = call.arguments as? [String: Any], let key = args["key"] as? String,
              key.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw NativeFailure("INVALID_ARGS")
        }
        if call.method == "cancel" {
            if let job = jobs[key] { finish(job, error: NativeFailure("CANCELLED")) }
            reply.send(nil); return
        }
        guard call.method == "generate", args["url"] is String else { reply.send(FlutterMethodNotImplemented); return }
        guard jobs[key] == nil, waiting.count < 24 else { throw NativeFailure("BUSY") }
        let job = Job(key: key, arguments: args, reply: reply)
        jobs[key] = job
        waiting.append(job)
        drain()
    }
    private func drain() {
        while running < 2 && !waiting.isEmpty {
            let job = waiting.removeFirst()
            if job.done { continue }
            running += 1
            let timeout = DispatchWorkItem { [weak self, weak job] in
                guard let self = self, let job = job else { return }
                self.finish(job, error: NativeFailure("TIMEOUT"))
            }
            job.timeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
            prepare(job)
        }
    }
    private func prepare(_ job: Job) {
        do {
            let output = try directory().appendingPathComponent(job.key + ".jpg")
            queue.addOperation { [weak self, weak job] in
                guard let self = self, let job = job else { return }
                let valid = self.validImage(output)
                if !valid { try? FileManager.default.removeItem(at: output) }
                DispatchQueue.main.async { [weak self, weak job] in
                    guard let self = self, let job = job, !job.done else { return }
                    if valid { self.finish(job, output: output.path); return }
                    do {
                        let format = (job.arguments["format"] as? String ?? "").lowercased()
                        guard !["mkv", "avi", "flv", "wmv", "rmvb", "iso"].contains(format) else {
                            throw NativeFailure("UNSUPPORTED_FORMAT")
                        }
                        let factory = try MediaAssetFactory(url: job.arguments["url"] as! String,
                            headers: job.arguments["headers"] as? [String: String] ?? [:],
                            localAccessId: job.arguments["localAccessId"] as? String)
                        job.factory = factory
                        factory.asset.loadValuesAsynchronously(forKeys: ["duration", "tracks"]) { [weak self, weak job] in
                            DispatchQueue.main.async { [weak self, weak job] in
                                guard let self = self, let job = job, !job.done, let asset = job.factory?.asset else { return }
                                var error: NSError?
                                guard asset.statusOfValue(forKey: "tracks", error: &error) == .loaded,
                                      !asset.tracks(withMediaType: .video).isEmpty else {
                                    self.finish(job, error: NativeFailure(job.factory?.failureCode ?? NativeFailure.code(in: error) ?? "DECODE_FAILED")); return
                                }
                                let generator = AVAssetImageGenerator(asset: asset)
                                generator.appliesPreferredTrackTransform = true
                                generator.maximumSize = CGSize(width: 480, height: 480)
                                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                                generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
                                job.generator = generator
                                let duration = CMTimeGetSeconds(asset.duration)
                                let seconds = duration.isFinite && duration > 0 ? min(1, duration * 0.25) : 1
                                self.frame(job, output: output, seconds: seconds, fallback: true)
                            }
                        }
                    } catch { self.finish(job, error: error) }
                }
            }
        } catch { finish(job, error: error) }
    }
    private func validImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0,
            [kCGImageSourceCreateThumbnailFromImageAlways: true,
             kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary) != nil
    }
    private func frame(_ job: Job, output: URL, seconds: Double, fallback: Bool) {
        job.generator?.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: seconds, preferredTimescale: 600))]) {
            [weak self, weak job] _, image, _, status, _ in
            guard let self = self, let job = job else { return }
            if status != .succeeded || image == nil {
                DispatchQueue.main.async { [weak self, weak job] in
                    guard let self = self, let job = job, !job.done else { return }
                    if fallback { self.frame(job, output: output, seconds: 0, fallback: false) }
                    else { self.finish(job, error: NativeFailure(job.factory?.failureCode ?? "DECODE_FAILED")) }
                }
                return
            }
            guard let image = image else { return }
            self.queue.addOperation { [weak self, weak job] in
                guard let self = self, let job = job else { return }
                let written: Bool = autoreleasepool {
                    guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.78), !data.isEmpty else { return false }
                    do { try data.write(to: output, options: .atomic); return true }
                    catch { return false }
                }
                DispatchQueue.main.async { [weak self, weak job] in
                    guard let self = self, let job = job, !job.done else { return }
                    if written { self.finish(job, output: output.path) }
                    else { self.finish(job, error: NativeFailure("DECODE_FAILED")) }
                }
            }
        }
    }
    private func finish(_ job: Job, output: String? = nil, error: Error? = nil) {
        guard !job.done else { return }
        job.done = true
        let queued = waiting.contains { $0 === job }
        waiting.removeAll { $0 === job }
        job.timeout?.cancel(); job.timeout = nil
        job.generator?.cancelAllCGImageGeneration(); job.generator = nil
        job.factory?.invalidate(); job.factory = nil
        jobs.removeValue(forKey: job.key)
        if !queued { running -= 1 }
        if let error = error { job.reply.fail(error) } else { job.reply.send(output) }
        drain()
    }
}
