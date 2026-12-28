import Foundation
import Darwin

/// The native control boundary for one explicitly selected physical HDC target.
/// Call blocking HDC methods from a worker queue, never the main actor.
final class NativeMirrorDevice: @unchecked Sendable {
    struct Size: Equatable {
        let width: Int
        let height: Int

        // The SDK accepts an integral divisor. Limit the encoded long edge to the workspace preset.
        var encoderScale: Int { min(8, max(1, (max(width, height) + 2159) / 2160)) }

        func aligns(with frame: Size) -> Bool {
            guard width > 0, height > 0, frame.width > 0, frame.height > 0 else { return false }
            let shortRatio = Double(min(width, height)) / Double(min(frame.width, frame.height))
            let longRatio = Double(max(width, height)) / Double(max(frame.width, frame.height))
            return min(shortRatio, longRatio) >= 0.97 * max(shortRatio, longRatio)
        }
    }
    enum PrivacyState { case ready, locked, protected, unknown }
    enum Key: Int {
        case home = 1, back = 2, volumeUp = 16, volumeDown = 17, power = 18
        case recent = 2720, up = 2012, down = 2013, left = 2014, right = 2015
        case tab = 2049, enter = 2054, backspace = 2055, escape = 2070
        case copy = 2620, cut = 2624
    }
    enum TouchOp: String { case down, move, up }
    enum Orientation: String { case horizontal, vertical }
    enum Failure: Error { case invalidConfiguration, targetUnavailable, commandFailed, timedOut, cancelled, invalidResponse, resourceLimit, videoUnavailable }

    private let serial: String
    private let hdc: URL
    private let sdk: URL
    private let lock = NSCondition()
    private let commandLock = NSLock()
    private var commandGeneration = 0
    private var commands: [ObjectIdentifier: Process] = [:]
    private var video: Process?
    private var input: FileHandle?
    private var touchPoint: (x: Int, y: Int)?
    private var stoppingVideo = false

    deinit { stopVideo() }

    /// Cancels HDC work already running and all remaining slices of a text batch.
    /// Subsequent, newly submitted commands use a new generation.
    func cancelCommands() {
        commandLock.lock()
        commandGeneration &+= 1
        let active = Array(commands.values)
        commandLock.unlock()
        for process in active where process.isRunning { process.terminate() }
    }

    private func generation() -> Int {
        commandLock.lock(); defer { commandLock.unlock() }
        return commandGeneration
    }

    private func checkGeneration(_ expected: Int) throws {
        guard generation() == expected else { throw Failure.cancelled }
    }

    init(serial: String, hdc: URL, sdk: URL) throws {
        guard serial.range(of: "^[A-Za-z0-9_-]{8,}$", options: .regularExpression) != nil,
              hdc.isFileURL, sdk.isFileURL, hdc.path.hasPrefix("/"), sdk.path.hasPrefix("/") else {
            throw Failure.invalidConfiguration
        }
        self.serial = serial; self.hdc = hdc; self.sdk = sdk
    }

    private func run(_ arguments: [String], timeout: TimeInterval = 5, limit: Int = 256 * 1024) throws -> Data {
        let expected = generation()
        let process = Process()
        process.executableURL = hdc
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        var output = Data()
        do { try process.run() } catch { throw Failure.commandFailed }
        commandLock.lock()
        commands[ObjectIdentifier(process)] = process
        let wasCancelled = commandGeneration != expected
        commandLock.unlock()
        if wasCancelled, process.isRunning { process.terminate() }
        defer {
            if process.isRunning { process.terminate() }
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace { usleep(10_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            commandLock.lock()
            commands.removeValue(forKey: ObjectIdentifier(process))
            commandLock.unlock()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let oldFlags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, oldFlags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, oldFlags) }
        let deadline = Date().addingTimeInterval(timeout)
        var eof = false
        while !eof || process.isRunning {
            try checkGeneration(expected)
            if Date() >= deadline {
                if process.isRunning { process.terminate() }
                let grace = Date().addingTimeInterval(0.5)
                while process.isRunning && Date() < grace { usleep(10_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw Failure.timedOut
            }
            if eof { usleep(10_000); continue }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count > 0 {
                guard output.count + count <= limit else {
                    if process.isRunning { process.terminate() }
                    throw Failure.resourceLimit
                }
                output.append(contentsOf: bytes.prefix(count))
            } else if count == 0 { eof = true }
            else if errno == EAGAIN || errno == EINTR {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&descriptor, 1, 50)
            } else { throw Failure.commandFailed }
        }
        process.waitUntilExit()
        try checkGeneration(expected)
        guard process.terminationStatus == 0 else { throw Failure.commandFailed }
        return output
    }

    private func shell(_ command: String, timeout: TimeInterval = 5) throws -> String {
        let data = try run(["-t", serial, "shell", command], timeout: timeout)
        guard let text = String(data: data, encoding: .utf8), !text.contains("[Fail]") else { throw Failure.commandFailed }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func verifySingleUSB() throws {
        let data = try run(["list", "targets", "-v"], timeout: 5)
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalidResponse }
        let targets = Set(text.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count >= 3, words[1] == "USB", words[2] == "Connected",
                  words[0].range(of: "^[A-Za-z0-9_-]{8,}$", options: .regularExpression) != nil else { return nil }
            return String(words[0])
        })
        guard targets.count == 1, targets.contains(serial) else { throw Failure.targetUnavailable }
    }

    func displaySize() throws -> Size {
        let dump = try shell("hidumper -s DisplayManagerService -a '-a'")
        if let size = Self.parseDisplaySize(dump) { return size }
        // An ambiguous panel dump must not be replaced with SP_daemon's often stale outer panel.
        guard !dump.contains("Bounds<L,T,W,H>") else { throw Failure.invalidResponse }
        guard let size = Self.parseLegacySize(try shell("SP_daemon -screen")) else { throw Failure.invalidResponse }
        return size
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            let parts = (1..<match.numberOfRanges).compactMap { index -> String? in
                guard let range = Range(match.range(at: index), in: text) else { return nil }
                return String(text[range])
            }
            return parts.count == match.numberOfRanges - 1 ? parts : nil
        }
    }

    private static func size(_ width: String, _ height: String) -> Size? {
        guard let w = Int(width), let h = Int(height), (240...10_000).contains(w), (240...10_000).contains(h) else { return nil }
        return Size(width: min(w, h), height: max(w, h))
    }

    static func parseLegacySize(_ dump: String) -> Size? {
        let matches = captures("(?m)^\\h*activeMode:\\h*(\\d{1,5})x(\\d{1,5})\\b", in: dump)
        guard matches.count == 1 else { return nil }
        return size(matches[0][0], matches[0][1])
    }

    private static func bounds(_ text: String) -> Size? {
        let matches = captures("(?m)^\\h*Bounds<L,T,W,H>:\\h*0,\\h*0,\\h*(\\d{1,5}),\\h*(\\d{1,5}),?\\h*$", in: text)
        guard matches.count == 1 else { return nil }
        return size(matches[0][0], matches[0][1])
    }

    private static func field(_ name: String, in text: String) -> String? {
        captures("(?m)^\\h*\(name)(?::|\\h+)\\h*([^\\r\\n]*?)\\h*$", in: text).first?.first
    }

    static func parseDisplaySize(_ dump: String) -> Size? {
        let headings = captures("(?m)^-+\\h*Screen ID:\\h*(\\d+)\\h*-+\\h*$", in: dump)
        if headings.isEmpty {
            let all = captures("(?m)^\\h*Bounds<L,T,W,H>:\\h*0,\\h*0,\\h*(\\d{1,5}),\\h*(\\d{1,5}),?\\h*$", in: dump)
            let sizes = all.compactMap { size($0[0], $0[1]) }
            guard !sizes.isEmpty, Set(sizes.map { "\($0.width)x\($0.height)" }).count == 1 else { return nil }
            return sizes[0]
        }
        let lines = dump.components(separatedBy: .newlines)
        var candidates: [(Size, Int)] = []
        var panelID: String?
        var block: [String] = []
        func appendPanel() {
            guard let panelID, let value = bounds(block.joined(separator: "\n")) else { return }
            let text = block.joined(separator: "\n")
            if field("ScreenType", in: text) == "2" || field("SourceMode", in: text) == "1"
                || field("RSScreenId", in: text) == "4294967295" { return }
            let display = field("DisplayId", in: text)
            var score = 0
            if field("ScreenType", in: text) == "1" { score += 2 }
            if field("SourceMode", in: text) == "0" { score += 2 }
            if field("ScreenPowerState", in: text) == "0" { score += 2 }
            if display == panelID { score += 1 }
            if display != nil && display == field("MainDisplayIdOfGroup", in: text) { score += 3 }
            candidates.append((value, score))
        }
        for line in lines {
            if let id = captures("^-+\\h*Screen ID:\\h*(\\d+)\\h*-+\\h*$", in: line).first?.first {
                appendPanel(); panelID = id; block = []
            } else if line.range(of: "^-+\\h*(?:Display ID:|Client Screen Infos|Client Display Infos)", options: .regularExpression) != nil {
                appendPanel(); panelID = nil; block = []
            } else if panelID != nil { block.append(line) }
        }
        appendPanel()
        guard let best = candidates.map(\.1).max() else { return nil }
        let selected = candidates.filter { $0.1 == best }.map(\.0)
        guard let first = selected.first, selected.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func privacyState() throws -> PrivacyState {
        let dump = try shell("hidumper -s WindowManagerService -a '-a'", timeout: 4)
        guard let id = Self.uniqueMatch("Focus window:\\s*(\\d+)", in: dump) else { return .unknown }
        let row = dump.split(separator: "\n").map(String.init).first { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            return words.count > 7 && words[3] == id
        } ?? ""
        let app = row.lowercased()
        if app.contains("wechat") || app.contains("tencent.mm") || app.contains("微信") { return .protected }
        if app.contains("screenlock") || app.contains("lockscreen") || app.contains("keyguard") { return .locked }
        guard !row.isEmpty else { return .unknown }
        let detail = try shell("hidumper -s WindowManagerService -a '-w \(id)'", timeout: 4)
        guard Self.uniqueMatch("(?m)^\\h*WinId:\\h*(\\d+)\\h*$", in: detail) == id,
              let privacy = Self.uniqueMatch("(?im)^\\h*isPrivacyMode:\\h*(true|false)\\h*$", in: detail) else { return .unknown }
        return privacy.lowercased() == "true" ? .protected : .ready
    }

    private static func uniqueMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              case let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)), matches.count == 1,
              let match = matches.first,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    func sendKey(_ key: Key) throws {
        let command: String
        switch key {
        case .copy, .cut:
            let letter = key == .copy ? 2019 : 2040
            command = "uinput -K -d 2072 -d \(letter) -u \(letter) -u 2072"
        default:
            command = "uinput -K -d \(key.rawValue) -u \(key.rawValue)"
        }
        _ = try shell(command)
    }

    private static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func fastKey(_ character: Character) -> (Int, Bool)? {
        guard let ascii = character.asciiValue else { return nil }
        if (48...57).contains(ascii) { return (2000 + Int(ascii - 48), false) }
        if (97...122).contains(ascii) { return (2017 + Int(ascii - 97), false) }
        if (65...90).contains(ascii) { return (2017 + Int(ascii - 65), true) }
        if ascii == 32 { return (2050, false) }
        let plain: [Character: Int] = [",":2043, ".":2044, "`":2056, "-":2057, "=":2058,
                                        "[":2059, "]":2060, "\\":2061, ";":2062, "'":2063, "/":2064]
        if let code = plain[character] { return (code, false) }
        let shiftedDigits = Array(")!@#$%^&*(")
        if let index = shiftedDigits.firstIndex(of: character) { return (2000 + index, true) }
        let shifted: [Character: Int] = ["<":2043, ">":2044, "~":2056, "_":2057, "+":2058,
                                          "{":2059, "}":2060, "|":2061, ":":2062, "\"":2063, "?":2064]
        return shifted[character].map { ($0, true) }
    }
    func inputText(_ text: String, x: Int, y: Int) throws {
        let expected = generation()
        guard !text.isEmpty, text.utf8.count <= 64 * 1024, x >= 0, y >= 0 else { throw Failure.resourceLimit }
        if text.count == 1, let character = text.first, let (code, shift) = Self.fastKey(character) {
            try checkGeneration(expected)
            let command = shift
                ? "uinput -K -d 2047 -d \(code) -u \(code) -u 2047"
                : "uinput -K -d \(code) -u \(code)"
            _ = try shell(command)
            try checkGeneration(expected)
            return
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let clean = String(line.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })
            var offset = clean.startIndex
            while offset < clean.endIndex {
                try checkGeneration(expected)
                let end = clean.index(offset, offsetBy: 2000, limitedBy: clean.endIndex) ?? clean.endIndex
                _ = try shell("uitest uiInput inputText \(x) \(y) \(Self.quote(String(clean[offset..<end])))", timeout: 15)
                try checkGeneration(expected)
                offset = end
            }
            if index < lines.count - 1 { try checkGeneration(expected); try sendKey(.enter); try checkGeneration(expected) }
        }
    }
    func paste(_ text: String, x: Int, y: Int) throws { try inputText(text, x: x, y: y) }

    func readClipboard() throws -> String? {
        let dump = try shell("hidumper -s pasteboard_service -a '-a'", timeout: 4)
        guard dump.lowercased().contains("text/plain") else { return nil }
        let lines = dump.components(separatedBy: .newlines)
        guard let index = lines.firstIndex(where: { $0.lowercased().contains("text/plain") }) else { return nil }
        return lines.dropFirst(index + 1).prefix(5).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.contains(":") && !$0.contains("=") && !$0.hasPrefix("-")
                && !$0.lowercased().contains("record") && !$0.lowercased().contains("timestamp") }
    }

    func startVideo(panel: Size? = nil, onPacket: @escaping @Sendable (Data) -> Void, onReady: @escaping @Sendable () -> Void,
                    onError: @escaping @Sendable (Failure) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        guard video == nil else { throw Failure.videoUnavailable }
        try verifySingleUSB()
        let process = Process()
        process.executableURL = sdk
        process.arguments = ["--mirror-sdk"]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin; process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.videoUnavailable }
        let writeFD = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let flags = fcntl(writeFD, F_GETFL)
        _ = fcntl(writeFD, F_SETFL, flags | O_NONBLOCK)
        video = process; input = stdin.fileHandleForWriting; stoppingVideo = false
        do { try write(["op": "open", "serial": serial, "hdc": hdc.path, "scale": panel?.encoderScale ?? 1]) }
        catch {
            try? input?.close(); input = nil
            if process.isRunning { process.terminate() }
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace { usleep(10_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            video = nil
            throw error
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reader = stdout.fileHandleForReading
            var normalClose = false
            videoLoop: while true {
                let head = Self.readExactly(reader, count: 5)
                guard head.count == 5 else { break }
                let length = head.dropFirst().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard length <= 8 * 1024 * 1024 else { onError(.resourceLimit); normalClose = true; break }
                let payload = Self.readExactly(reader, count: Int(length))
                guard payload.count == Int(length) else { break }
                guard self?.isActive(process) == true else { break }
                switch head[0] {
                case 1: onPacket(payload)
                case 2 where length == 0: onReady()
                case 3 where length == 0: onError(.videoUnavailable); normalClose = true; break videoLoop
                default: onError(.invalidResponse); normalClose = true; break videoLoop
                }
            }
            self?.lock.lock()
            let active = self?.video === process
            let stopped = self?.stoppingVideo ?? true
            self?.lock.unlock()
            if active && !stopped && !normalClose { onError(.videoUnavailable) }
            self?.stopVideo(matching: process)
        }
    }

    private static func readExactly(_ handle: FileHandle, count: Int) -> Data {
        var data = Data()
        let deadline = Date().addingTimeInterval(24)
        let fd = handle.fileDescriptor
        while data.count < count {
            if Date() >= deadline { break }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 100) > 0 else { continue }
            var part = [UInt8](repeating: 0, count: min(64 * 1024, count - data.count))
            let readCount = Darwin.read(fd, &part, part.count)
            if readCount == 0 { break }
            if readCount < 0 { if errno == EINTR || errno == EAGAIN { continue }; break }
            data.append(contentsOf: part.prefix(readCount))
        }
        return data
    }

    private func isActive(_ process: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return video === process && !stoppingVideo
    }

    private func write(_ value: [String: Any]) throws {
        guard let input, let json = try? JSONSerialization.data(withJSONObject: value), json.count < 1024 else { throw Failure.invalidResponse }
        let data = json + Data([10])
        let fd = input.fileDescriptor
        let deadline = Date().addingTimeInterval(0.25)
        var offset = 0
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw Failure.invalidResponse }
            while offset < data.count {
                let count = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if count > 0 { offset += count; continue }
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EAGAIN && Date() < deadline {
                    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&descriptor, 1, 20)
                    continue
                }
                throw Failure.videoUnavailable
            }
        }
    }
    func sendTouch(op: TouchOp, x: Int, y: Int) throws {
        guard x >= 0, y >= 0, x <= 100_000, y <= 100_000 else { throw Failure.invalidConfiguration }
        lock.lock(); defer { lock.unlock() }
        // Gestures already coalesce moves. Never time-filter a final correction
        // or the first move of a new contact that immediately follows a lift.
        if op != .down && touchPoint == nil { return }
        if op == .up, let point = touchPoint, point != (x, y) {
            // The session may have shed intermediate moves under backpressure.
            try? write(["op": "move", "x": x, "y": y])
        }
        try write(["op": op.rawValue, "x": x, "y": y])
        touchPoint = op == .up ? nil : (x, y)
    }
    func requestKeyframe() throws { lock.lock(); defer { lock.unlock() }; try write(["op": "keyframe"]) }
    func setOrientation(_ orientation: Orientation) throws { lock.lock(); defer { lock.unlock() }; try write(["op": orientation.rawValue]) }
    func stopVideo() { stopVideo(matching: nil) }

    private func stopVideo(matching expected: Process?) {
        lock.lock()
        guard let process = video else { lock.unlock(); return }
        if let expected, process !== expected { lock.unlock(); return }
        if stoppingVideo {
            while video === process { lock.wait() }
            lock.unlock()
            return
        }
        stoppingVideo = true
        if let point = touchPoint {
            try? write(["op": "up", "x": point.x, "y": point.y])
            touchPoint = nil
        }
        try? write(["op": "close"])
        try? input?.close(); input = nil
        lock.unlock()
        let deadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < deadline { usleep(10_000) }
        if process.isRunning { process.terminate() }
        let terminated = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < terminated { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        finishVideo(process)
    }

    private func finishVideo(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        guard video === process else { return }
        video = nil; input = nil
        stoppingVideo = false
        lock.broadcast()
    }
}
