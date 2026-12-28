import Foundation
import Darwin

/// Public Docs operations. Every HDC request is scoped to one validated USB serial.
final class BackendFiles {
    let device: BackendDevice
    let serial: String
    private let root = BackendPath.root
    private let useMTP: Bool

    init(device: BackendDevice, serial: String, useMTP: Bool = true) {
        self.device = device
        self.serial = serial
        self.useMTP = useMTP
    }

    private func checked(_ value: String) throws -> String {
        guard value == root || value.hasPrefix(root + "/") else { throw BackendError("路径不在文档目录内") }
        let suffix = value.dropFirst(root.count)
        if !suffix.isEmpty {
            for item in suffix.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
                _ = try BackendPath.component(String(item))
            }
        }
        return value
    }

    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Recheck each path component at use time. A link in a parent must never be traversed.
    private func enter(_ folder: String) throws -> String {
        _ = try checked(folder)
        var command = "[ ! -L \(quote(root)) ] && cd \(quote(root)) || exit 1; "
        if folder != root {
            for name in folder.dropFirst(root.count + 1).split(separator: "/") {
                command += "[ ! -L \(quote("./" + name)) ] && cd \(quote("./" + name)) || exit 1; "
            }
        }
        return command
    }

    private func type(_ absolute: String) throws -> String {
        let path = try checked(absolute)
        let parts = path == root ? [] : path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        var command = try enter(root)
        for (index, part) in parts.enumerated() {
            let item = quote("./" + part)
            if index + 1 == parts.count {
                command += "if [ -L \(item) ]; then printf L; elif [ -d \(item) ]; then printf D; elif [ -f \(item) ]; then printf F; else printf X; fi"
            } else {
                command += "[ ! -L \(item) ] && cd \(item) || exit 1; "
            }
        }
        if parts.isEmpty { command += "printf D" }
        let answer = try device.shell(serial: serial, command: command).trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == "L" { throw BackendError("不允许访问符号链接") }
        guard ["D", "F", "X"].contains(answer) else { throw BackendError("无法确认文件状态") }
        return answer
    }

    private func require(_ path: String, as expected: String, _ error: String) throws {
        guard try type(path) == expected else { throw BackendError(error) }
    }

    private func relative(_ absolute: String) -> String { String(absolute.dropFirst(root.count + 1)) }

    func list(_ absolute: String) throws -> [BackendEntry] {
        let folder = try checked(absolute)
        try require(folder, as: "D", "文档文件夹不存在")
        if useMTP, folder != root,
           let entries = try BackendMTP.shared.list(device: device, serial: serial, relative: relative(folder)) {
            if try directCount(folder) == entries.count {
                return sort(entries.filter { !$0.name.hasPrefix(".") && (try? BackendPath.component($0.name)) != nil })
            }
        }
        let script = try enter(folder) + "find . -mindepth 1 -maxdepth 1 -printf '%P|%M|%s\\n' && printf SM_LIST_DONE"
        let raw = try device.shell(serial: serial, command: script)
        guard raw.hasSuffix("SM_LIST_DONE") else { throw BackendError("无法读取文件夹，请检查路径和 USB 连接") }
        var entries: [BackendEntry] = []
        for row in raw.dropLast("SM_LIST_DONE".count).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let pieces = row.split(separator: "|", omittingEmptySubsequences: false)
            guard pieces.count >= 3, let size = Int64(pieces.last!.trimmingCharacters(in: .whitespaces)) else {
                throw BackendError("文档列表格式无效")
            }
            let mode = String(pieces[pieces.count - 2])
            let name = pieces.dropLast(2).joined(separator: "|")
            guard !name.hasPrefix("."), (try? BackendPath.component(name)) != nil else { continue }
            let directory = mode.hasPrefix("d")
            if !directory && !mode.hasPrefix("-") { continue }
            entries.append(BackendEntry(name: name, directory: directory, size: directory ? 0 : size))
        }
        return sort(entries)
    }

    func directCount(_ folder: String) throws -> Int {
        let script = try enter(folder) + "find . -mindepth 1 -maxdepth 1 ! -name '.*' \\( -type f -o -type d \\) -printf 1 && printf SM_COUNT_DONE"
        let raw = try device.shell(serial: serial, command: script, limit: 4 * 1024 * 1024)
        let marker = "SM_COUNT_DONE"
        guard raw.hasSuffix(marker) else { throw BackendError("无法核对文档列表") }
        let count = raw.dropLast(marker.count)
        guard count.allSatisfy({ $0 == "1" }) else { throw BackendError("无法核对文档列表") }
        return count.count
    }

    private func sort(_ entries: [BackendEntry]) -> [BackendEntry] {
        entries.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func fileVersion(_ absolute: String) throws -> String {
        let path = try checked(absolute)
        guard path != root else { throw BackendError("文件参数无效") }
        let parent = String(path[..<path.lastIndex(of: "/")!])
        let leaf = quote("./" + path.split(separator: "/").last!)
        let script = try enter(parent) + "[ ! -L \(leaf) ] && [ -f \(leaf) ] && stat -c '%s|%i|%y|%z' \(leaf)"
        let result = try device.shell(serial: serial, command: script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validVersion(result, undo: false) else { throw BackendError("无法确认文档文件状态") }
        return result
    }

    private static func validVersion(_ value: String, undo: Bool) -> Bool {
        guard value.utf8.count <= 256, !value.contains("\n"), !value.contains("\r") else { return false }
        var parts = value.split(separator: "|", omittingEmptySubsequences: false)
        if undo {
            guard parts.first == "F" || parts.first == "D" else { return false }
            parts.removeFirst()
        }
        return parts.count == 4 && !parts[0].isEmpty && !parts[1].isEmpty
            && parts[0].allSatisfy(\.isNumber) && parts[1].allSatisfy(\.isNumber)
            && !parts[2].isEmpty && !parts[3].isEmpty
    }

    private static func size(_ version: String) throws -> Int64 {
        guard let value = Int64(version.split(separator: "|").first ?? ""), value >= 0 else {
            throw BackendError("文件版本无效")
        }
        return value
    }

    private func validLocalParent(_ target: URL) throws -> URL {
        let url = Self.localSystemAlias(target)
        guard url.isFileURL, !url.path.isEmpty else { throw BackendError("本地文件夹无效") }
        let parent = url.deletingLastPathComponent()
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in parent.pathComponents.dropFirst() {
            current.appendPathComponent(part, isDirectory: true)
            let values = try current.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw BackendError("本地文件夹无效") }
        }
        return parent
    }

    private func validLocalSource(_ source: URL) throws {
        let url = Self.localSystemAlias(source)
        guard url.isFileURL, url.path.hasPrefix("/") else { throw BackendError("本地文件无效") }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in url.pathComponents.dropFirst() {
            current.appendPathComponent(part)
            let values = try current.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw BackendError("本地文件无效") }
        }
    }

    /// macOS exposes these two fixed aliases for its private temporary directories.
    private static func localSystemAlias(_ value: URL) -> URL {
        let path = value.standardizedFileURL.path
        if path == "/var" || path.hasPrefix("/var/") || path == "/tmp" || path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + path)
        }
        return value.standardizedFileURL
    }

    private func exclusiveFile(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw BackendError(errno == EEXIST ? "本地已有同名文件" : "无法创建本地文件", conflict: errno == EEXIST) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func regularFileSize(_ url: URL) throws -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_nlink == 1 else { throw BackendError("本地文件状态无效") }
        return Int64(info.st_size)
    }

    func readRange(_ remote: String, version: String, offset: Int64, count: Int, to local: URL) throws {
        let path = try checked(remote)
        guard Self.validVersion(version, undo: false), offset >= 0, (1...2*1024*1024).contains(count),
              offset <= (try Self.size(version)) - Int64(count) else { throw BackendError("文件读取范围无效") }
        _ = try validLocalParent(local)
        if useMTP, let data = try BackendMTP.shared.read(device: device, serial: serial, relative: relative(path),
                                                 size: try Self.size(version), offset: offset, count: count) {
            guard data.count == count, try fileVersion(path) == version else { throw BackendError("文件已更改，请刷新后重试") }
            let handle = try exclusiveFile(local)
            do { try handle.write(contentsOf: data); try handle.close() }
            catch { try? handle.close(); try? FileManager.default.removeItem(at: local); throw error }
            return
        }
        let parent = String(path[..<path.lastIndex(of: "/")!])
        let leaf = quote("./" + path.split(separator: "/").last!)
        let block = "/data/local/tmp/screenmoor-\(UUID().uuidString).part"
        let verify = "[ ! -L \(leaf) ] && [ -f \(leaf) ] && [ \"$(stat -c '%s|%i|%y|%z' \(leaf))\" = \(quote(version)) ] || exit 1; "
        let script = try enter(parent) + verify
            + "set -- $(stat -f -c '%a %S' /data/local/tmp); [ $# -eq 2 ] && [ $2 -gt 0 ] && [ $1 -gt $(((\(count) + 67108864) / $2)) ] || exit 1; "
            + "umask 077; (set -C; : > \(quote(block))) || exit 1; trap 'rm -f \(block)' EXIT HUP TERM; "
            + "dd if=\(leaf) of=\(quote(block)) bs=65536 iflag=skip_bytes,count_bytes skip=\(offset) count=\(count) status=none || exit 1; "
            + verify + "[ \"$(stat -c %s \(quote(block)))\" = \(count) ] || exit 1; echo SM_READY; i=0; while [ -e \(quote(block)) ] && [ $i -lt 60 ]; do sleep 0.25; i=$((i+1)); done"
        let handle = try exclusiveFile(local)
        try handle.close()
        do {
            try device.withReadyBlock(serial: serial, script: script) {
                defer { _ = try? device.shell(serial: serial, command: "rm -f \(quote(block))", timeout: 3) }
                _ = try device.transfer(serial: serial, arguments: ["file", "recv", block, local.path], timeout: 15)
            }
            guard try regularFileSize(local) == Int64(count),
                  try fileVersion(path) == version else { throw BackendError("手机返回的数据不完整") }
        } catch { try? FileManager.default.removeItem(at: local); throw error }
    }

    func readFile(_ remote: String, to local: URL, limit: Int64 = .max) throws -> String {
        let path = try checked(remote)
        let version = try fileVersion(path)
        let bytes = try Self.size(version)
        guard bytes <= limit else { throw BackendError("文件过大，请先存到 Mac 再查看") }
        let parent = try validLocalParent(local)
        guard !FileManager.default.fileExists(atPath: local.path),
              (try? local.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw BackendError("本地已有同名文件", conflict: true)
        }
        let free = try parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        let reserve: Int64 = 64 * 1024 * 1024
        guard Int64(free) > reserve, Int64(free) - reserve >= bytes else {
            throw BackendError("Mac 可用空间不足")
        }
        let temporary = parent.appendingPathComponent(".phone-download-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let usedMTP = useMTP ? try BackendMTP.shared.download(device: device, serial: serial,
                                                               relative: relative(path), size: bytes, to: temporary) : false
        if !usedMTP {
            let handle = try exclusiveFile(temporary)
            try handle.close()
            _ = try device.transfer(serial: serial, arguments: ["file", "recv", path, temporary.path], timeout: 600)
        }
        guard try regularFileSize(temporary) == bytes,
              try fileVersion(path) == version else { throw BackendError("下载文件已改变，请重试") }
        guard renamex_np(temporary.path, local.path, UInt32(RENAME_EXCL)) == 0 else {
            throw BackendError(errno == EEXIST ? "本地已有同名文件" : "无法保存下载文件", conflict: errno == EEXIST)
        }
        return version
    }

    func download(_ absolute: String, to local: URL) throws { _ = try readFile(absolute, to: local) }

    func downloadTree(_ absolute: String, to local: URL, depth: Int = 0) throws {
        guard depth <= 128 else { throw BackendError("手机目录层级过深") }
        let remote = try checked(absolute)
        let itemType = try type(remote)
        if itemType == "F" { try download(remote, to: local); return }
        guard itemType == "D" else { throw BackendError("手机文件不存在") }
        _ = try validLocalParent(local)
        if FileManager.default.fileExists(atPath: local.path) {
            if depth == 0 { throw BackendError("本地已有同名文件或文件夹", conflict: true) }
            let values = try local.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw BackendError("本地已有同名文件", conflict: true) }
        } else { try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false) }
        for item in try list(remote) {
            try device.check()
            try downloadTree(remote + "/" + item.name, to: local.appendingPathComponent(item.name), depth: depth + 1)
        }
    }

    func upload(_ local: URL, folder: String) throws { try uploadNewTree(local, folder: folder, targetName: nil) }

    func uploadNewTree(_ local: URL, folder: String, targetName: String?, depth: Int = 0) throws {
        guard depth <= 128 else { throw BackendError("本地目录层级无效") }
        try validLocalSource(local)
        let parent = try checked(folder)
        try require(parent, as: "D", "文档文件夹不存在")
        let values = try local.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw BackendError("本地文件无效") }
        let name = try BackendPath.component(targetName ?? local.lastPathComponent)
        let destination = parent + "/" + name
        if values.isRegularFile == true {
            guard try type(destination) == "X" else { throw BackendError("手机上已有同名文件", conflict: true) }
            let size = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
            guard size >= 0 else { throw BackendError("本地文件无效") }
            try requireDeviceSpace(in: parent, bytes: Int64(size))
            _ = try device.transfer(serial: serial, arguments: ["file", "send", local.path, destination], timeout: 600)
            guard try type(destination) == "F", try remoteSize(destination) == Int64(size) else {
                throw BackendError("上传文件大小校验失败")
            }
            return
        }
        guard values.isDirectory == true else { throw BackendError("本地文件无效") }
        guard try type(destination) == "X" else { throw BackendError("手机上已有同名文件或文件夹", conflict: true) }
        try createDirectory(parent, name: name)
        for child in try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
            try device.check()
            try uploadNewTree(child, folder: destination, targetName: nil, depth: depth + 1)
        }
    }

    private func remoteSize(_ absolute: String) throws -> Int64 {
        let text = try device.shell(serial: serial, command: "stat -c %s \(quote(try checked(absolute)))").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let size = Int64(text), size >= 0 else { throw BackendError("无法读取文件大小") }
        return size
    }

    private func requireDeviceSpace(in folder: String, bytes: Int64) throws {
        let needed = bytes / 1024 + 64 * 1024 + 1
        let locations = [folder, "/data/local/tmp"]
        for location in locations {
            guard let result = try? device.shell(serial: serial,
                command: "df -kP \(quote(location)) | tail -1", timeout: 5, limit: 4096) else { continue }
            let fields = result.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 4, let free = Int64(fields[3]), free >= 0 else { continue }
            guard free > needed else { throw BackendError("手机可用空间不足") }
            return
        }
        throw BackendError("无法确认手机可用空间")
    }

    func createDirectory(_ parent: String, name: String) throws {
        let folder = try checked(parent)
        try require(folder, as: "D", "文档文件夹不存在")
        let child = folder + "/" + (try BackendPath.component(name))
        guard try type(child) == "X" else { throw BackendError("手机上已有同名文件或文件夹", conflict: true) }
        _ = try device.shell(serial: serial, command: try enter(folder) + "mkdir \(quote("./" + name))")
        try require(child, as: "D", "新建文件夹失败")
    }

    func move(_ source: String, to destination: String) throws { try relocate(source, to: destination, copy: false) }
    func copy(_ source: String, to destination: String) throws { try relocate(source, to: destination, copy: true) }

    private func relocate(_ source: String, to destination: String, copy: Bool) throws {
        let src = try checked(source), dst = try checked(destination)
        let kind = try type(src)
        guard kind == "F" || kind == "D" else { throw BackendError("手机文件不存在") }
        guard kind != "D" || !(dst == src || dst.hasPrefix(src + "/")) else { throw BackendError("目标不能在源文件夹内") }
        guard try type(dst) == "X" else { throw BackendError("手机上已有同名文件或文件夹", conflict: true) }
        let parent = String(dst[..<dst.lastIndex(of: "/")!])
        try require(parent, as: "D", "目标文件夹不存在")
        let sourceParent = String(src[..<src.lastIndex(of: "/")!])
        let checkedParents = try enter(sourceParent) + enter(parent)
        let leaf = String(dst.split(separator: "/").last!)
        let script: String
        if copy {
            script = checkedParents + "src=\(quote(src)); dst=\(quote(dst)); dir=\(quote(parent)); name=\(quote(leaf)); "
                + "[ ! -L \"$src\" ] && [ ! -e \"$dst\" ] && [ -z \"$(find \"$src\" -type l -print -quit)\" ] || exit 1; "
                + "set -- $(du -sk \"$src\") || exit 1; need=$1; "
                + "set -- $(df -kP \"$dir\" | tail -1); case \"$4\" in ''|*[!0-9]*) set -- $(df -kP /data/local/tmp | tail -1);; esac; "
                + "case \"$4\" in ''|*[!0-9]*) exit 1;; esac; [ \"$4\" -gt \"$need\" ] || { printf SPACE; exit 0; }; "
                + "tmp=$(mktemp -d \"$dir/.screenmoor.XXXXXXXX\") || exit 1; trap 'rm -rf \"$tmp\"' EXIT HUP TERM; "
                + "cp -RP \"$src\" \"$tmp/$name\" && mv -n \"$tmp/$name\" \"$dir/\" && [ ! -e \"$tmp/$name\" ] && printf OK"
        } else {
            script = checkedParents + "src=\(quote(src)); dst=\(quote(dst)); [ ! -L \"$src\" ] && [ ! -e \"$dst\" ] && mv -n \"$src\" \"$dst\" && [ ! -e \"$src\" ] && printf OK"
        }
        let answer = try device.shell(serial: serial, command: script, timeout: copy ? 600 : 60).trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == "SPACE" { throw BackendError("手机可用空间不足") }
        let sourceStillPresent = copy ? true : ((try type(src)) == "X")
        guard answer == "OK", try type(dst) == kind, sourceStillPresent else {
            throw BackendError(copy ? "复制文件失败" : "移动文件失败")
        }
    }

    func deleteFile(_ file: String) throws {
        let path = try checked(file)
        try require(path, as: "F", "只允许删除普通文件")
        let parent = String(path[..<path.lastIndex(of: "/")!])
        let leaf = quote("./" + path.split(separator: "/").last!)
        _ = try device.shell(serial: serial, command: try enter(parent) + "[ ! -L \(leaf) ] && [ -f \(leaf) ] && rm \(leaf)")
        try require(path, as: "X", "删除文件失败")
    }

    func undoVersion(_ absolute: String) -> String? {
        do {
            let path = try checked(absolute)
            let kind = try type(path)
            guard kind == "F" || kind == "D" else { return nil }
            if kind == "D" {
                if try !emptyDirectory(path) { return nil }
            }
            let text = try device.shell(serial: serial, command: "stat -c '%s|%i|%y|%z' \(quote(path))").trimmingCharacters(in: .whitespacesAndNewlines)
            return Self.validVersion(text, undo: false) ? kind + "|" + text : nil
        } catch { return nil }
    }

    private func emptyDirectory(_ path: String) throws -> Bool {
        let result = try device.shell(serial: serial, command: "first=$(find \(quote(path)) -mindepth 1 -maxdepth 1 -print -quit) && [ -z \"$first\" ] && printf EMPTY")
        return result == "EMPTY"
    }

    func undoMove(_ moved: String, to original: String, version: String) throws {
        let src = try checked(moved), dst = try checked(original)
        guard Self.validVersion(version, undo: true), try type(src) == String(version.prefix(1)),
              try type(dst) == "X", undoVersion(src) == version else { throw BackendError("文件已改变，无法撤销") }
        if version.hasPrefix("D|") {
            if try !emptyDirectory(src) { throw BackendError("文件夹已有内容，无法撤销") }
        }
        let parent = String(dst[..<dst.lastIndex(of: "/")!])
        try require(parent, as: "D", "原文件夹不存在")
        let kind = String(version.prefix(1))
        let extra = kind == "D" ? "[ -d \"$src\" ] && [ -z \"$(find \"$src\" -mindepth 1 -maxdepth 1 -print -quit)\" ]" : "[ -f \"$src\" ]"
        let sourceParent = String(src[..<src.lastIndex(of: "/")!])
        let script = try enter(sourceParent) + enter(parent)
            + "src=\(quote(src)); dst=\(quote(dst)); [ ! -L \"$src\" ] && [ ! -e \"$dst\" ] && [ ! -L \"$dst\" ] && \(extra) && [ \"$(stat -c '%s|%i|%y|%z' \"$src\")\" = \(quote(String(version.dropFirst(2)))) ] && mv -n \"$src\" \"$dst\" && [ ! -e \"$src\" ] && printf OK"
        let answer = try device.shell(serial: serial, command: script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard answer == "OK", try type(src) == "X", try type(dst) == kind else { throw BackendError("文件已改变，无法撤销") }
    }
}
