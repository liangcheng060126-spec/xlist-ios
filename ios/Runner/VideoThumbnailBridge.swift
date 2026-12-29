import Foundation
import AVFoundation
import UIKit
import ImageIO
import Flutter

final class VideoThumbnailBridge {
    private let channel: FlutterMethodChannel
    private let files = DispatchQueue(label: "io.xlist.thumbnail-files", qos: .utility)
    private let generationLock = NSLock()
    private var generation = 0
    private func epoch() -> Int { generationLock.lock(); defer { generationLock.unlock() }; return generation }
    private func advance() { generationLock.lock(); generation += 1; generationLock.unlock() }
    private var jobs: [String: Job] = [:]
    private var waiting: [Job] = []
    private var running = 0
    private final class Job {
        let key: String
        var generation = 0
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
        channel.setMethodCallHandler { [weak self] call, callback in
            let reply = NativeReply(callback)
            guard let self = self else { reply.fail(NativeFailure("UNAVAILABLE")); return }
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
        if ["supported", "cacheDirectory", "cacheStats", "clearCache"].contains(call.method) {
            if call.method == "clearCache" {
                advance()
                for job in Array(jobs.values) { finish(job, error: NativeFailure("CANCELLED")) }
            }
            files.async {
                do {
                    let directory = try self.directory()
                    if call.method == "clearCache" {
                        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                            try FileManager.default.removeItem(at: file)
                        }
                        reply.send(nil)
                    } else if call.method == "cacheStats" {
                        let stats = try self.prune(directory)
                        reply.send(["bytes": stats.0, "count": stats.1])
                    } else if call.method == "supported" { reply.send(true) }
                    else { _ = try self.prune(directory); reply.send(directory.path) }
                } catch { reply.fail(error) }
            }
            return
        }
        guard let args = call.arguments as? [String: Any], let key = args["key"] as? String,
              key.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw NativeFailure("INVALID_ARGS")
        }
        if call.method == "cancel" {
            if let job = jobs[key] { finish(job, error: NativeFailure("CANCELLED")) }
            reply.send(nil); return
        }
        if call.method == "touch" {
            files.async {
                do {
                    let directory = try self.directory()
                    let output = directory.appendingPathComponent(key + ".jpg")
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: output.path)
                    _ = try self.prune(directory)
                    reply.send(nil)
                } catch { reply.fail(error) }
            }
            return
        }
        if call.method == "generateImage" {
            guard let path = args["path"] as? String, path.hasPrefix("/") else { throw NativeFailure("INVALID_ARGS") }
            let generation = epoch()
            files.async {
                do {
                    guard generation == self.epoch() else { throw NativeFailure("CANCELLED") }
                    let output = try self.directory().appendingPathComponent(key + ".jpg")
                    try autoreleasepool {
                        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                            [kCGImageSourceShouldCache: false] as CFDictionary),
                            let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                                [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceShouldCacheImmediately: true,
                                 kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary) else { throw NativeFailure("DECODE_FAILED") }
                        try self.write(image, to: output, generation: generation)
                    }
                    reply.send(output.path)
                } catch { reply.fail(error) }
            }
            return
        }
        guard call.method == "generate", args["url"] is String else { reply.send(FlutterMethodNotImplemented); return }
        guard jobs[key] == nil, waiting.count < 24 else { throw NativeFailure("BUSY") }
        let job = Job(key: key, arguments: args, reply: reply)
        job.generation = epoch()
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
        files.async { [weak self, weak job] in
            guard let self = self, let job = job else { return }
            do {
                guard job.generation == self.epoch() else { throw NativeFailure("CANCELLED") }
                let output = try self.directory().appendingPathComponent(job.key + ".jpg")
                let valid = job.generation == self.epoch() && self.validImage(output)
                if valid { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: output.path) }
                if !valid { try? FileManager.default.removeItem(at: output) }
                DispatchQueue.main.async { [weak self, weak job] in
                    guard let self = self, let job = job, !job.done else { return }
                    if valid { self.finish(job, output: output.path); return }
                    do {
                        let format = (job.arguments["format"] as? String ?? "").lowercased()
                        guard !["mkv", "avi", "flv", "wmv", "rmvb", "iso"].contains(format) else {
                            throw NativeFailure("UNSUPPORTED_FORMAT")
                        }
                        guard let rawURL = job.arguments["url"] as? String else { throw NativeFailure("INVALID_ARGS") }
                        let factory = try MediaAssetFactory(url: rawURL,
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
            } catch {
                DispatchQueue.main.async { self.finish(job, error: error) }
            }
        }
    }
    // A fresh ImageIO destination carries only pixels, never source EXIF or GPS.
    private func write(_ image: CGImage, to output: URL, generation: Int) throws {
        var encoded: Data?
        for quality in [0.78, 0.6, 0.4, 0.2] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { throw NativeFailure("DECODE_FAILED") }
            CGImageDestinationAddImage(destination, image,
                [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length > 0, data.length <= 512 * 1024 { encoded = data as Data; break }
        }
        guard let data = encoded else { throw NativeFailure("DECODE_FAILED") }
        // All disk operations run on files. A clear queued during this write
        // removes it afterward; later old-generation writes fail this check.
        guard generation == epoch() else { throw NativeFailure("CANCELLED") }
        try data.write(to: output, options: .atomic)
        _ = try prune(output.deletingLastPathComponent())
    }
    @discardableResult private func prune(_ directory: URL) throws -> (Int64, Int) {
        let manager = FileManager.default
        let urls = try manager.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        var entries: [(URL, Int64, Date)] = []
        for url in urls {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            if values.isRegularFile == true { entries.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)) }
        }
        entries.sort { $0.2 < $1.2 }
        var bytes = entries.reduce(Int64(0)) { $0 + $1.1 }
        var count = entries.count
        for entry in entries {
            if bytes <= 48 * 1024 * 1024 && count <= 300 { break }
            try manager.removeItem(at: entry.0)
            bytes -= entry.1; count -= 1
        }
        return (bytes, count)
    }
    private func validImage(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize, size > 0, size <= 512 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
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
            self.files.async { [weak self, weak job] in
                guard let self = self, let job = job else { return }
                let written: Bool = autoreleasepool {
                    do { try self.write(image, to: output, generation: job.generation); return true }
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
