import Foundation
import UIKit
import ImageIO
import Photos
import Flutter

/// Only opaque root IDs and relative paths cross this bridge. Documents itself is never a root.
final class LocalFilesBridge: NSObject, UIDocumentPickerDelegate, UIDocumentInteractionControllerDelegate {
    static weak var shared: LocalFilesBridge?
    private weak var controller: FlutterViewController?
    private let channel: FlutterMethodChannel
    private let worker = DispatchQueue(label: "io.xlist.local.files", qos: .userInitiated)
    private let lock = NSRecursiveLock()
    private var rootsById: [String: Root] = [:]
    private var leases: [String: Lease] = [:]
    private var pickerReply: NativeReply?
    private var pickerIsFolder = false
    private var documentController: UIDocumentInteractionController?
    private var documentAccess: MediaAccess?
    private let inspector = FileInspectorBridge()
    private let maxRoots = 64
    private let maxRootBytes = 2 * 1024 * 1024
    private struct Root { let id: String; let name: String; let url: URL?; let bookmark: Data? }
    private final class Scope {
        let url: URL
        let external: Bool
        init(url: URL, external: Bool) throws {
            self.url = url; self.external = external
            if external && !url.startAccessingSecurityScopedResource() { throw NativeFailure("ACCESS_FAILED") }
        }
        deinit { if external { url.stopAccessingSecurityScopedResource() } }
    }
    private struct Lease { let url: URL; let scope: Scope }
    init(controller: FlutterViewController) throws {
        self.controller = controller
        channel = FlutterMethodChannel(name: "io.xlist/local_files", binaryMessenger: controller.binaryMessenger)
        super.init()
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        for (id, name, folder) in [("files", "我的文件", "Files"), ("downloads", "下载", "Downloads")] {
            let url = documents.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
            rootsById[id] = Root(id: id, name: name, url: url, bookmark: nil)
        }
        if let data = try? rootStoreData(),
           let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: String]], rows.count <= maxRoots {
            for row in rows {
                guard let id = row["id"], UUID(uuidString: id) != nil,
                      let value = row["bookmark"], let bookmark = Data(base64Encoded: value) else { continue }
                rootsById[id] = Root(id: id, name: String((row["name"] ?? "授权目录").prefix(240)), url: nil, bookmark: bookmark)
            }
        }
        LocalFilesBridge.shared = self
        channel.setMethodCallHandler { [weak self] call, callback in
            guard let self = self else { return }
            let reply = NativeReply(callback)
            if call.method == "supported" { reply.send(true); return }
            if call.method == "chooseRoot" || call.method == "importFile" {
                self.pick(folder: call.method == "chooseRoot", reply: reply); return
            }
            let args = call.arguments as? [String: Any] ?? [:]
            self.worker.async { [weak self] in
                guard let self = self else { return }
                do { try self.handle(call.method, args: args, reply: reply) } catch { reply.fail(error) }
            }
        }
    }
    private func storeURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return support.appendingPathComponent("xlist_local_roots.json")
    }
    private func saveRoots() throws {
        let rows = rootsById.values.compactMap { root -> [String: String]? in
            guard let bookmark = root.bookmark else { return nil }
            return ["id": root.id, "bookmark": bookmark.base64EncodedString(), "name": root.name]
        }
        let data = try JSONSerialization.data(withJSONObject: rows)
        guard rows.count <= maxRoots, data.count <= maxRootBytes else { throw NativeFailure("ROOT_LIMIT") }
        try data.write(to: storeURL(), options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    private func rootStoreData() throws -> Data {
        let input = try BoundedFileReader(storeURL())
        guard input.size <= Int64(maxRootBytes) else { throw NativeFailure("ROOT_LIMIT") }
        var data = Data()
        while Int64(data.count) < input.size {
            let bytes = try input.read(offset: Int64(data.count), length: 65536)
            guard !bytes.isEmpty else { throw NativeFailure("READ_FAILED") }
            data.append(bytes)
        }
        return data
    }
    private func uri(_ root: String, _ relative: String = "") -> String {
        var components = URLComponents()
        components.scheme = "xlist-local"; components.host = root; components.path = "/" + relative
        return components.string!
    }
    private func location(_ raw: String) throws -> (Root, String) {
        guard let components = URLComponents(string: raw), components.scheme == "xlist-local",
              components.query == nil, components.fragment == nil,
              components.user == nil, components.password == nil,
              let id = components.host, let root = rootsById[id] else { throw NativeFailure("INVALID_ARGS") }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains(where: { $0 == ".." || $0 == "." || $0.contains("\0") || $0.contains("\\") }) else {
            throw NativeFailure("INVALID_PATH")
        }
        return (root, parts.joined(separator: "/"))
    }
    private func rootURL(_ root: Root) throws -> URL {
        if let url = root.url { return url }
        guard let bookmark = root.bookmark else { throw NativeFailure("ACCESS_FAILED") }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        if stale {
            let access = try Scope(url: url, external: true)
            let updated = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            _ = access
            rootsById[root.id] = Root(id: root.id, name: root.name, url: nil, bookmark: updated)
            try saveRoots()
        }
        return url
    }
    private func safeURL(root: URL, relative: String) throws -> URL {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var current = base
        for part in relative.split(separator: "/") {
            guard part != "..", part != ".", !part.contains("\0"), !part.contains("\\") else {
                throw NativeFailure("INVALID_PATH")
            }
            current.appendPathComponent(String(part))
            if let values = try? current.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
                throw NativeFailure("INVALID_PATH")
            }
        }
        let resolved = current.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path == base.path || resolved.path.hasPrefix(base.path + "/") else { throw NativeFailure("INVALID_PATH") }
        return resolved
    }
    private func access(_ raw: String) throws -> (MediaAccess, Root, String, Scope) {
        lock.lock(); defer { lock.unlock() }
        let (root, relative) = try location(raw)
        let url = try rootURL(root)
        let scope = try Scope(url: url, external: root.bookmark != nil)
        let file = try safeURL(root: url, relative: relative)
        return (MediaAccess(url: file, release: { _ = scope }), root, relative, scope)
    }
    /// file:// URLs are accepted only under the two public sandbox roots, or with a matching lease.
    func acquireAccess(_ raw: String, token: String? = nil) throws -> MediaAccess {
        lock.lock(); defer { lock.unlock() }
        if let token = token, let lease = leases[token], URL(string: raw)?.standardizedFileURL == lease.url.standardizedFileURL {
            let scope = lease.scope
            return MediaAccess(url: lease.url, release: { _ = scope })
        }
        if URL(string: raw)?.scheme == "xlist-local" { return try access(raw).0 }
        guard let file = URL(string: raw), file.isFileURL else { throw NativeFailure("ACCESS_FAILED") }
        for root in rootsById.values where root.bookmark == nil {
            guard let url = root.url else { continue }
            let base = url.standardizedFileURL.resolvingSymlinksInPath()
            let path = file.standardizedFileURL.path
            if path.hasPrefix(base.path + "/") {
                let relative = String(path.dropFirst(base.path.count + 1))
                return try access(uri(root.id, relative)).0
            }
        }
        throw NativeFailure("ACCESS_FAILED")
    }
    private func coordinated<T>(_ url: URL, write: Bool = false, options: NSFileCoordinator.WritingOptions = [], action: (URL) throws -> T) throws -> T {
        var failure: NSError?
        var outcome: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if write {
            coordinator.coordinate(writingItemAt: url, options: options, error: &failure) { path in outcome = Result { try action(path) } }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { path in outcome = Result { try action(path) } }
        }
        if let failure = failure { throw failure }
        guard let outcome = outcome else { throw NativeFailure("ACCESS_FAILED") }
        return try outcome.get()
    }
    private func coordinatedPair<T>(_ source: URL, destination: URL, moving: Bool,
                                     action: (NSFileCoordinator, URL, URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var failure: NSError?
        var outcome: Result<T, Error>?
        if moving {
            coordinator.coordinate(writingItemAt: source, options: .forMoving,
                writingItemAt: destination, options: [], error: &failure) { from, to in
                outcome = Result { try action(coordinator, from, to) }
            }
        } else {
            coordinator.coordinate(readingItemAt: source, options: [],
                writingItemAt: destination, options: [], error: &failure) { from, to in
                outcome = Result { try action(coordinator, from, to) }
            }
        }
        if let failure = failure { throw failure }
        guard let outcome = outcome else { throw NativeFailure("ACCESS_FAILED") }
        return try outcome.get()
    }
    private func validateCoordinated(_ url: URL, root: URL, allowRoot: Bool = false) throws {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let path = url.standardizedFileURL.path
        guard (allowRoot && path == base.path) || path.hasPrefix(base.path + "/") else { throw NativeFailure("INVALID_PATH") }
        let relative = path == base.path ? "" : String(path.dropFirst(base.path.count + 1))
        guard try safeURL(root: base, relative: relative).path == path else { throw NativeFailure("INVALID_PATH") }
    }
    private func relativePath(_ url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        return url.standardizedFileURL.path == base ? "" : String(url.standardizedFileURL.path.dropFirst(base.count + 1))
    }
    private func entry(_ url: URL, root: Root, relative: String) throws -> [String: Any] {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw NativeFailure("INVALID_PATH") }
        return ["uri": uri(root.id, relative), "treeUri": uri(root.id),
                "name": relative.isEmpty ? root.name : url.lastPathComponent,
                "isDirectory": values.isDirectory == true, "size": values.fileSize ?? 0,
                "modified": Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000), "accessible": true]
    }
    private func rawURI(_ args: [String: Any]) throws -> String {
        if let raw = args["uri"] as? String { return raw }
        if let id = args["rootId"] as? String { return uri(id, args["relPath"] as? String ?? "") }
        throw NativeFailure("INVALID_ARGS")
    }
    private func validName(_ args: [String: Any]) throws -> String {
        guard let name = args["name"] as? String, !name.isEmpty, name.count <= 240,
              name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0") else {
            throw NativeFailure("INVALID_ARGS")
        }
        return name
    }
    /// Photos imports the original file without a full UIImage allocation.
    private func saveImageFile(_ args: [String: Any], reply: NativeReply) throws {
        guard let raw = args["url"] as? String, let url = URL(string: raw), url.isFileURL else { throw NativeFailure("INVALID_ARGS") }
        let safe = url.resolvingSymlinksInPath().standardizedFileURL
        var retained: Lease?
        if let token = args["accessToken"] as? String {
            lock.lock(); retained = leases[token]; lock.unlock()
            guard let lease = retained, lease.url.resolvingSymlinksInPath().standardizedFileURL == safe else { throw NativeFailure("ACCESS_FAILED") }
        } else {
            let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                appropriateFor: nil, create: false)
            let managed = caches.appendingPathComponent("xlist_image_previews", isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path + "/"
            guard safe.path.hasPrefix(managed) else { throw NativeFailure("ACCESS_FAILED") }
        }
        let values = try safe.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true,
              CGImageSourceCreateWithURL(safe as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else { throw NativeFailure("UNSUPPORTED_FORMAT") }
        let save: (PHAuthorizationStatus) -> Void = { status in
            let allowed: Bool
            if #available(iOS 14.0, *) { allowed = status == .authorized || status == .limited }
            else { allowed = status == .authorized }
            guard allowed else { reply.fail(NativeFailure("PERMISSION_DENIED")); return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: safe, options: nil)
            }, completionHandler: { success, error in
                _ = retained // Keep the security scope until Photos finishes its read.
                if success { reply.send(["isSuccess": true]) }
                else { reply.fail(error ?? NativeFailure("ACCESS_FAILED")) }
            })
        }
        if #available(iOS 14.0, *) {
            let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .notDetermined { PHPhotoLibrary.requestAuthorization(for: .addOnly, handler: save) }
            else { save(status) }
        } else {
            let status = PHPhotoLibrary.authorizationStatus()
            if status == .notDetermined { PHPhotoLibrary.requestAuthorization(save) }
            else { save(status) }
        }
    }

    private func handle(_ method: String, args: [String: Any], reply: NativeReply) throws {
        if method == "saveImageFile" { try saveImageFile(args, reply: reply); return }
        if method == "roots" {
            lock.lock(); defer { lock.unlock() }
            let rows: [[String: Any]] = rootsById.values.sorted { $0.id < $1.id }.map { root in
                var accessible = false
                if let (access, _, _, _) = try? self.access(uri(root.id)) {
                    defer { access.releaseAccess() }
                    accessible = (try? coordinated(access.url) { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }) == true
                }
                return ["uri": uri(root.id), "treeUri": uri(root.id), "name": root.name,
                 "isDirectory": true, "accessible": accessible, "builtin": root.bookmark == nil]
            }
            reply.send(rows); return
        }
        if method == "releaseMedia" {
            lock.lock(); defer { lock.unlock() }
            if let token = args["accessToken"] as? String { leases.removeValue(forKey: token) }
            reply.send(nil); return
        }
        if method == "removeRoot" {
            lock.lock(); defer { lock.unlock() }
            let (root, relative) = try location(args["treeUri"] as? String ?? rawURI(args))
            guard root.bookmark != nil, relative.isEmpty else { throw NativeFailure("PROTECTED_ROOT") }
            rootsById.removeValue(forKey: root.id)
            do { try saveRoots() } catch { rootsById[root.id] = root; throw error }
            reply.send(nil); return
        }
        let raw = try rawURI(args)
        let (access, root, relative, scope) = try self.access(raw)
        defer { access.releaseAccess() }
        let url = access.url
        if method == "resolveMedia" || method == "acquireMedia" {
            let actual = try coordinated(url) { path -> URL in
                try self.validateCoordinated(path, root: scope.url)
                let values = try path.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { throw NativeFailure("INVALID_ARGS") }
                return path
            }
            let token = UUID().uuidString
            lock.lock(); leases[token] = Lease(url: actual, scope: scope); lock.unlock()
            reply.send(["url": actual.absoluteString, "accessToken": token]); return
        }
        if method == "list" {
            let rows = try coordinated(url) { directory -> [[String: Any]] in
                try self.validateCoordinated(directory, root: scope.url, allowRoot: true)
                let children = try FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                guard children.count <= 10000 else { throw NativeFailure("DIRECTORY_TOO_LARGE") }
                return children.compactMap { child in
                    let childRelative = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                    guard let safe = try? self.safeURL(root: scope.url, relative: childRelative) else { return nil }
                    return try? self.entry(safe, root: root, relative: childRelative)
                }
            }
            reply.send(rows); return
        }
        if method == "stat" {
            reply.send(try coordinated(url) { path in
                try self.validateCoordinated(path, root: scope.url, allowRoot: true)
                return try self.entry(path, root: root, relative: relative)
            }); return
        }
        if method == "image" {
            let width = min(1024, max(1, (args["maxWidth"] as? Int) ?? 512))
            let height = min(1024, max(1, (args["maxHeight"] as? Int) ?? 512))
            let data: Data = try coordinated(url) { path in
                try self.validateCoordinated(path, root: scope.url)
                guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                        [kCGImageSourceCreateThumbnailFromImageAlways: true,
                         kCGImageSourceCreateThumbnailWithTransform: true,
                         kCGImageSourceThumbnailMaxPixelSize: max(width, height)] as CFDictionary),
                      let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
                    throw NativeFailure("DECODE_FAILED")
                }
                return data
            }
            reply.send(FlutterStandardTypedData(bytes: data)); return
        }
        if ["readRange", "text", "plist", "sqliteTables", "sqliteRows"].contains(method) {
            let output = try coordinated(url) { path -> Any in
                try self.validateCoordinated(path, root: scope.url)
                if method == "sqliteTables" || method == "sqliteRows" { try self.inspector.requireRollbackDatabase(path) }
                return try self.inspector.inspect(method, url: path, args: args)
            }
            reply.send(output); return
        }
        if method == "open" || method == "share" {
            let retained = MediaAccess(url: url, release: { _ = scope })
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let controller = self.controller else { reply.fail(NativeFailure("UNAVAILABLE")); return }
                guard controller.presentedViewController == nil else { reply.fail(NativeFailure("BUSY")); return }
                if method == "share" {
                    let activity = UIActivityViewController(activityItems: [retained.url], applicationActivities: nil)
                    activity.popoverPresentationController?.sourceView = controller.view
                    activity.popoverPresentationController?.sourceRect = CGRect(x: controller.view.bounds.midX,
                        y: controller.view.bounds.midY, width: 1, height: 1)
                    activity.completionWithItemsHandler = { _, _, _, error in
                        retained.releaseAccess()
                        if let error = error { reply.fail(error) }
                        else { reply.send(nil) }
                    }
                    controller.present(activity, animated: true)
                } else {
                    self.documentAccess?.releaseAccess()
                    self.documentAccess = retained
                    let preview = UIDocumentInteractionController(url: retained.url)
                    self.documentController = preview
                    preview.delegate = self
                    if preview.presentPreview(animated: true) { reply.send(nil) }
                    else { self.documentAccess = nil; self.documentController = nil; reply.fail(NativeFailure("UNSUPPORTED_FORMAT")) }
                }
            }
            return
        }
        if method == "mkdir" {
            let name = try validName(args)
            let row = try coordinated(url, write: true) { parent -> [String: Any] in
                try self.validateCoordinated(parent, root: scope.url, allowRoot: true)
                let target = parent.appendingPathComponent(name, isDirectory: true)
                try self.validateCoordinated(target, root: scope.url)
                guard !FileManager.default.fileExists(atPath: target.path) else { throw NativeFailure("CONFLICT") }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: nil)
                return try self.entry(target, root: root, relative: self.relativePath(target, root: scope.url))
            }
            reply.send(row); return
        }
        guard !relative.isEmpty else { throw NativeFailure("PROTECTED_ROOT") }
        if method == "delete" {
            try coordinated(url, write: true, options: .forDeleting) { path in
                try self.validateCoordinated(path, root: scope.url)
                try FileManager.default.removeItem(at: path)
            }
            reply.send(nil); return
        }
        if method == "rename" {
            let name = try validName(args)
            let parent = (relative as NSString).deletingLastPathComponent
            let renamed = parent.isEmpty ? name : parent + "/" + name
            let destination = try safeURL(root: scope.url, relative: renamed)
            let row = try coordinatedPair(url, destination: destination, moving: true) { coordinator, source, target -> [String: Any] in
                try self.validateCoordinated(source, root: scope.url)
                try self.validateCoordinated(target, root: scope.url)
                guard !FileManager.default.fileExists(atPath: target.path) else { throw NativeFailure("CONFLICT") }
                try FileManager.default.moveItem(at: source, to: target)
                coordinator.item(at: source, didMoveTo: target)
                return try self.entry(target, root: root, relative: self.relativePath(target, root: scope.url))
            }
            reply.send(row); return
        }
        if method == "copy" || method == "move" {
            guard let destinationURI = args["destinationUri"] as? String else { throw NativeFailure("INVALID_ARGS") }
            let (destinationAccess, destinationRoot, destinationRelative, destinationScope) = try self.access(destinationURI)
            defer { destinationAccess.releaseAccess() }
            let name = (args["name"] as? String) ?? url.lastPathComponent
            _ = try validName(["name": name])
            let childRelative = destinationRelative.isEmpty ? name : destinationRelative + "/" + name
            let destination = try safeURL(root: destinationScope.url, relative: childRelative)
            guard destination.path != url.path, !destination.path.hasPrefix(url.path + "/") else { throw NativeFailure("INVALID_PATH") }
            let row = try coordinatedPair(url, destination: destination, moving: method == "move") { coordinator, source, target -> [String: Any] in
                    try self.validateCoordinated(source, root: scope.url)
                    try self.validateCoordinated(target, root: destinationScope.url)
                    guard target.path != source.path, !target.path.hasPrefix(source.path + "/") else { throw NativeFailure("INVALID_PATH") }
                    guard !FileManager.default.fileExists(atPath: target.path) else { throw NativeFailure("CONFLICT") }
                    try self.validateTree(source)
                    let temporary = target.deletingLastPathComponent().appendingPathComponent(".xlist-copy-" + UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    try FileManager.default.copyItem(at: source, to: temporary)
                    try self.verifyCopy(source, temporary)
                    try FileManager.default.moveItem(at: temporary, to: target)
                    if method == "move" {
                        do {
                            try FileManager.default.removeItem(at: source)
                            coordinator.item(at: source, didMoveTo: target)
                        }
                        catch { throw NativeFailure("MOVE_PARTIAL_SOURCE_RETAINED") }
                    }
                    return try self.entry(target, root: destinationRoot, relative: self.relativePath(target, root: destinationScope.url))
            }
            reply.send(row); return
        }
        reply.send(FlutterMethodNotImplemented)
    }
    private func verifyCopy(_ source: URL, _ destination: URL) throws {
        let original = try manifest(source)
        guard original == (try manifest(destination)) else { throw NativeFailure("COPY_FAILED") }
        let directory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let deadline = Date().addingTimeInterval(60)
        for (relative, size) in original where size >= 0 {
            let first = directory ? source.appendingPathComponent(relative) : source
            let second = directory ? destination.appendingPathComponent(relative) : destination
            let input = try BoundedFileReader(first)
            let copy = try BoundedFileReader(second)
            guard input.size == size, copy.size == size else { throw NativeFailure("COPY_FAILED") }
            var offset: Int64 = 0
            while offset < size {
                guard Date() < deadline else { throw NativeFailure("COPY_TIMEOUT") }
                let a = try input.read(offset: offset, length: 65536)
                let b = try copy.read(offset: offset, length: 65536)
                guard !a.isEmpty, a == b else { throw NativeFailure("COPY_FAILED") }
                offset += Int64(a.count)
            }
        }
    }
    private func validateTree(_ url: URL) throws {
        _ = try manifest(url)
    }
    /// Bounded metadata verification also rejects symlinks nested in copied directories.
    private func manifest(_ url: URL) throws -> [String: Int64] {
        let manager = FileManager.default
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true else { throw NativeFailure("INVALID_PATH") }
        if values.isDirectory != true {
            guard values.isRegularFile == true else { throw NativeFailure("INVALID_FILE_TYPE") }
            return ["": Int64(values.fileSize ?? 0)]
        }
        var enumerationError: Error?
        guard let walker = manager.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [], errorHandler: { _, error in enumerationError = error; return false }) else {
            throw NativeFailure("ACCESS_FAILED")
        }
        let deadline = Date().addingTimeInterval(10)
        var result: [String: Int64] = [:]
        for case let child as URL in walker {
            if let error = enumerationError { throw error }
            guard result.count < 10000, Date() < deadline else { throw NativeFailure("DIRECTORY_TOO_LARGE") }
            let attributes = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attributes.isSymbolicLink != true, attributes.isDirectory == true || attributes.isRegularFile == true,
                  child.resolvingSymlinksInPath().path.hasPrefix(url.path + "/") else {
                throw NativeFailure("INVALID_PATH")
            }
            result[String(child.path.dropFirst(url.path.count + 1))] = attributes.isDirectory == true ? -1 : Int64(attributes.fileSize ?? 0)
        }
        if let error = enumerationError { throw error }
        return result
    }
    private func pick(folder: Bool, reply: NativeReply) {
        guard pickerReply == nil, let controller = controller,
              controller.presentedViewController == nil else { reply.fail(NativeFailure("BUSY")); return }
        let picker: UIDocumentPickerViewController
        if folder {
            if #available(iOS 13.0, *) {
                picker = UIDocumentPickerViewController(documentTypes: ["public.folder"], in: .open)
                pickerIsFolder = true
            } else {
                picker = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
                picker.title = "iOS 12：选择文件，复制导入我的文件"
                pickerIsFolder = false
            }
        } else {
            picker = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
            pickerIsFolder = false
        }
        pickerReply = reply
        picker.allowsMultipleSelection = false
        picker.delegate = self
        picker.presentationController?.delegate = nil
        controller.present(picker, animated: true)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pickerReply?.send(nil); pickerReply = nil
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let reply = pickerReply else { return }
        pickerReply = nil
        guard let url = urls.first else { reply.send(nil); return }
        let folder = pickerIsFolder
        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                if folder {
                    let access = try Scope(url: url, external: true)
                    defer { _ = access }
                    guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw NativeFailure("INVALID_ARGS") }
                    let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                    let id = UUID().uuidString.lowercased()
                    let root = Root(id: id, name: String(url.lastPathComponent.prefix(240)), url: nil, bookmark: bookmark)
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    self.rootsById[id] = root
                    do { try self.saveRoots() } catch { self.rootsById.removeValue(forKey: id); throw error }
                    reply.send(try self.entry(url, root: root, relative: ""))
                } else {
                    let (target, root, _, scope) = try self.access(self.uri("files"))
                    defer { target.releaseAccess() }
                    let relative = url.lastPathComponent
                    _ = try self.validName(["name": relative])
                    let destination = try self.safeURL(root: scope.url, relative: relative)
                    let row = try self.coordinatedPair(url, destination: destination, moving: false) { _, source, target -> [String: Any] in
                        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw NativeFailure("INVALID_PATH") }
                        try self.validateCoordinated(target, root: scope.url)
                        guard !FileManager.default.fileExists(atPath: target.path) else { throw NativeFailure("CONFLICT") }
                        try FileManager.default.copyItem(at: source, to: target)
                        return try self.entry(target, root: root, relative: self.relativePath(target, root: scope.url))
                    }
                    reply.send(row)
                }
            } catch { reply.fail(error) }
        }
    }
    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        return self.controller ?? UIViewController()
    }
    func documentInteractionControllerDidEndPreview(_ controller: UIDocumentInteractionController) {
        documentController = nil; documentAccess?.releaseAccess(); documentAccess = nil
    }
}
