import Foundation
import CoreFoundation
import SQLite3
import Flutter
import Darwin

/// iOS 12-safe I/O: Foundation's legacy FileHandle can raise ObjC exceptions.
final class BoundedFileReader {
    private let descriptor: Int32
    let size: Int64
    init(_ url: URL) throws {
        var fd: Int32
        repeat { fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) } while fd < 0 && errno == EINTR
        guard fd >= 0 else { throw NativeFailure("READ_FAILED") }
        var info = stat()
        var status: Int32
        repeat { status = fstat(fd, &info) } while status < 0 && errno == EINTR
        guard status == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_size >= 0 else {
            Darwin.close(fd)
            throw NativeFailure("INVALID_FILE_TYPE")
        }
        descriptor = fd
        size = Int64(info.st_size)
    }
    deinit { Darwin.close(descriptor) }
    func read(offset: Int64, length: Int) throws -> Data {
        guard offset >= 0, offset <= size, length >= 0, length <= 65536 else { throw NativeFailure("INVALID_ARGS") }
        let count = Int(min(Int64(length), size - offset))
        var data = Data(count: count)
        var consumed = 0
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            while consumed < count {
                let result = pread(descriptor, buffer.baseAddress!.advanced(by: consumed), count - consumed, off_t(offset + Int64(consumed)))
                if result < 0 && errno == EINTR { continue }
                guard result >= 0 else { throw NativeFailure("READ_FAILED") }
                if result == 0 { break }
                consumed += result
            }
        }
        data.count = consumed
        return data
    }
}

/// Pure read-only inspector. Callers supply an already scoped, coordinated URL.
final class FileInspectorBridge {
    private final class Budget {
        let deadline = Date().addingTimeInterval(0.6)
    }
    func inspect(_ method: String, url: URL, args: [String: Any]) throws -> Any {
        let input = try BoundedFileReader(url)
        if method == "readRange" || method == "text" {
            let offset = (args["offset"] as? NSNumber)?.int64Value ?? 0
            let length = (args["length"] as? Int) ?? (method == "text" ? 65536 : 4096)
            guard offset >= 0, length > 0, length <= 65536 else { throw NativeFailure("INVALID_ARGS") }
            let size = input.size
            let bytes = try input.read(offset: offset, length: length)
            guard !bytes.isEmpty || offset == size else { throw NativeFailure("READ_FAILED") }
            if method == "text" { return FlutterStandardTypedData(bytes: bytes) }
            return ["bytes": FlutterStandardTypedData(bytes: bytes), "offset": offset,
                    "size": size, "eof": offset + Int64(bytes.count) >= size]
        }
        if method == "plist" {
            guard input.size <= 2 * 1024 * 1024 else { throw NativeFailure("FILE_TOO_LARGE") }
            var data = Data()
            while Int64(data.count) < input.size {
                let bytes = try input.read(offset: Int64(data.count), length: 65536)
                guard !bytes.isEmpty else { throw NativeFailure("READ_FAILED") }
                data.append(bytes)
            }
            let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            var nodes = 0
            var truncated = false
            var outputBytes = 0
            let tree = treeValue(value, depth: 0, nodes: &nodes, bytes: &outputBytes, truncated: &truncated)
            return ["tree": tree, "truncated": truncated]
        }
        if method == "sqliteTables" || method == "sqliteRows" {
            return try database(url, method: method, args: args)
        }
        throw NativeFailure("INVALID_ARGS")
    }
    private func treeValue(_ value: Any, depth: Int, nodes: inout Int, bytes: inout Int, truncated: inout Bool) -> [String: Any] {
        // Callers reserve room before descending; placeholders consume a node too.
        nodes += 1
        bytes += 64
        if depth >= 16 && (value is [String: Any] || value is [Any]) {
            truncated = true
            bytes += 3
            return ["type": "string", "value": "…", "truncated": true]
        }
        if let dictionary = value as? [String: Any] {
            var children: [[String: Any]] = []
            for key in dictionary.keys.sorted() {
                if nodes >= 2000 || bytes + 128 >= 128 * 1024 { truncated = true; break }
                let displayKey = boundedString(key, limit: min(256, 128 * 1024 - bytes - 128))
                bytes += displayKey.utf8.count
                var child = treeValue(dictionary[key]!, depth: depth + 1, nodes: &nodes, bytes: &bytes, truncated: &truncated)
                child["key"] = displayKey
                if displayKey != key { truncated = true }
                children.append(child)
            }
            return ["type": "dict", "children": children]
        }
        if let array = value as? [Any] {
            var children: [[String: Any]] = []
            for item in array {
                if nodes >= 2000 || bytes + 128 >= 128 * 1024 { truncated = true; break }
                children.append(treeValue(item, depth: depth + 1, nodes: &nodes, bytes: &bytes, truncated: &truncated))
            }
            return ["type": "array", "children": children]
        }
        if let data = value as? Data {
            let text = boundedString(data.prefix(128).base64EncodedString(), limit: max(0, 128 * 1024 - bytes))
            bytes += text.utf8.count
            if data.count > 128 || text != data.prefix(128).base64EncodedString() { truncated = true }
            return ["type": "data", "value": text, "size": data.count]
        }
        if let date = value as? Date {
            let text = ISO8601DateFormatter().string(from: date)
            bytes += text.utf8.count
            return ["type": "date", "value": text]
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return ["type": "bool", "value": number.boolValue] }
            let type = String(cString: number.objCType)
            return ["type": ["f", "d"].contains(type) ? "double" : "int", "value": number]
        }
        let string = (value as? String) ?? ""
        let text = boundedString(string, limit: min(2048, max(0, 128 * 1024 - bytes)))
        if text != string { truncated = true }
        bytes += text.utf8.count
        return ["type": "string", "value": text]
    }
    private func boundedString(_ value: String, limit: Int) -> String {
        var result = "", size = 0
        for scalar in value.unicodeScalars {
            let text = String(scalar)
            guard size + text.utf8.count <= limit else { break }
            result += text; size += text.utf8.count
        }
        return result
    }
    /// Refuse WAL before SQLite can create shared-memory files in the source directory.
    func requireRollbackDatabase(_ url: URL) throws {
        let input = try BoundedFileReader(url)
        let header = try input.read(offset: 0, length: 20)
        if header.count >= 20 && (header[18] == 2 || header[19] == 2) {
            throw NativeFailure("SQLITE_WAL_READONLY")
        }
        for suffix in ["-wal", "-shm"] {
            var info = stat()
            var status: Int32
            repeat { status = lstat(url.path + suffix, &info) } while status < 0 && errno == EINTR
            guard status < 0 && errno == ENOENT else { throw NativeFailure("SQLITE_WAL_READONLY") }
        }
    }
    private func quote(_ name: String) -> String { return "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    private func sqliteFailure(_ db: OpaquePointer) -> NativeFailure {
        let message = String(cString: sqlite3_errmsg(db)).lowercased()
        return NativeFailure(message.contains("wal") || message.contains("shm") ? "SQLITE_WAL_READONLY" : "SQLITE_READ_FAILED")
    }
    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let valid = statement else {
            if let statement = statement { sqlite3_finalize(statement) }
            throw sqliteFailure(db)
        }
        return valid
    }
    private func tableNames(_ db: OpaquePointer) throws -> [String] {
        let statement = try prepare(db, "SELECT name FROM sqlite_master WHERE type='table' AND rootpage>0 AND name NOT LIKE 'sqlite_%' ORDER BY name LIMIT 101")
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            if let pointer = sqlite3_column_text(statement, 0) {
                let name = String(cString: pointer)
                guard name.utf8.count <= 256 else { throw NativeFailure("SQLITE_LIMIT") }
                names.append(name)
            }
            guard names.count <= 100 else { throw NativeFailure("SQLITE_LIMIT") }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw sqliteFailure(db) }
        return names
    }
    private func database(_ url: URL, method: String, args: [String: Any]) throws -> Any {
        try requireRollbackDatabase(url)
        do { return try readDatabase(url, method: method, args: args) }
        catch {
            try requireRollbackDatabase(url)
            throw error
        }
    }
    private func readDatabase(_ url: URL, method: String, args: [String: Any]) throws -> Any {
        var database: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let db = database else {
            if let database = database { sqlite3_close(database) }
            throw NativeFailure(FileManager.default.fileExists(atPath: url.path + "-wal") ? "SQLITE_WAL_READONLY" : "SQLITE_OPEN_FAILED")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 250)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1024 * 1024)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 64)
        sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 16384)
        let budget = Budget()
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            withExtendedLifetime(budget) {}
        }
        sqlite3_progress_handler(db, 500, { pointer -> Int32 in
            guard let pointer = pointer else { return 1 }
            let budget = Unmanaged<Budget>.fromOpaque(pointer).takeUnretainedValue()
            return Date() >= budget.deadline ? 1 : 0
        }, Unmanaged.passUnretained(budget).toOpaque())
        guard sqlite3_exec(db, "PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK else { throw sqliteFailure(db) }
        if sqlite3_libversion_number() >= 3031000 {
            guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF;", nil, nil, nil) == SQLITE_OK else { throw sqliteFailure(db) }
        }
        let names = try tableNames(db)
        if method == "sqliteTables" { return ["tables": names, "readOnly": true] }
        guard let table = args["table"] as? String, names.contains(table),
              let offset = args["offset"] as? Int, offset >= 0, offset <= 1000000,
              let limit = args["limit"] as? Int, limit >= 1, limit <= 50,
              args["sql"] == nil else { throw NativeFailure("INVALID_ARGS") }
        let statement = try prepare(db, "SELECT * FROM \(quote(table)) LIMIT \(limit + 1) OFFSET \(offset)")
        defer { sqlite3_finalize(statement) }
        let count = Int(sqlite3_column_count(statement))
        guard count > 0, count <= 64 else { throw NativeFailure("SQLITE_LIMIT") }
        let columns: [[String: String]] = (0..<count).map { index in
            let i = Int32(index)
            return ["name": String(cString: sqlite3_column_name(statement, i)),
                    "type": sqlite3_column_decltype(statement, i).map { String(cString: $0) } ?? ""]
        }
        var rows: [[Any]] = []
        var bytes = 0
        var truncated = false
        var more = false
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if rows.count >= limit { more = true; break }
            var row: [Any] = []
            for column in 0..<count {
                let i = Int32(column)
                if sqlite3_column_type(statement, i) == SQLITE_NULL { row.append(NSNull()); continue }
                let length = Int(sqlite3_column_bytes(statement, i))
                if length > 1024 { truncated = true }
                let value: String
                if sqlite3_column_type(statement, i) == SQLITE_BLOB {
                    if let pointer = sqlite3_column_blob(statement, i) {
                        value = Data(bytes: pointer, count: min(length, 64)).map { String(format: "%02x", $0) }.joined()
                    } else { value = "" }
                    if length > 64 { truncated = true }
                } else if let pointer = sqlite3_column_text(statement, i) {
                    let text = String(decoding: UnsafeBufferPointer(start: pointer, count: min(length, 1024)), as: UTF8.self)
                    value = boundedString(text, limit: 1024)
                    if value != text { truncated = true }
                } else { value = "" }
                bytes += value.utf8.count
                row.append(value)
            }
            if bytes > 128 * 1024 { truncated = true; more = true; break }
            rows.append(row)
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE || step == SQLITE_ROW else { throw sqliteFailure(db) }
        return ["columns": columns, "rows": rows, "offset": offset, "nextOffset": offset + rows.count, "hasMore": more,
                "truncated": truncated, "readOnly": true]
    }
}
