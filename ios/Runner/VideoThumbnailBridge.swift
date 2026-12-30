import Foundation
import AVFoundation
import CoreImage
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
    private var ijkRunning = 0
    // Only accessed on the serial files utility queue.
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    // Accessed only on files; hits do not enumerate/sort the cache directory.
    private var touched: [String: Date] = [:]
    private var lastMaintenance = Date.distantPast
    private static let ijkFormats: Set<String> = ["mkv", "avi", "flv", "wmv", "rmvb", "webm", "ts", "m2ts", "mpg", "mpeg", "vob"]
    private final class Job {
        let key: String
        var generation = 0
        let arguments: [String: Any]
        let reply: NativeReply
        let publicationLock = NSLock()
        var image = false
        var ijk = false
        var workspace: URL?
        var download: ThumbnailImageDownload?
        var factory: MediaAssetFactory?
        var localAccess: MediaAccess?
        var extractor: FijkThumbnailExtractor?
        var generator: AVAssetImageGenerator?
        var timeout: DispatchWorkItem?
        private var completed = false
        var done: Bool { publicationLock.lock(); defer { publicationLock.unlock() }; return completed }
        func retire() { publicationLock.lock(); completed = true; publicationLock.unlock() }
        func publish(_ action: () throws -> Void) throws {
            publicationLock.lock(); defer { publicationLock.unlock() }
            guard !completed else { throw NativeFailure("CANCELLED") }
            try action()
        }
        init(key: String, arguments: [String: Any], reply: NativeReply) {
            self.key = key; self.arguments = arguments; self.reply = reply
        }
    }
    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "io.xlist/video_thumbnail", binaryMessenger: messenger)
        files.async {
            do {
                try self.cleanWorkspaces()
                _ = try self.prune(self.directory())
            } catch { /* Lazy requests report storage failures through NativeReply. */ }
        }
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
    private func workspaceRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xlist_thumbnail_work", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
        return root
    }
    private func cleanWorkspaces() throws {
        for file in try FileManager.default.contentsOfDirectory(at: workspaceRoot(), includingPropertiesForKeys: nil) {
            try? FileManager.default.removeItem(at: file)
        }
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
                        try self.cleanWorkspaces()
                        self.touched.removeAll()
                        reply.send(nil)
                    } else if call.method == "cacheStats" {
                        let stats = try self.prune(directory)
                        reply.send(["bytes": stats.0, "count": stats.1])
                    } else if call.method == "supported" { reply.send(true) }
                    else { reply.send(directory.path) }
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
                    let now = Date()
                    if now.timeIntervalSince(self.touched[key] ?? .distantPast) >= 30 {
                        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: output.path)
                        self.touched[key] = now
                    }
                    if args["published"] as? Bool == true || now.timeIntervalSince(self.lastMaintenance) >= 60 { _ = try self.prune(directory) }
                    if self.touched.count > 600 { self.touched = self.touched.filter { now.timeIntervalSince($0.value) < 60 } }
                    reply.send(nil)
                } catch { reply.fail(error) }
            }
            return
        }
        guard ["generate", "generateImage"].contains(call.method) else { reply.send(FlutterMethodNotImplemented); return }
        if call.method == "generateImage" {
            let path = args["path"] as? String
            let remote = args["url"] as? String
            guard (path != nil) != (remote != nil),
                  path == nil || (path?.hasPrefix("/") == true && args["headers"] == nil),
                  remote == nil || ThumbnailImageDownload.validURL(remote!) != nil else { throw NativeFailure("INVALID_ARGS") }
        } else if !(args["url"] is String) { throw NativeFailure("INVALID_ARGS") }
        guard jobs[key] == nil, jobs.count < 24 else { throw NativeFailure("BUSY") }
        let job = Job(key: key, arguments: args, reply: reply)
        job.image = call.method == "generateImage"
        let declaredFormat = (args["format"] as? String ?? "").lowercased()
        let urlFormat = (args["url"] as? String).flatMap { URL(string: $0)?.pathExtension.lowercased() } ?? ""
        let resolvedFormat = declaredFormat.isEmpty ? urlFormat : declaredFormat
        job.ijk = !job.image && Self.ijkFormats.contains(resolvedFormat)
        job.generation = epoch()
        jobs[key] = job
        waiting.append(job)
        drain()
    }
    private func drain() {
        while running < 2 {
            guard let index = waiting.firstIndex(where: { !$0.done && (!$0.ijk || ijkRunning < 1) }) else {
                waiting.removeAll { $0.done }
                break
            }
            let job = waiting.remove(at: index)
            running += 1
            if job.ijk { ijkRunning += 1 }
            let timeout = DispatchWorkItem { [weak self, weak job] in
                guard let self = self, let job = job else { return }
                self.finish(job, error: NativeFailure("TIMEOUT"))
            }
            job.timeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + (job.image ? 30 : (job.ijk ? 15 : 12)), execute: timeout)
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
                    if job.image { self.prepareImage(job, output: output); return }
                    do {
                        let format = (job.arguments["format"] as? String ?? "").lowercased()
                        guard format != "iso" else {
                            throw NativeFailure("UNSUPPORTED_FORMAT")
                        }
                        if job.ijk {
                            self.prepareIjkVideo(job, output: output)
                            return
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
    private func prepareIjkVideo(_ job: Job, output: URL) {
        do {
            guard let rawURL = job.arguments["url"] as? String, let parsed = URL(string: rawURL) else {
                throw NativeFailure("INVALID_ARGS")
            }
            let targetURL: String
            let headers: [String: String]
            if parsed.isFileURL || parsed.scheme == "xlist-local" {
                let localAccessId = job.arguments["localAccessId"] as? String
                guard let granted = try LocalFilesBridge.shared?.acquireAccess(rawURL, token: localAccessId) else {
                    throw NativeFailure("ACCESS_FAILED")
                }
                job.localAccess = granted
                targetURL = granted.url.path
                headers = [:]
            } else {
                guard ThumbnailImageDownload.validURL(rawURL) != nil else { throw NativeFailure("INVALID_ARGS") }
                targetURL = rawURL
                headers = job.arguments["headers"] as? [String: String] ?? [:]
            }
            let extractor = FijkThumbnailExtractor(url: targetURL, headers: headers) { [weak self, weak job] frame, rotation in
                guard let self = self, let job = job, !job.done else { return }
                guard let frame = frame else {
                    self.finish(job, error: NativeFailure("DECODE_FAILED"))
                    return
                }
                self.files.async { [weak self, weak job] in
                    guard let self = self, let job = job else { return }
                    let written: Bool = autoreleasepool {
                        do {
                            guard !job.done, job.generation == self.epoch() else { return false }
                            let orientation: Int32
                            switch rotation {
                            case 90: orientation = 6
                            case 180: orientation = 3
                            case 270: orientation = 8
                            default: orientation = 1
                            }
                            var image = CIImage(cvPixelBuffer: frame)
                            if orientation != 1 { image = image.oriented(forExifOrientation: orientation) }
                            let normalized = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                            let maxSide = max(normalized.extent.width, normalized.extent.height)
                            let scale = maxSide > 480 ? 480.0 / maxSide : 1.0
                            let scaled = scale < 1.0 ? normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : normalized
                            let width = max(1, floor(scaled.extent.width))
                            let height = max(1, floor(scaled.extent.height))
                            guard let cgImage = self.ciContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height)) else {
                                return false
                            }
                            try self.write(cgImage, to: output, job: job)
                            return true
                        } catch { return false }
                    }
                    DispatchQueue.main.async { [weak self, weak job] in
                        guard let self = self, let job = job, !job.done else { return }
                        if written { self.finish(job, output: output.path) }
                        else { self.finish(job, error: NativeFailure("DECODE_FAILED")) }
                    }
                }
            }
            job.extractor = extractor
            extractor.start()
        } catch {
            finish(job, error: error)
        }
    }
    private func prepareImage(_ job: Job, output: URL) {
        if let path = job.arguments["path"] as? String {
            downsample(job, original: URL(fileURLWithPath: path), output: output)
            return
        }
        files.async {
            do {
                guard job.generation == self.epoch(), !job.done else { throw NativeFailure("CANCELLED") }
                let workspace = try self.workspaceRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true, attributes: nil)
                DispatchQueue.main.async {
                    guard !job.done else { self.files.async { try? FileManager.default.removeItem(at: workspace) }; return }
                    job.workspace = workspace
                    let download = ThumbnailImageDownload(destination: workspace.appendingPathComponent("original")) { result in
                        guard !job.done else { return }
                        switch result {
                        case .success(let original): self.downsample(job, original: original, output: output)
                        case .failure(let error): self.finish(job, error: error)
                        }
                    }
                    job.download = download
                    download.start(job.arguments["url"] as? String ?? "", headers: job.arguments["headers"] as? [String: String] ?? [:])
                }
            } catch { DispatchQueue.main.async { self.finish(job, error: error) } }
        }
    }
    private func downsample(_ job: Job, original: URL, output: URL) {
        files.async {
            do {
                defer { if job.arguments["url"] != nil { try? FileManager.default.removeItem(at: original) } }
                try autoreleasepool {
                    guard !job.done, job.generation == self.epoch() else { throw NativeFailure("CANCELLED") }
                    guard let source = CGImageSourceCreateWithURL(original as CFURL,
                        [kCGImageSourceShouldCache: false] as CFDictionary) else { throw NativeFailure("DECODE_FAILED") }
                    var chosen: Data?
                    for pixels in [480, 384] {
                        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                            [kCGImageSourceCreateThumbnailFromImageAlways: true,
                             kCGImageSourceCreateThumbnailWithTransform: true,
                             kCGImageSourceShouldCacheImmediately: true,
                             kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary) else { throw NativeFailure("DECODE_FAILED") }
                        for quality in (pixels == 480 ? [0.76, 0.62, 0.48] : [0.62, 0.48, 0.36]) {
                            let data = try self.jpeg(image, quality: quality)
                            if data.count <= 128 * 1024 { chosen = data }
                            if data.count <= 40 * 1024 { break }
                        }
                        if let data = chosen, data.count <= 40 * 1024 { break }
                    }
                    guard let data = chosen else { throw NativeFailure("DECODE_FAILED") }
                    try self.publish(data, to: output, job: job)
                }
                DispatchQueue.main.async { self.finish(job, output: output.path) }
            } catch { DispatchQueue.main.async { self.finish(job, error: error) } }
        }
    }
    // A fresh ImageIO destination carries pixels only, never source EXIF/GPS.
    private func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { throw NativeFailure("DECODE_FAILED") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), data.length > 0 else { throw NativeFailure("DECODE_FAILED") }
        return data as Data
    }
    private func publish(_ data: Data, to output: URL, job: Job) throws {
        try job.publish {
            self.generationLock.lock(); defer { self.generationLock.unlock() }
            guard job.generation == self.generation else { throw NativeFailure("CANCELLED") }
            try data.write(to: output, options: .atomic)
        }
        _ = try prune(output.deletingLastPathComponent())
    }
    private func write(_ image: CGImage, to output: URL, job: Job) throws {
        for quality in [0.76, 0.62, 0.48, 0.36] {
            let data = try jpeg(image, quality: quality)
            if data.count <= 128 * 1024 { try publish(data, to: output, job: job); return }
        }
        throw NativeFailure("DECODE_FAILED")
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
        var bytes = entries.reduce(Int64(0)) { $0 + $1.1 }
        var count = entries.count
        lastMaintenance = Date()
        if bytes <= 48 * 1024 * 1024 && count <= 300 { return (bytes, count) }
        entries.sort { $0.2 < $1.2 }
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
                    do { try self.write(image, to: output, job: job); return true }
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
        job.retire()
        let queued = waiting.contains { $0 === job }
        waiting.removeAll { $0 === job }
        job.timeout?.cancel(); job.timeout = nil
        job.download?.cancel(); job.download = nil
        if let workspace = job.workspace { files.async { try? FileManager.default.removeItem(at: workspace) } }
        job.workspace = nil
        job.generator?.cancelAllCGImageGeneration(); job.generator = nil
        job.extractor?.cancel(); job.extractor = nil
        job.localAccess?.releaseAccess(); job.localAccess = nil
        job.factory?.invalidate(); job.factory = nil
        jobs.removeValue(forKey: job.key)
        if !queued {
            running -= 1
            if job.ijk { ijkRunning -= 1 }
        }
        if let error = error { job.reply.fail(error) } else { job.reply.send(output) }
        drain()
    }
}

/// URLSession streams directly to disk. Delegate callbacks are serialized on main.
private final class ThumbnailImageDownload: NSObject, URLSessionDownloadDelegate {
    private static let limit: Int64 = 100 * 1024 * 1024
    private let destination: URL
    private let completion: (Result<URL, Error>) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var stopped = false
    private var redirects = 0
    private var received: Int64 = 0
    init(destination: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        self.destination = destination; self.completion = completion
    }
    static func validURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }
    func start(_ raw: String, headers: [String: String]) {
        guard let url = Self.validURL(raw) else { finish(.failure(NativeFailure("INVALID_ARGS"))); return }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15 // Idle budget, separate from the bridge's total 30s.
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        task = session.downloadTask(with: request)
        task?.resume()
    }
    func cancel() {
        stopped = true
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
    }
    private func finish(_ result: Result<URL, Error>) {
        guard !stopped else { return }
        cancel()
        completion(result)
    }
    private func header(_ name: String, response: HTTPURLResponse) -> String? {
        // allHeaderFields is compatible with iOS 12, including mixed-case keys.
        return response.allHeaderFields.first { String(describing: $0.key).caseInsensitiveCompare(name) == .orderedSame }
            .map { String(describing: $0.value) }
    }
    private func checked(_ response: URLResponse?, actual: Int64? = nil) -> Bool {
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else { return false }
        if response.expectedContentLength > Self.limit { return false }
        if let length = header("Content-Length", response: response) {
            guard let declared = Int64(length), declared >= 0, declared <= Self.limit else { return false }
            if let actual = actual, declared != actual { return false }
        }
        if let actual = actual, (actual <= 0 || actual > Self.limit || (received > 0 && received != actual)) { return false }
        return true
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard !stopped, redirects < 5, let from = response.url, let to = request.url,
              Self.validURL(to.absoluteString) != nil,
              !(from.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https") else {
            completionHandler(nil); finish(.failure(NativeFailure("REDIRECT_REJECTED"))); return
        }
        redirects += 1
        var next = request
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        if from.scheme?.lowercased() != to.scheme?.lowercased() || from.host?.lowercased() != to.host?.lowercased() || port(from) != port(to) {
            for name in next.allHTTPHeaderFields?.keys.map({ $0 }) ?? [] {
                if ["authorization", "cookie", "referer"].contains(name.lowercased()) { next.setValue(nil, forHTTPHeaderField: name) }
            }
        }
        completionHandler(next)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        received = totalBytesWritten
        if !stopped && (received > Self.limit || totalBytesExpectedToWrite > Self.limit || !checked(downloadTask.response)) {
            finish(.failure(NativeFailure("DOWNLOAD_REJECTED")))
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !stopped else { return }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
            guard let size = attributes[.size] as? NSNumber, checked(downloadTask.response, actual: size.int64Value) else {
                throw NativeFailure("DOWNLOAD_REJECTED")
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch { finish(.failure(error)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if !stopped { finish(.failure(error ?? NativeFailure("DOWNLOAD_REJECTED"))) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
}
