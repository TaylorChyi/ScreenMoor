import Foundation
import CryptoKit
import Darwin

/// One-way import coordinator. The existing native PuraPhotos executable owns PhotoKit access.
final class BackendPhotos {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".puralink/photos", isDirectory: true)
    static let config = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".puralink/photos-library.path")
    private static let reserve: Int64 = 1024 * 1024 * 1024
    private let gallery: BackendGallery
    private let serial: String
    private let helper: URL
    private let workRoot: URL
    private let libraryConfig: URL
    private let writeTimeout: TimeInterval

    init(gallery: BackendGallery, serial: String, helper: URL,
         root: URL = BackendPhotos.root, config: URL = BackendPhotos.config,
         writeTimeout: TimeInterval = 30) {
        self.gallery = gallery
        self.serial = serial
        self.helper = helper
        workRoot = root
        libraryConfig = config
        self.writeTimeout = writeTimeout
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func key(_ serial: String, _ asset: BackendAsset) -> String {
        let identity = [serial, asset.album, asset.name, String(asset.size), String(asset.modified)]
            .joined(separator: "\0")
        // One small buffer per key, without a format operation for every byte.
        var hex = [UInt8]()
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(identity.utf8)) {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 15)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    static func configuredLibrary(_ config: URL = config) -> URL? {
        var info = stat()
        guard lstat(config.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 4096,
              let bytes = try? Data(contentsOf: config),
              var text = String(data: bytes, encoding: .utf8) else { return nil }
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty, !text.contains("\n"), !text.contains("\r"),
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasPrefix("/"), text.hasSuffix(".photoslibrary") else { return nil }
        let library = URL(fileURLWithPath: text)
        guard lstat(library.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return library
    }

    static func available() -> Bool { configuredLibrary() != nil }

    static func media(_ items: [BackendAsset], serial: String) -> [BackendAsset] {
        media(items, serial: serial, receipts: root.appendingPathComponent("imported.sha256"))
    }

    static func media(_ items: [BackendAsset], serial: String, receipts file: URL) -> [BackendAsset] {
        let keys = items.map { $0.video == true ? nil : key(serial, $0) }
        let receipts = try? PhotoReceipts(file: file, needed: Set(keys.compactMap { $0 }))
        return zip(items, keys).map { item, identifier in
            var entry = item
            entry.receipt = identifier.flatMap { receipts?.original($0) }
            return entry
        }
    }

    private static func ensureRoot(_ root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid() else { throw BackendError("照片导入目录不可用") }
    }

    private static func space(_ url: URL, itemSize: Int64) -> Bool {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        let free = Int64(info.f_bavail) * Int64(info.f_bsize)
        return itemSize > 0 && free - reserve >= itemSize
    }

    private static func reapAbandonedStages(_ root: URL, now: Date) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for dir in dirs where dir.lastPathComponent.hasPrefix("stage-v1-") {
            let suffix = dir.lastPathComponent.dropFirst("stage-v1-".count)
            guard let end = suffix.firstIndex(of: "-"),
                  let pid = Int32(suffix[..<end]), pid > 0,
                  !suffix[suffix.index(after: end)...].isEmpty,
                  suffix[suffix.index(after: end)...].allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }) else { continue }
            if kill(pid, 0) == 0 || errno != ESRCH { continue }
            var info = stat()
            guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o777 == 0o700,
                  now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 3600,
                  let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
                  entries.count <= 1 else { continue }
            if let file = entries.first {
                var fileInfo = stat()
                guard lstat(file.path, &fileInfo) == 0,
                      fileInfo.st_mode & S_IFMT == S_IFREG else { continue }
                try? fm.removeItem(at: file)
            }
            try? fm.removeItem(at: dir)
        }
    }

    private static func shouldPrompt(root: URL, serial: String, previousImport: Bool, manual: Bool) -> Bool {
        let hash = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
        let marker = root.appendingPathComponent("photos-requested-" + hash)
        let fd = open(marker.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if fd >= 0 { close(fd); return manual || !previousImport }
        return manual
    }

    func sync(manual: Bool, active: @escaping @Sendable () -> Bool,
              progress: @Sendable (String) -> Void,
              indexed: @Sendable ([BackendAsset]) -> Void) throws -> String {
        do {
            return try performSync(manual: manual, active: active, progress: progress, indexed: indexed)
        } catch let error as BackendError where error.message == "同步已暂停" {
            return "同步已暂停"
        }
    }

    private func performSync(manual: Bool, active: @escaping @Sendable () -> Bool,
                             progress: @Sendable (String) -> Void,
                             indexed: @Sendable ([BackendAsset]) -> Void) throws -> String {
        guard let library = Self.configuredLibrary(libraryConfig) else {
            return "请配置可用的系统照片图库路径：~/.puralink/photos-library.path"
        }
        try Self.ensureRoot(workRoot)
        Self.reapAbandonedStages(workRoot, now: Date())
        let lockURL = workRoot.appendingPathComponent("import.lock")
        let lock = open(lockURL.path, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw BackendError("照片导入目录不可用") }
        defer { flock(lock, LOCK_UN); close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return "照片同步正在进行" }

        let all = try gallery.list()
        indexed(all)
        if all.isEmpty { return "暂无可同步的本地照片或视频" }
        let keys = all.map { Self.key(serial, $0) }
        let log = try PhotoReceipts(file: workRoot.appendingPathComponent("imported.sha256"), needed: Set(keys))
        let pending = all.indices.filter { !log.known(keys[$0]) }
        if !active() { return "同步已暂停" }
        var added = 0
        var skipped = all.count - pending.count
        var failed = 0
        var albumCounts: String?

        // A single helper builds its PhotoKit index once. Bounded chunks carry only the manifest.
        let chunkSize = 4096
        let photos = try PhotosPipe(executable: helper, active: active, writeTimeout: writeTimeout)
        defer { photos.close() }
        try photos.send(["manifest": "begin"])
        for start in stride(from: 0, to: pending.count, by: chunkSize) {
            if !active() { return "同步已暂停" }
            let group = pending[start..<min(start + chunkSize, pending.count)]
            try photos.send(["manifest": "chunk", "items": group.map { index in
                ["name": all[index].name, "size": all[index].size] as [String: Any]
            }] as [String: Any])
        }
        try photos.send(["manifest": "end"])
        let status = try photos.read()
        guard status == "undetermined" || status == "determined" else { throw BackendError("无法读取照片授权状态") }
        if status == "undetermined" {
            if !Self.shouldPrompt(root: workRoot, serial: serial, previousImport: skipped > 0, manual: manual) {
                return pending.isEmpty ? "无新增" : "按 ⇧⌘R 授权访问 Apple 照片以继续同步"
            }
            try photos.send(true)
        }
        while true {
            let state = try photos.read()
            if state == "ready" { break }
            if state.hasPrefix("album "), pending.isEmpty { return "无新增 · 相簿中有 " + Self.albumDescription(state) }
            if state == "no-album" { return "无新增 · 未找到华为手机相簿" }
            if state == "denied" { return "请在系统设置中允许 ScreenMoor 完全访问照片" }
            if state == "authorizing" { progress("请在 macOS 弹窗中允许完全访问照片，以便去重") }
            else if state.hasPrefix("scan ") { progress("正在核对 Apple 照片 · " + state.dropFirst(5)) }
            else if state == "indexing" { progress("正在核对 Apple 照片中的原件") }
            else { throw BackendError("照片图库未返回有效状态") }
        }
        for (index, itemIndex) in pending.enumerated() {
            let item = all[itemIndex]
            if !active() { return "同步已暂停" }
            guard Self.configuredLibrary(libraryConfig) == library else { return "照片图库路径不可用或已改变，同步已暂停" }
            guard Self.space(workRoot, itemSize: item.size), Self.space(library, itemSize: item.size) else {
                return "存储空间不足，同步已暂停"
            }
            progress("正在同步到 Apple 照片 · \(index + 1) / \(pending.count)  ·  新增 \(added)")
            let stage = workRoot.appendingPathComponent("stage-v1-\(getpid())-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: stage) }
            let original = stage.appendingPathComponent(item.name)
            do { try gallery.download(item, to: original) }
            catch {
                if !active() { return "同步已暂停" }
                failed += 1
                continue
            }
            if !active() { return "同步已暂停" }
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(item.modified))],
                ofItemAtPath: original.path)
            let hash = try BackendGallery.digest(original)
            var result = "exists"
            if !log.confirmed(hash) {
                if !active() || Self.configuredLibrary(libraryConfig) != library { return "同步已暂停" }
                try photos.send(["path": original.path, "video": item.video == true, "digest": hash] as [String: Any])
                result = try photos.read()
            }
            if result == "added" { added += 1 }
            else if result == "exists" { skipped += 1 }
            else { failed += 1; continue }
            try log.record(keys[itemIndex], hash)
        }
        if !pending.isEmpty {
            try photos.send(["path": "", "video": false, "digest": ""] as [String: Any])
            albumCounts = try? photos.read()
        }
        let summary = "新增 \(added) 项 · 已有 \(skipped) 项"
        if failed > 0 { return summary + " · 待重试 \(failed) 项" }
        if let albumCounts, albumCounts.hasPrefix("album ") {
            return summary + " · 相簿 " + Self.albumDescription(albumCounts)
        }
        return summary
    }

    private static func albumDescription(_ status: String) -> String {
        let parts = status.split(separator: " ")
        guard parts.count == 3, Int(parts[1]) != nil, Int(parts[2]) != nil else { return "" }
        return "\(parts[1]) 张照片、\(parts[2]) 个视频"
    }
}

private final class PhotoReceipts {
    private let file: URL
    private let needed: Set<String>
    private var originals: [String: String] = [:]
    private var hashes: Set<String> = []
    private static let hashLimit = 200_000

    init(file: URL, needed: Set<String>) throws {
        self.file = file
        self.needed = needed
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return }; throw BackendError("无法读取导入记录") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw BackendError("导入记录无效") }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var line: [UInt8] = []
        line.reserveCapacity(130)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 { if errno == EINTR { continue }; throw BackendError("无法读取导入记录") }
            if count == 0 { break }
            for byte in buffer.prefix(count) {
                if byte == 10 {
                    ingest(line)
                    line.removeAll(keepingCapacity: true)
                } else if line.count < 130 { line.append(byte) }
            }
        }
        if !line.isEmpty { ingest(line) }
    }

    private func ingest(_ bytes: [UInt8]) {
        guard bytes.count == 129, bytes[64] == 32,
              bytes[0..<64].allSatisfy(Self.hex), bytes[65..<129].allSatisfy(Self.hex) else { return }
        let key = String(decoding: bytes[0..<64], as: UTF8.self)
        let hash = String(decoding: bytes[65..<129], as: UTF8.self)
        if needed.contains(key) { originals[key] = hash }
        if hashes.count < Self.hashLimit { hashes.insert(hash) }
    }

    private static func hex(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (97...102).contains(byte) }
    func known(_ key: String) -> Bool { originals[key] != nil }
    func original(_ key: String) -> String? { originals[key] }
    func confirmed(_ hash: String) -> Bool { hashes.contains(hash) }

    func record(_ key: String, _ hash: String) throws {
        guard key.utf8.count == 64, hash.utf8.count == 64,
              key.utf8.allSatisfy(Self.hex), hash.utf8.allSatisfy(Self.hex) else {
            throw BackendError("导入记录无效")
        }
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw BackendError("无法保存导入记录") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw BackendError("导入记录无效")
        }
        let bytes = Array((key + " " + hash + "\n").utf8)
        let complete = bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = write(fd, base.advanced(by: offset), raw.count - offset)
                if count < 0 { if errno == EINTR { continue }; return false }
                if count == 0 { return false }
                offset += count
            }
            return true
        }
        guard complete, fsync(fd) == 0 else { throw BackendError("无法保存导入记录") }
        originals[key] = hash
        if hashes.count < Self.hashLimit { hashes.insert(hash) }
    }
}

/// Bounded stdio protocol with active cancellation. The helper remains the sole PhotoKit writer.
private final class PhotosPipe {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let active: @Sendable () -> Bool
    private let writeTimeout: TimeInterval
    private var pending = Data()
    private var closed = false

    init(executable: URL, active: @escaping @Sendable () -> Bool,
         writeTimeout: TimeInterval) throws {
        self.active = active
        guard writeTimeout > 0 && writeTimeout <= 120 else { throw BackendError("照片服务写入超时无效") }
        self.writeTimeout = writeTimeout
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let fd = input.fileHandleForWriting.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
            process.terminate()
            throw BackendError("照片服务管道不可用")
        }
    }

    func send(_ value: Any) throws {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              data.count <= 4 * 1024 * 1024 else {
            throw BackendError("照片导入请求过大")
        }
        let line = data + Data([10])
        let fd = input.fileHandleForWriting.fileDescriptor
        let deadline = Date().addingTimeInterval(writeTimeout)
        try line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                guard active() else { throw BackendError("同步已暂停") }
                guard Date() < deadline else { throw BackendError("照片服务写入超时") }
                let count = Darwin.write(fd, base.advanced(by: offset),
                                         min(raw.count - offset, 16 * 1024))
                if count > 0 { offset += count; continue }
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EAGAIN {
                    var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let remaining = max(1, min(100, Int(deadline.timeIntervalSinceNow * 1000)))
                    if poll(&item, 1, Int32(remaining)) < 0 && errno != EINTR {
                        throw BackendError("照片服务连接中断")
                    }
                    if item.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 {
                        throw BackendError("照片服务连接中断")
                    }
                    continue
                }
                throw BackendError("照片服务连接中断")
            }
        }
    }

    func read() throws -> String {
        let fd = output.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(15 * 60)
        while Date() < deadline {
            if let newline = pending.firstIndex(of: 10) {
                let line = pending.prefix(upTo: newline)
                pending.removeSubrange(...newline)
                guard let text = String(data: line, encoding: .utf8) else { throw BackendError("照片服务响应无效") }
                return text
            }
            guard active() else { throw BackendError("同步已暂停") }
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pollFD, 1, 500)
            if ready < 0 { if errno == EINTR { continue }; throw BackendError("照片服务连接中断") }
            if ready == 0 { continue }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count <= 0 { throw BackendError("照片服务连接中断") }
            pending.append(contentsOf: bytes.prefix(count))
            if pending.firstIndex(of: 10) == nil && pending.count > 4096 {
                throw BackendError("照片服务响应过长")
            }
        }
        throw BackendError("照片服务响应超时")
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            let naturalExit = Date().addingTimeInterval(0.25)
            while process.isRunning && Date() < naturalExit { Thread.sleep(forTimeInterval: 0.01) }
        }
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        try? output.fileHandleForReading.close()
    }

    deinit { close() }
}
