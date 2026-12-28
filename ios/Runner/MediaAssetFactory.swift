import Foundation
import AVFoundation
import MobileCoreServices
import Flutter

struct NativeFailure: Error, CustomNSError {
    let code: String
    init(_ code: String) { self.code = code }
    static var errorDomain: String { "io.xlist.native" }
    var errorCode: Int { 1 }
    var errorUserInfo: [String: Any] { ["xlistFailureCode": code] }
    static func code(in error: Error?) -> String? {
        if let native = error as? NativeFailure { return native.code }
        var current = error as NSError?
        for _ in 0..<8 {
            guard let item = current else { return nil }
            if let code = item.userInfo["xlistFailureCode"] as? String { return code }
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}

func header(_ name: String, in response: HTTPURLResponse) -> String? {
    if #available(iOS 13.0, *) {
        return response.value(forHTTPHeaderField: name)
    }
    for (key, value) in response.allHeaderFields where String(describing: key).caseInsensitiveCompare(name) == .orderedSame {
        return String(describing: value)
    }
    return nil
}

/// Every bridge completes a method on the main thread, at most once.
final class NativeReply {
    private var callback: FlutterResult?
    init(_ callback: @escaping FlutterResult) { self.callback = callback }
    func send(_ value: Any?) {
        DispatchQueue.main.async {
            guard let callback = self.callback else { return }
            self.callback = nil
            callback(value)
        }
    }
    func fail(_ error: Error) {
        let code = NativeFailure.code(in: error) ?? "ACCESS_FAILED"
        send(FlutterError(code: code, message: code, details: nil))
    }
}

final class MediaAccess {
    let url: URL
    private var release: (() -> Void)?
    init(url: URL, release: @escaping () -> Void = {}) {
        self.url = url
        self.release = release
    }
    func releaseAccess() { release?(); release = nil }
    deinit { releaseAccess() }
}

/// Owns the loader and security scope for as long as AVFoundation uses the asset.
final class MediaAssetFactory {
    let asset: AVURLAsset
    private var loader: AuthResourceLoader?
    private var access: MediaAccess?
    var failureCode: String? { loader?.failureCode }

    init(url raw: String, headers: [String: String], localAccessId: String? = nil) throws {
        guard let url = URL(string: raw) else { throw NativeFailure("INVALID_ARGS") }
        if url.isFileURL || url.scheme == "xlist-local" {
            let access = try LocalFilesBridge.shared?.acquireAccess(raw, token: localAccessId)
            guard let granted = access else { throw NativeFailure("ACCESS_FAILED") }
            self.access = granted
            asset = AVURLAsset(url: granted.url)
            return
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else {
            throw NativeFailure("INVALID_ARGS")
        }
        // Dart removes only exact transport defaults. Every remaining override matters.
        let custom = !headers.isEmpty
        if custom {
            guard url.pathExtension.lowercased() != "m3u8" else {
                throw NativeFailure("AUTH_HLS_UNSUPPORTED")
            }
            let loader = AuthResourceLoader(url: url, headers: headers)
            self.loader = loader
            // The original URL (including its percent-encoded signature) is never reconstructed.
            asset = AVURLAsset(url: URL(string: "xlist-auth://media/asset")!)
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        } else {
            asset = AVURLAsset(url: url)
        }
    }
    func cancel() { asset.cancelLoading(); loader?.invalidate() }
    func releaseAccess() { access?.releaseAccess(); access = nil }
    func invalidate() { cancel(); releaseAccess() }
    deinit { invalidate() }
}

private final class AuthResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    let queue = DispatchQueue(label: "io.xlist.media.loader")
    let url: URL
    let headers: [String: String]
    private var requests: [ObjectIdentifier: RangeFetch] = [:]
    private var invalidated = false
    private let failureLock = NSLock()
    private var storedFailure: String?
    private var contentLength: Int64?
    var failureCode: String? {
        failureLock.lock(); defer { failureLock.unlock() }
        return storedFailure
    }
    init(url: URL, headers: [String: String]) { self.url = url; self.headers = headers }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !invalidated else {
            if !request.isCancelled && !request.isFinished { request.finishLoading(with: NativeFailure("CANCELLED")) }
            return true
        }
        let key = ObjectIdentifier(request)
        let fetch = RangeFetch(request: request, url: url, headers: headers, queue: queue,
            validateTotal: { [weak self] length in
                guard let self = self else { return false }
                if let previous = self.contentLength { return previous == length }
                self.contentLength = length
                return true
            }) { [weak self] error in
            if let code = NativeFailure.code(in: error), code != "CANCELLED", let self = self {
                self.failureLock.lock(); self.storedFailure = code; self.failureLock.unlock()
            }
            self?.requests.removeValue(forKey: key)
        }
        requests[key] = fetch
        fetch.start()
        return true
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel(alreadyCancelled: true)
    }
    func invalidate() {
        queue.async {
            self.invalidated = true
            let requests = Array(self.requests.values)
            self.requests.removeAll()
            requests.forEach { $0.cancel() }
        }
    }
}

/// Streams at most 256 KiB per request. A server ignoring Range cannot grow memory.
private final class RangeFetch: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    private let loading: AVAssetResourceLoadingRequest
    private let url: URL
    private let headers: [String: String]
    private let queue: DispatchQueue
    private let completed: (Error?) -> Void
    private let validateTotal: (Int64) -> Bool
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false
    private var offset: Int64 = 0
    private var end: Int64 = 0
    private var responseEnd: Int64 = 0
    private var total: Int64 = 0
    private var received = 0
    private let chunk: Int64 = 256 * 1024

    init(request: AVAssetResourceLoadingRequest, url: URL, headers: [String: String],
         queue: DispatchQueue, validateTotal: @escaping (Int64) -> Bool, completed: @escaping (Error?) -> Void) {
        self.loading = request; self.url = url; self.headers = headers
        self.queue = queue; self.completed = completed
        self.validateTotal = validateTotal
        super.init()
    }
    func start() {
        let data = loading.dataRequest
        offset = max(data?.requestedOffset ?? 0, data?.currentOffset ?? 0)
        if let data = data, !data.requestsAllDataToEndOfResource {
            guard data.requestedOffset >= 0, data.requestedLength >= 0,
                  data.requestedOffset <= Int64.max - Int64(data.requestedLength) else {
                finish(NativeFailure("INVALID_ARGS")); return
            }
            end = data.requestedOffset + Int64(data.requestedLength)
        } else { end = Int64.max }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        session = URLSession(configuration: config, delegate: self, delegateQueue: operations)
        next()
    }
    private func next() {
        guard !finished else { return }
        if loading.isCancelled { cancel(alreadyCancelled: true); return }
        if offset >= end || (total > 0 && offset >= total) { finish(nil); return }
        let limit = min(end - 1, offset + min(chunk - 1, Int64.max - offset))
        var request = URLRequest(url: url)
        for (name, value) in headers {
            guard name.rangeOfCharacter(from: .newlines) == nil,
                  value.rangeOfCharacter(from: .newlines) == nil else {
                finish(NativeFailure("INVALID_ARGS")); return
            }
            if !["range", "host", "content-length", "accept-encoding"].contains(name.lowercased()) {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(offset)-\(limit)", forHTTPHeaderField: "Range")
        received = 0
        task = session?.dataTask(with: request)
        task?.resume()
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !finished, let http = response as? HTTPURLResponse else {
            completionHandler(.cancel); finish(NativeFailure("DECODE_FAILED")); return
        }
        let mime = (http.mimeType ?? "application/octet-stream").lowercased()
        guard !["application/vnd.apple.mpegurl", "audio/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl", "application/mpegurl", "application/m3u8"].contains(mime) else {
            completionHandler(.cancel); finish(NativeFailure("AUTH_HLS_UNSUPPORTED")); return
        }
        if http.statusCode == 206,
           let range = header("Content-Range", in: http),
           let regex = try? NSRegularExpression(pattern: "^bytes ([0-9]+)-([0-9]+)/([0-9]+)$"),
           let match = regex.firstMatch(in: range, range: NSRange(range.startIndex..., in: range)) {
            let values = (1...3).compactMap { index -> Int64? in
                guard let r = Range(match.range(at: index), in: range) else { return nil }
                return Int64(range[r])
            }
            guard values.count == 3, values[0] == offset, values[1] >= offset,
                  values[1] - offset < chunk, values[2] > values[1],
                  values[1] < end, (total == 0 || total == values[2]), validateTotal(values[2]) else {
                completionHandler(.cancel); finish(NativeFailure("INVALID_RANGE")); return
            }
            responseEnd = values[1] + 1; total = values[2]
        } else if http.statusCode == 200 && offset == 0 &&
                    response.expectedContentLength > 0 && response.expectedContentLength <= chunk {
            guard validateTotal(response.expectedContentLength) else {
                completionHandler(.cancel); finish(NativeFailure("INVALID_RANGE")); return
            }
            total = response.expectedContentLength
            responseEnd = total
        } else {
            completionHandler(.cancel); finish(NativeFailure("RANGE_UNSUPPORTED")); return
        }
        if let info = loading.contentInformationRequest {
            info.contentLength = total
            info.isByteRangeAccessSupported = http.statusCode == 206
            if let uti = UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, mime as CFString, nil)?.takeRetainedValue() {
                info.contentType = uti as String
            }
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        received += data.count
        guard received <= Int(chunk), Int64(data.count) <= responseEnd - offset else {
            finish(NativeFailure("INVALID_RANGE")); return
        }
        if let request = loading.dataRequest {
            let count = Int(min(Int64(data.count), end - offset))
            if count > 0 { request.respond(with: Data(data.prefix(count))) }
        }
        offset += Int64(data.count)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let error = error { finish(error); return }
        guard received > 0, offset == responseEnd else { finish(NativeFailure("INVALID_RANGE")); return }
        if loading.dataRequest == nil || offset >= end || offset >= total { finish(nil) }
        else { next() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url, ["https", "http"].contains(target.scheme ?? ""),
              target.user == nil, target.password == nil,
              !(response.url?.scheme == "https" && target.scheme != "https") else {
            completionHandler(nil); finish(NativeFailure("REDIRECT_UNSUPPORTED")); return
        }
        var safe = request
        if let source = response.url,
           source.scheme != target.scheme || source.host != target.host || source.port != target.port {
            // Only transport defaults and the byte range may cross an origin boundary.
            safe.allHTTPHeaderFields = (request.allHTTPHeaderFields ?? [:]).filter {
                ["range", "accept-encoding", "user-agent", "accept-language"].contains($0.key.lowercased())
            }
        }
        completionHandler(safe)
    }
    func cancel(alreadyCancelled: Bool = false) { finish(NativeFailure("CANCELLED"), alreadyCancelled: alreadyCancelled) }
    private func finish(_ error: Error?, alreadyCancelled: Bool = false) {
        guard !finished else { return }
        finished = true
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
        if !alreadyCancelled && !loading.isCancelled && !loading.isFinished {
            if let error = error { loading.finishLoading(with: error) } else { loading.finishLoading() }
        }
        completed(error)
    }
}
