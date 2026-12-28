import Foundation
import CryptoKit
import Darwin

/// Public HarmonyOS Photo projection. Paths are assembled only from validated components.
final class BackendGallery {
    static let root = "/mnt/data/100/media_fuse/Photo"
    private static let imageTypes: Set<String> = ["png", "jpeg", "jpg", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff", "dng", "avif"]
    private static let videoTypes: Set<String> = ["mp4", "m4v", "mov", "3gp", "mkv", "webm"]
    private let device: BackendDevice
    private let serial: String

    init(device: BackendDevice, serial: String) {
        self.device = device
        self.serial = serial
    }

    private static func component(_ text: String) throws -> String {
        try BackendPath.component(text)
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func remote(_ item: BackendAsset) throws -> String {
        root + "/" + (try component(item.album)) + "/" + (try component(item.name))
    }

    private static func verifiedParent(of file: URL) throws -> URL {
        let parent = file.standardizedFileURL.deletingLastPathComponent()
        guard parent.isFileURL, parent.path.hasPrefix("/") else { throw BackendError("目标目录不可用") }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in parent.pathComponents.dropFirst() {
            current.appendPathComponent(part, isDirectory: true)
            var info = stat()
            guard lstat(current.path, &info) == 0 else { throw BackendError("目标目录不可用") }
            if info.st_mode & S_IFMT == S_IFLNK {
                let expected = current.path == "/var" ? "/private/var"
                    : current.path == "/tmp" ? "/private/tmp" : ""
                var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
                guard !expected.isEmpty, realpath(current.path, &resolved) != nil,
                      String(decoding: resolved.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
                             as: UTF8.self) == expected else { throw BackendError("目标目录不可用") }
            } else if info.st_mode & S_IFMT != S_IFDIR {
                throw BackendError("目标目录不可用")
            }
        }
        return parent
    }

    private static func parseRow(_ row: Substring) -> BackendAsset? {
        let cleaned = row.last == "\r" ? row.dropLast() : row
        let pieces = cleaned.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard pieces.count == 3, Self.digits(pieces[0]),
              let size = Int64(pieces[0]), size > 0 else { return nil }
        guard let modified = Self.timestamp(pieces[1]),
              pieces[2].hasPrefix("./") else { return nil }
        let path = pieces[2].dropFirst(2)
        let pair = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pair.count == 2 else { return nil }
        do {
            let album = try component(String(pair[0]))
            let name = try component(String(pair[1]))
            let ext = (name as NSString).pathExtension.lowercased()
            guard imageTypes.contains(ext) || videoTypes.contains(ext) else { return nil }
            return BackendAsset(album: album, name: name, size: size,
                                modified: modified, video: videoTypes.contains(ext))
        } catch { return nil }
    }

    static func parse(_ listing: String) throws -> [BackendAsset] {
        let lines = listing.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "PURA_INDEX_DONE" else {
            throw BackendError("无法列出系统图库，请解锁手机并检查 USB 调试授权")
        }
        return lines.compactMap(parseRow).sorted {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.album < $1.album
        }
    }

    func list() throws -> [BackendAsset] {
        let command = "cd \(Self.root) && find . -type f -exec stat -c '%s %Y %n' {} + && echo PURA_INDEX_DONE"
        return try Self.parse(device.shell(serial: serial, command: command, timeout: 90, limit: 64 * 1024 * 1024))
    }

    func displayList() throws -> [BackendAsset] {
        let command = "cd \(Self.root) && find . -mindepth 2 -maxdepth 2 -type f -printf '%s %T@ %p\\n' && echo PURA_INDEX_DONE || echo PURA_INDEX_UNAVAILABLE"
        if let listing = try? device.shell(serial: serial, command: command, timeout: 90, limit: 64 * 1024 * 1024) {
            let lines = listing.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
            if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "PURA_INDEX_DONE",
               lines.dropLast().allSatisfy({ Self.rowShape($0) }) {
                return try Self.parse(listing)
            }
        }
        return try list()
    }

    private static func rowShape(_ line: Substring) -> Bool {
        let cleaned = line.last == "\r" ? line.dropLast() : line
        let parts = cleaned.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 && digits(parts[0]) && Int64(parts[0]) != nil
            && timestamp(parts[1]) != nil && parts[2].hasPrefix("./")
    }

    private static func digits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func timestamp(_ text: Substring) -> Int64? {
        let time = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard time.count <= 2, let seconds = time.first, digits(seconds),
              time.count == 1 || digits(time[1]) else { return nil }
        return Int64(seconds)
    }

    static func digest(_ file: URL) throws -> String {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw BackendError("无法读取原件") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw BackendError("原件无效")
        }
        var sha = SHA256()
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 { if errno == EINTR { continue }; throw BackendError("读取原件失败") }
            if count == 0 { break }
            sha.update(data: Data(buffer.prefix(count)))
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func download(_ item: BackendAsset, to destination: URL) throws {
        let remote = try Self.remote(item)
        let local = destination.standardizedFileURL
        guard local.isFileURL else { throw BackendError("目标路径无效") }
        let parent = try Self.verifiedParent(of: local)
        var parentInfo = stat()
        guard lstat(parent.path, &parentInfo) == 0, parentInfo.st_mode & S_IFMT == S_IFDIR else {
            throw BackendError("目标目录不可用")
        }
        var volume = statfs()
        guard statfs(parent.path, &volume) == 0,
              item.size > 0,
              Int64(volume.f_bavail) * Int64(volume.f_bsize) - 64 * 1024 * 1024 >= item.size else {
            throw BackendError("存储空间不足，下载已暂停")
        }
        var old = stat()
        if lstat(local.path, &old) == 0 { throw BackendError("目标文件已存在，请另选名称", conflict: true) }
        let stage = parent.appendingPathComponent(".screenmoor-\(UUID().uuidString).part")
        let fd = open(stage.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw BackendError("无法准备下载文件") }
        close(fd)
        defer { try? FileManager.default.removeItem(at: stage) }
        _ = try device.transfer(serial: serial, arguments: ["file", "recv", remote, stage.path], timeout: 600)
        var info = stat()
        guard lstat(stage.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw BackendError("未收到完整的原件，请刷新图库")
        }
        if info.st_size != item.size {
            let response = try device.shell(serial: serial,
                command: "sha256sum < \(Self.quote(remote))", timeout: 600, limit: 1024)
            let parts = response.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1] == "-", parts[0].count == 64,
                  parts[0].allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains(String($0))) }),
                  try Self.digest(stage) == parts[0] else {
                throw BackendError("原件与下载内容不一致，请刷新图库")
            }
        }
        // Exclusive rename also works on volumes that do not support hard links.
        _ = try Self.verifiedParent(of: local)
        guard renamex_np(stage.path, local.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw BackendError("目标文件已存在，请另选名称", conflict: true) }
            throw BackendError("无法完成下载")
        }
    }

    func upload(_ file: URL, album: String, targetName: String? = nil) throws {
        let album = try Self.component(album)
        let local = file.standardizedFileURL
        _ = try Self.verifiedParent(of: local)
        var info = stat()
        guard local.isFileURL, lstat(local.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG else { throw BackendError("图片文件无效") }
        let name = try Self.component(targetName ?? local.lastPathComponent)
        let ext = (name as NSString).pathExtension.lowercased()
        guard Self.imageTypes.contains(ext), local.pathExtension.lowercased() == ext else {
            throw BackendError("只支持图片文件")
        }
        let directory = Self.root + "/" + album
        let remote = directory + "/" + name
        let state = try device.shell(serial: serial,
            command: "if [ -L \(Self.quote(directory)) ]; then printf L; elif [ -d \(Self.quote(directory)) ]; then printf D; else mkdir -p \(Self.quote(directory)) && printf D; fi",
            timeout: 60, limit: 4096).trimmingCharacters(in: .whitespacesAndNewlines)
        guard state == "D" else { throw BackendError("无法创建手机相册") }
        let existing = try device.shell(serial: serial,
            command: "if [ -e \(Self.quote(remote)) ] || [ -L \(Self.quote(remote)) ]; then printf E; else printf X; fi",
            timeout: 60, limit: 4096).trimmingCharacters(in: .whitespacesAndNewlines)
        guard existing == "X" else { throw BackendError("手机上已有同名图片", conflict: true) }
        _ = try device.transfer(serial: serial, arguments: ["file", "send", local.path, remote], timeout: 600)
        let size = try device.shell(serial: serial,
                                    command: "if [ -f \(Self.quote(remote)) ] && [ ! -L \(Self.quote(remote)) ]; then stat -c %s \(Self.quote(remote)); fi",
                                    timeout: 60, limit: 4096).trimmingCharacters(in: .whitespacesAndNewlines)
        guard size == String(info.st_size) else { throw BackendError("上传图片大小校验失败") }
    }
}
