import Foundation
import Darwin

/// The native control boundary for one explicitly selected physical HDC target.
/// Call blocking HDC methods from a worker queue, never the main actor.
final class NativeMirrorDevice: @unchecked Sendable {
    struct Size: Equatable {
        let width: Int
        let height: Int

        // Use a consistent integral divisor to limit the encoded long edge to the workspace preset.
        var encoderScale: Int { min(8, max(1, (max(width, height) + 2159) / 2160)) }

        func aligns(with frame: Size) -> Bool {
            guard width > 0, height > 0, frame.width > 0, frame.height > 0 else { return false }
            let shortRatio = Double(min(width, height)) / Double(min(frame.width, frame.height))
            let longRatio = Double(max(width, height)) / Double(max(frame.width, frame.height))
            return min(shortRatio, longRatio) >= 0.97 * max(shortRatio, longRatio)
        }
    }
    enum PrivacyState { case ready, locked, protected, unknown }
    enum Key: Int, CaseIterable {
        case home = 1, back = 2, volumeUp = 16, volumeDown = 17, power = 18
        case recent = 2720, up = 2012, down = 2013, left = 2014, right = 2015
        case tab = 2049, enter = 2054, backspace = 2055, escape = 2070
        case copy = 2620, cut = 2624
    }
    enum TouchOp: String { case down, move, up }
    enum Orientation: String { case horizontal, vertical }
    enum Failure: Error {
        case invalidConfiguration, targetUnavailable, commandFailed, timedOut, cancelled, invalidResponse, resourceLimit
        case videoUnavailable, sdkStalled, encoderUnavailable, orientationUnavailable
    }

    private let serial: String
    private let hdc: URL
    private let extensionURL: URL
    private let sdkURL: URL?
    private let preferExtension: Bool
    private let lock = NSCondition()
    private let commandLock = NSLock()
    private var commandGeneration = 0
    private var commands: [ObjectIdentifier: Process] = [:]
    private struct Startup {
        let bridge: NativeMirrorSDK
        let generation: Int
        let panel: StartupPanel
        let verifiedUSB: Double
        let verifiedFocus: Double
    }
    private var startup: Startup?
    private var focusHint: String?
    private var openingDisplay: StartupPanel?
    private var transport: NativeMirrorTransport?
    private var sdk: MirrorSDKStream?
    private var keyChannel: MirrorKeyChannel?
    private var fallback: NativeMirrorFallback?
    private var snapshotLease: MirrorCaptureLease?
    private var control: NativeMirrorControl?
    private var opening = false
    private var stoppingVideo = false
    private var extensionFailed = false
    private var sdkFailed = false

    deinit { stopVideo() }

    /// Cancels HDC work already running and all remaining slices of a text batch.
    /// Subsequent, newly submitted commands use a new generation.
    func cancelCommands() {
        commandLock.lock()
        commandGeneration &+= 1
        let active = Array(commands.values)
        commandLock.unlock()
        lock.withLock { keyChannel }?.cancel()
        for process in active where process.isRunning { process.terminate() }
    }

    private func generation() -> Int {
        commandLock.lock(); defer { commandLock.unlock() }
        return commandGeneration
    }

    private func checkGeneration(_ expected: Int) throws {
        guard generation() == expected else { throw Failure.cancelled }
    }

    private let daemonReceipt: URL

    init(serial: String, hdc: URL, extensionURL: URL, sdkURL: URL? = nil, preferExtension: Bool = false,
         cacheDirectory: URL = FileManager.default.temporaryDirectory) throws {
        guard serial.range(of: "^[A-Za-z0-9_-]{8,}$", options: .regularExpression) != nil,
              hdc.isFileURL, extensionURL.isFileURL, hdc.path.hasPrefix("/"), extensionURL.path.hasPrefix("/") else {
            throw Failure.invalidConfiguration
        }
        self.serial = serial; self.hdc = hdc; self.extensionURL = extensionURL
        self.sdkURL = sdkURL
        self.preferExtension = preferExtension
        daemonReceipt = cacheDirectory.appendingPathComponent("ScreenMoor-UiTest-v1")
    }

    private func run(_ arguments: [String], timeout: TimeInterval = 5, limit: Int = 256 * 1024,
                     generation required: Int? = nil, releasingPort: Bool = false) throws -> Data {
        let expected = required ?? generation()
        if !releasingPort { try checkGeneration(expected) }
        let process = Process()
        process.executableURL = hdc
        process.qualityOfService = .userInitiated
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        var output = Data()
        do { try process.run() } catch { throw Failure.commandFailed }
        commandLock.lock()
        if !releasingPort { commands[ObjectIdentifier(process)] = process }
        let wasCancelled = !releasingPort && commandGeneration != expected
        commandLock.unlock()
        if wasCancelled, process.isRunning { process.terminate() }
        defer {
            if process.isRunning { process.terminate() }
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace { usleep(10_000) }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                let exit = DispatchTime.now() + .milliseconds(500)
                while process.isRunning && .now() < exit { usleep(10_000) }
            }
            commandLock.lock()
            commands.removeValue(forKey: ObjectIdentifier(process))
            commandLock.unlock()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let oldFlags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, oldFlags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, oldFlags) }
        let deadline = Date().addingTimeInterval(timeout)
        var bytes = [UInt8](repeating: 0, count: 65536)
        var eof = false
        while !eof || process.isRunning {
            if !releasingPort { try checkGeneration(expected) }
            if Date() >= deadline {
                if process.isRunning { process.terminate() }
                let grace = Date().addingTimeInterval(0.5)
                while process.isRunning && Date() < grace { usleep(10_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw Failure.timedOut
            }
            if eof { usleep(10_000); continue }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count > 0 {
                guard output.count + count <= limit else {
                    if process.isRunning { process.terminate() }
                    throw Failure.resourceLimit
                }
                output.append(bytes, count: count)
            } else if count == 0 { eof = true }
            else if errno == EAGAIN || errno == EINTR {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&descriptor, 1, 50)
            } else { throw Failure.commandFailed }
        }
        if !releasingPort { try checkGeneration(expected) }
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

    private var releaseForward: NativeMirrorSDK.Cleanup {
        { [weak self] args, timeout in
            guard let self else { throw Failure.cancelled }
            // Closing a window cancels input, but must not cancel an in-flight
            // reclamation of the startup stream's forwarding rules.
            let data = try self.run(["-t", self.serial] + args, timeout: timeout, releasingPort: true)
            return String(decoding: data, as: UTF8.self)
        }
    }

    private func inspectTools(for bridge: NativeMirrorSDK, ticket: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [self, weak bridge] in
            guard generation() == ticket,
                  let info = try? run(["-t", serial, "shell", NativeMirrorSDK.inspectTools],
                                      timeout: 2, limit: 1024, generation: ticket),
                  generation() == ticket else { return }
            bridge?.supplyToolInfo(String(decoding: info, as: UTF8.self))
        }
    }

    // One replaceable digest, never a serial, screenshot, process dump or command.
    // The mirror helper exits between windows, so ownership has to survive a reopen.
    private func rememberLaunch(_ tick: UInt64, ticket: Int) {
        DispatchQueue.global(qos: .utility).async { [self] in
            guard generation() == ticket,
                  let report = try? shell(MirrorDaemon.inspect, timeout: 2),
                  let daemon = MirrorDaemon(report), daemon.birth >= tick, daemon.birth - tick <= 500,
                  generation() == ticket else { return }
            try? daemon.receipt(for: serial).write(to: daemonReceipt, options: .atomic)
        }
    }

    private func noForwards(_ ticket: Int) throws -> Bool {
        let data = try run(["fport", "ls"], timeout: 2, limit: 4096, generation: ticket)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "[Empty]"
    }

    // Check by process name first. Only inspect HDC's routing arguments.
    // Other programs (including wrappers with HDC examples in their argv)
    // must not look like an active device client.
    private static func hostIdle() -> Bool {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        let stride = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0, size < 32 * 1024 * 1024 else { return false }
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 128)
        size = entries.count * stride
        guard sysctl(&mib, 4, &entries, &size, nil, 0) == 0, size > 0, size % stride == 0 else { return false }
        for i in 0..<(size / stride) {
            let name = withUnsafeBytes(of: &entries[i].kp_proc.p_comm) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if name == "PuraPhotos" { return false }
            guard name == "hdc" else { continue }
            let pid = entries[i].kp_proc.p_pid
            var query = [CTL_KERN, KERN_PROCARGS2, pid]
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            var length = bytes.count
            if sysctl(&query, 3, &bytes, &length, nil, 0) != 0 {
                if errno == ESRCH { continue }
                return false
            }
            guard length > MemoryLayout<Int32>.size, length < bytes.count else { return false }
            let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
            let raw = bytes[MemoryLayout<Int32>.size..<length]
            guard argc > 1, let end = raw.firstIndex(of: 0) else { return false }
            // Read at most argv[0], the server option and the target.
            // Never decode a shell payload, a filename or the environment.
            let limit = min(argc, 5)
            let fields = raw[end...].drop(while: { $0 == 0 })
                .split(separator: 0, maxSplits: limit, omittingEmptySubsequences: false)
            guard fields.count > limit else { return false }
            let first = String(decoding: fields[1], as: UTF8.self)
            let routeLength: Int
            switch first {
            case "-m":
                guard argc == 4 else { return false }
                routeLength = 3
            case "-s": routeLength = 4
            case "-t", "list": routeLength = 2
            default: return false
            }
            guard limit > routeLength else { return false }
            if first == "-s", !["-t", "list"].contains(String(decoding: fields[3], as: UTF8.self)) { return false }
            if !unrelatedHDC(fields[1...routeLength].map({ String(decoding: $0, as: UTF8.self) })) { return false }
        }
        return true
    }

    static func unrelatedHDC(_ arguments: [String]) -> Bool {
        var args = arguments[...]
        if args.count == 3 && args.starts(with: ["-m", "-s"]) { return true }
        if args.first == "-s" { args = args.dropFirst(2) }
        if args.starts(with: ["list", "targets"]) { return true }
        if args.first == "-t", let target = args.dropFirst().first,
           target.range(of: #"^(127\.0\.0\.1|localhost):[1-9][0-9]{0,4}$"#, options: .regularExpression) != nil { return true }
        return false
    }

    private func owns(_ daemon: MirrorDaemon) -> Bool {
        guard let stamp = try? daemonReceipt.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              stamp.fileSize == 32, let date = stamp.contentModificationDate,
              (0...86400).contains(-date.timeIntervalSinceNow) else { return false }
        return (try? Data(contentsOf: daemonReceipt)) == daemon.receipt(for: serial)
    }

    // Called on the capture queue only after the failed bridge and its forwards
    // have been retired. Reuse a healthy service. An uncertain owner, another
    // client, an unstable socket set or a cancelled window vetoes a reset.
    enum Recovery: Equatable {
        case retry, idle(MirrorDaemon), reset, busy, unknownDaemon, unowned, changed, unavailable
    }

    @discardableResult
    func recoverSDK(stalled: Bool, ticket: Int, previousIdle: MirrorDaemon? = nil,
                    hostIdle: () -> Bool = NativeMirrorDevice.hostIdle) -> Recovery {
        do {
            var outcome = Recovery.retry
            try checkGeneration(ticket)
            if stalled {
                try verifySingleUSB()
                guard try startupPrivacy() == .ready, try noForwards(ticket) else { return .busy }
                let report = try shell(MirrorDaemon.inspect, timeout: 2)
                let observed = MirrorDaemon(report)
                guard report == "ABSENT" || observed != nil else { return .unknownDaemon }
                if let daemon = observed {
                    // A server can accept the connections but leave no peers
                    // after client teardown. Give it a fresh connection first.
                    // Only two consecutive silent, forwarded attempts against
                    // this exact idle instance may trigger the extra reset.
                    if daemon.idle && previousIdle == nil {
                        if owns(daemon) { outcome = .idle(daemon) }
                    } else {
                        guard let command = daemon.resetCommand(after: previousIdle), hostIdle() else { return .busy }
                        guard owns(daemon) else { return .unowned }
                        usleep(180_000)
                        try checkGeneration(ticket)
                        guard try MirrorDaemon(shell(MirrorDaemon.inspect, timeout: 2)) == daemon else { return .changed }
                        try verifySingleUSB()
                        guard try startupPrivacy() == .ready, try noForwards(ticket), hostIdle() else { return .busy }
                        let reset = try run(["-t", serial, "shell", command], timeout: 2, limit: 512, generation: ticket)
                        guard String(decoding: reset, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "RESET" else { return .changed }
                        usleep(100_000)
                        guard try shell(MirrorDaemon.inspect, timeout: 2) == "ABSENT" else { return .changed }
                        outcome = .reset
                    }
                }
            }
            try checkGeneration(ticket)
            lock.withLock { sdkFailed = false }
            return outcome
        } catch { return .unavailable }
    }

    var commandTicket: Int { generation() }

    // The first SDK attempt already performs a complete USB and focus check.
    // Overlap local JVM initialisation and display discovery with the two WMS
    // queries. No serial or capture command enters the bridge at this point.
    func checkSDKStartup(resuming: Bool = false) throws -> PrivacyState {
        let ticket = generation()
        // While covered, poll only the usual focus state. Do not spin up a
        // runtime or query display geometry on every locked-screen tick.
        let resumed = resuming ? try startupPrivacy() : nil
        let checked = ProcessInfo.processInfo.systemUptime
        if let resumed, resumed != .ready { return resumed }
        try checkGeneration(ticket)
        guard let sdkURL else { try verifySingleUSB(); return try privacyState() }
        let bridge = NativeMirrorSDK(serial: serial, hdc: hdc, launcher: sdkURL,
            cleanup: releaseForward, cancelled: { [weak self] in self?.generation() != ticket })
        let runtime = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: runtime) { try? bridge.prepare() }
        do { try verifySingleUSB() }
        catch { runtime.wait(); bridge.stop(); throw error }
        let verifiedUSB = ProcessInfo.processInfo.systemUptime
        let size = StartupPanel()
        inspectTools(for: bridge, ticket: ticket)
        DispatchQueue.global(qos: .userInitiated).async(group: size.group) { [self] in
            if generation() == ticket { size.value = try? displaySize() }
        }
        let privacy = resumed ?? ((try? startupPrivacy()) ?? .unknown)
        let verifiedFocus = resuming ? checked : ProcessInfo.processInfo.systemUptime
        runtime.wait()
        // A slow panel query must not stall a verified stream. A missing size
        // is refreshed from the first frame before enabling touch injection.
        if privacy == .ready && !resuming { _ = size.group.wait(timeout: .now() + .milliseconds(20)) }
        guard privacy == .ready, generation() == ticket else {
            bridge.stop()
            return privacy == .ready ? .unknown : privacy
        }
        lock.lock()
        let accepted = generation() == ticket && !stoppingVideo && !opening && startup == nil && sdk == nil
        if accepted {
            startup = Startup(bridge: bridge, generation: ticket, panel: size,
                              verifiedUSB: verifiedUSB, verifiedFocus: verifiedFocus)
        }
        lock.unlock()
        if !accepted { bridge.stop(); return .unknown }
        return .ready
    }

    // Single writer, read only after the dispatch group joins.
    private final class StartupPanel: @unchecked Sendable {
        let group = DispatchGroup()
        var value: Size?
        var available: Size? { group.wait(timeout: .now()) == .success ? value : nil }
    }

    func openingPanel() -> Size? {
        if let prepared = lock.withLock({ startup }) { return prepared.panel.available }
        return try? displaySize()
    }

    // Display discovery may finish while the encoder negotiates. Reuse that
    // result once, without waiting on the main actor or carrying it across sessions.
    func takeOpeningDisplay() -> Size? {
        let display = lock.withLock {
            defer { openingDisplay = nil }
            return openingDisplay
        }
        return display?.available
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

    // Some phones return only a service banner when hidumper writes into
    // a pipe or command substitution. Keep both dumps on the HDC terminal.
    // A previous ID is only a query hint, never a cached privacy decision.
    func startupPrivacy() throws -> PrivacyState {
        let listing = "hidumper -s WindowManagerService -a '-a'"
        guard let hint = lock.withLock({ focusHint }) else {
            return try privacyState(dump: shell(listing, timeout: 4))
        }
        let command = listing + " && printf '\\nSCREENMOOR_WINDOW_DETAIL\\n' && " +
            "hidumper -s WindowManagerService -a '-w \(hint)'"
        let result: String
        do { result = try shell(command, timeout: 4) }
        catch Failure.commandFailed { return try privacyState(dump: shell(listing, timeout: 4)) }
        let parts = result.components(separatedBy: "\nSCREENMOOR_WINDOW_DETAIL\n")
        guard parts.count <= 2 else { return .unknown }
        guard parts.count == 2 else { return try privacyState(dump: shell(listing, timeout: 4)) }
        let same = Self.uniqueMatch("Focus window:\\s*([0-9]+)", in: parts[0]) == hint
        return try privacyState(dump: parts[0], detail: same ? parts[1] : nil)
    }

    func privacyState() throws -> PrivacyState { try startupPrivacy() }

    private func privacyState(dump: String, detail supplied: String? = nil) throws -> PrivacyState {
        guard let id = Self.uniqueMatch("Focus window:\\s*([0-9]+)", in: dump),
              UInt64(id) != nil else { return .unknown }
        lock.withLock { focusHint = id }
        let row = dump.split(separator: "\n").map(String.init).first { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            return words.count > 7 && words[3] == id
        } ?? ""
        let app = row.lowercased()
        if app.contains("wechat") || app.contains("tencent.mm") || app.contains("微信") { return .protected }
        if app.contains("screenlock") || app.contains("lockscreen") || app.contains("keyguard") { return .locked }
        guard !row.isEmpty else { return .unknown }
        let detail = try supplied ?? shell("hidumper -s WindowManagerService -a '-w \(id)'", timeout: 4)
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
        let ticket = generation()
        if key == .home || key == .back, let bridge = lock.withLock({ sdk }), try bridge.navigate(key) { return }
        try checkGeneration(ticket)
        if let channel = lock.withLock({ keyChannel }), try channel.send(key) { return }
        try checkGeneration(ticket)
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

    // Only locally mapped, complete key strokes can share a command. Never
    // interpolate pasted text, split a modifier pair or retry a partial batch.
    struct Stroke: Sendable {
        fileprivate let code: Int
        fileprivate let shift: Bool

        static func character(_ text: String) -> Stroke? {
            guard text.count == 1, let first = text.first, let (code, shift) = fastKey(first) else { return nil }
            return Stroke(code: code, shift: shift)
        }

        static let backspace = Stroke(code: Key.backspace.rawValue, shift: false)

        fileprivate var arguments: String {
            shift ? " -d 2047 -d \(code) -u \(code) -u 2047" : " -d \(code) -u \(code)"
        }
    }

    func type(_ strokes: [Stroke]) throws {
        guard (1...4).contains(strokes.count) else { throw Failure.resourceLimit }
        _ = try shell("uinput -K" + strokes.map(\.arguments).joined())
    }

    func inputText(_ text: String, x: Int, y: Int) throws {
        let expected = generation()
        guard !text.isEmpty, text.utf8.count <= 64 * 1024, x >= 0, y >= 0 else { throw Failure.resourceLimit }
        if let stroke = Stroke.character(text) {
            try checkGeneration(expected)
            try type([stroke])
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

    // A verified stall leaves the stream attached for stopVideo() on the
    // capture queue, just like an interruption after the first frame.
    func startVideo(panel: Size? = nil, singleFrame: Bool = false,
                    onPreview: NativeMirrorSDK.Preview? = nil,
                    onHeartbeat: @escaping @Sendable () -> Void = {}, onPacket: @escaping @Sendable (Data) -> Void, onReady: @escaping @Sendable () -> Void,
                    onError: @escaping @Sendable (Failure) -> Void) throws {
        let ticket = generation()
        lock.lock()
        guard transport == nil, sdk == nil, fallback == nil, !opening, !stoppingVideo else {
            lock.unlock()
            throw Failure.videoUnavailable
        }
        opening = true
        let skipExtension = extensionFailed
        let launcher = sdkFailed ? nil : sdkURL
        let prepared = startup?.generation == ticket ? startup : nil
        let stale = prepared == nil ? startup : nil
        openingDisplay = prepared?.panel
        startup = nil
        lock.unlock()
        defer { lock.lock(); opening = false; lock.broadcast(); lock.unlock() }
        stale?.bridge.stop()
        // Recheck the actual USB target and privacy before each new capture process.
        // A rejected extension can take several seconds to return.
        func authoriseCapture(for bridge: NativeMirrorSDK? = nil) throws {
            try checkGeneration(ticket)
            try verifySingleUSB()
            if let bridge { inspectTools(for: bridge, ticket: ticket) }
            guard try startupPrivacy() == .ready else { throw Failure.videoUnavailable }
            try checkGeneration(ticket)
        }
        func startSDK() throws -> Bool {
            guard let launcher else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            if let prepared, prepared.generation == ticket, !preferExtension,
               now - prepared.verifiedFocus <= 0.25, now - prepared.verifiedUSB <= 2 {
                try checkGeneration(ticket)
            } else {
                try authoriseCapture()
            }
            let bridge = MirrorSDKStream(prepared: prepared?.bridge, serial: serial, hdc: hdc,
                launcher: launcher, cleanup: releaseForward, cancelled: { [weak self] in self?.generation() != ticket })
            // Publish before open so even an immediate ready callback can request an IDR.
            let channel = singleFrame ? nil : MirrorKeyChannel(hdc: hdc, serial: serial)
            lock.withLock { sdk = bridge; keyChannel = channel }
            if let channel { DispatchQueue.global(qos: .userInitiated).async { channel.prepare() } }
            do {
                try bridge.open(scale: panel?.encoderScale ?? 1, onImages: onPreview,
                    verifyUpgrade: {
                        // Record the listener before the encoder adds another UiTest
                        // process. This read-only query overlaps upgrade verification.
                        if let tick = bridge.takeLaunchStart() { rememberLaunch(tick, ticket: ticket) }
                        try authoriseCapture(for: $0)
                    }, onPacket: onPacket, onReady: onReady,
                    onError: { [weak self, weak bridge] error in
                        guard let self, let bridge, self.generation() == ticket else { return }
                        let current = self.lock.withLock {
                            guard self.sdk === bridge else { return false }
                            if error != .orientationUnavailable && error != .encoderUnavailable { self.sdkFailed = true }
                            return true
                        }
                        if current { onError(error) }
                    })
                try checkGeneration(ticket)
                return true
            } catch Failure.sdkStalled {
                // Report the stall before waiting for Java and its forwards to
                // exit. Otherwise the generic first-frame watchdog can retire
                // this generation before the session sees the reason to retry.
                try checkGeneration(ticket)
                lock.withLock { sdkFailed = true }
                throw Failure.sdkStalled
            } catch {
                lock.withLock { sdk = nil; keyChannel = nil }
                channel?.stop()
                bridge.stop()
                try checkGeneration(ticket)
                lock.withLock { sdkFailed = true }
                return false
            }
        }
        if !preferExtension, try startSDK() { return }
        if !skipExtension {
            try authoriseCapture()
            let stream = NativeMirrorTransport(serial: serial, extensionURL: extensionURL, run: { [weak self] args, timeout in
                guard let self else { throw Failure.cancelled }
                let cleanup = args.first == "fport" || args.last?.hasSuffix("&& echo removed") == true
                let bytes = try self.run(["-t", self.serial] + args, timeout: timeout, generation: cleanup ? nil : ticket)
                return String(decoding: bytes, as: UTF8.self)
            }, cancelled: { [weak self] in self?.generation() != ticket })
            do {
                try stream.open(scale: panel?.encoderScale ?? 1)
                try checkGeneration(ticket)
                lock.withLock { transport = stream }
                stream.start(onPacket: onPacket, onHeartbeat: onHeartbeat, onError: { [weak self, weak stream] error in
                    guard let self, let stream, self.generation() == ticket else { return }
                    let current = self.lock.withLock {
                        guard self.transport === stream else { return false }
                        if error != .orientationUnavailable { self.extensionFailed = true }
                        return true
                    }
                    if current { onError(error) }
                })
                onReady()
                return
            } catch {
                stream.stop()
                try checkGeneration(ticket)
                // Some releases accept only approved, signed extensions. Do not
                // change device settings or retry a rejected library on every wake.
                lock.withLock { extensionFailed = true }
            }
        }
        if preferExtension, try startSDK() { return }
        try authoriseCapture()
        let lease = try MirrorCaptureLease.acquire(serial: serial, localPort: 0, run: cleanup)
        let capture = NativeMirrorFallback(id: lease.id) { [weak self] command, limit in
            guard let self else { throw Failure.cancelled }
            try self.checkGeneration(ticket)
            let bytes = try self.run(["-t", self.serial, "shell", command], timeout: 7, limit: limit, generation: ticket)
            // A slow transfer may have crossed a privacy transition.
            try self.checkGeneration(ticket)
            guard try self.privacyState() == .ready else { throw Failure.videoUnavailable }
            try self.checkGeneration(ticket)
            return bytes
        }
        let input = NativeMirrorControl { [weak self] command, timeout in
            guard let self else { throw Failure.cancelled }
            let bytes = try self.run(["-t", self.serial, "shell", command], timeout: timeout, generation: ticket)
            return String(decoding: bytes, as: UTF8.self)
        }
        lock.withLock { fallback = capture; control = input; snapshotLease = lease }
        do {
            try capture.start(singleFrame: singleFrame, onPacket: { [weak self] frame in
                if self?.generation() == ticket { onPacket(frame) }
            }, onHeartbeat: onHeartbeat, onError: { [weak self] in
                if self?.generation() == ticket { onError(.videoUnavailable) }
            })
            onReady()
        } catch {
            capture.stop()
            lease.release(using: cleanup)
            lock.withLock { fallback = nil; control = nil; snapshotLease = nil }
            throw error
        }
    }

    func sendTouch(op: TouchOp, x: Int, y: Int) throws {
        guard (0...100_000).contains(x), (0...100_000).contains(y) else { throw Failure.invalidConfiguration }
        let (link, bridge, local) = lock.withLock { (transport, sdk, control) }
        if let link { try link.touch(op, x: x, y: y) }
        else if let bridge { try bridge.touch(op, x: x, y: y) }
        else if let local { try local.sendTouch(op.rawValue, x: x, y: y) }
        else { throw Failure.cancelled }
    }

    func confirmVideo() {
        lock.withLock { sdk }?.confirmVideo()
    }

    func requestKeyframe() throws {
        let (link, bridge) = lock.withLock { (transport, sdk) }
        if let bridge { try bridge.requestKeyframe() }
        else { try link?.send([6]) }
    }

    var supportsDeviceRotation: Bool { lock.withLock { transport != nil || sdk != nil } }

    var canStartSDK: Bool {
        lock.withLock { sdkURL != nil && !sdkFailed && (!preferExtension || extensionFailed) }
    }

    var backendSuffix: String {
        lock.withLock { sdk != nil ? "-SDK" : (fallback != nil ? "-Snapshot" : "") }
    }

    // A hung process can survive until the session watchdog fires without
    // delivering a transport error. Only an actual interruption retires it.
    func retireInterruptedStream() {
        lock.withLock {
            if sdk != nil { sdkFailed = true }
            if transport != nil { extensionFailed = true }
        }
    }

    func setOrientation(_ orientation: Orientation) throws {
        let (link, bridge) = lock.withLock { (transport, sdk) }
        if let bridge { return try bridge.setOrientation(orientation) }
        guard let link else { throw Failure.orientationUnavailable }
        try link.send([orientation == .horizontal ? 5 : 4])
    }

    private func cleanup(_ args: [String], _ timeout: TimeInterval) throws -> String {
        let result = try run(["-t", serial] + args, timeout: timeout)
        return String(decoding: result, as: UTF8.self)
    }

    func stopVideo() {
        lock.lock()
        while stoppingVideo || opening { lock.wait() }
        stoppingVideo = true
        let link = transport, source = fallback, input = control, resource = snapshotLease, bridge = sdk
        let unused = startup, channel = keyChannel
        keyChannel = nil
        startup = nil
        openingDisplay = nil
        sdk = nil
        snapshotLease = nil
        transport = nil
        fallback = nil
        control = nil
        lock.unlock()
        channel?.stop()
        unused?.bridge.stop()
        input?.cancel()
        source?.stop()
        resource?.release(using: cleanup)
        link?.stop()
        bridge?.stop()
        lock.lock()
        stoppingVideo = false
        lock.broadcast()
        lock.unlock()
    }
}

/// One bounded, single-use interactive HDC shell for ordinary hardware keys.
final class MirrorKeyChannel: @unchecked Sendable {
    enum Failure: Error { case cancelled, timedOut, interrupted, rejected }

    private let hdc: URL
    private let serial: String
    private let state = NSLock()
    private let io = NSLock()
    private var stopped = false
    private var attempted = false
    private var ready = false
    private var sequence: UInt64 = 0 // Protected by io, unique to this shell.
    private var process: Process?
    private var master: Int32 = -1

    // The phone's interactive shell echoes and edits long command lines. Set
    // up the fixed command once and send only two decimal fields per key.
    // Neither the key nor the sequence can be interpreted as shell code.
    private static let startReader: String = {
        let codes = NativeMirrorDevice.Key.allCases.filter { $0 != .copy && $0 != .cut }
            .map { String($0.rawValue) }.joined(separator: "|")
        return #"printf 'SM%s\n' READY; while read -r k seq; do "# +
            #"case "$seq" in ''|*[!0-9]*) break;; esac; "# +
            #"case "$k" in \#(codes)) uinput -K -d "$k" -u "$k"; printf 'SM%s:%s\n' "$seq" "$?";; *) break;; esac; done"#
    }()

    init(hdc: URL, serial: String) { self.hdc = hdc; self.serial = serial }

    /// May be called once on a worker queue. A failed warm-up stays unavailable.
    func prepare() {
        io.lock(); defer { io.unlock() }
        guard state.withLock({ !stopped && !attempted }) else { return }
        state.withLock { attempted = true }
        var peer: Int32 = -1
        guard openpty(&master, &peer, nil, nil, nil) == 0 else { return }
        var settings = termios()
        if tcgetattr(peer, &settings) != 0 { close(peer); retire(); return }
        cfmakeraw(&settings)
        if tcsetattr(peer, TCSANOW, &settings) != 0 { close(peer); retire(); return }
        let task = Process()
        task.executableURL = hdc
        task.qualityOfService = .userInitiated
        task.arguments = ["-t", serial, "shell"]
        let handle = FileHandle(fileDescriptor: peer, closeOnDealloc: false)
        task.standardInput = handle; task.standardOutput = handle; task.standardError = handle
        do { try task.run() } catch { close(peer); retire(); return }
        process = task
        close(peer)
        do {
            try awaitPrompt(timeout: 1.5)
            try exchange(Self.startReader, marker: "SMREADY", timeout: 1.5)
            state.withLock { ready = !stopped }
        }
        catch { retire() }
    }

    /// False means no key command was written, so a caller may use its normal path.
    /// Any error after a write is terminal and must never trigger a resend.
    func send(_ key: NativeMirrorDevice.Key) throws -> Bool {
        guard key != .copy && key != .cut else { return false }
        // Never queue the first key behind a shell waiting for its prompt.
        // Falling back is safe here because no part of this key was written.
        guard try state.withLock({
            if stopped { throw Failure.cancelled }
            return ready
        }) else { return false }
        io.lock(); defer { io.unlock() }
        if state.withLock({ stopped }) { throw Failure.cancelled }
        guard let process, process.isRunning, master >= 0 else { return false }
        sequence += 1
        do {
            try exchange("\(key.rawValue) \(sequence)", marker: "SM\(sequence):0", timeout: 1.5)
            return true
        } catch {
            retire()
            throw error
        }
    }

    /// Revocation is immediate even if an I/O poll is in progress.
    func cancel() { state.withLock { stopped = true } }

    /// Call on a worker queue after cancel(); waits briefly for the child to exit.
    func stop() {
        cancel()
        io.lock(); retire(); io.unlock()
    }

    private func awaitPrompt(timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var tail = [UInt8]()
        while Date() < deadline {
            if state.withLock({ stopped }) { throw Failure.cancelled }
            var wait = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 50)
            if ready < 0 { throw Failure.interrupted }
            if ready == 0 { continue }
            guard wait.revents & Int16(POLLIN) != 0 else { throw Failure.interrupted }
            var buffer = [UInt8](repeating: 0, count: 256)
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { throw Failure.interrupted }
            for byte in buffer.prefix(count) {
                tail.append(byte)
                if tail.count > 256 { tail.removeFirst(tail.count - 256) }
                if (byte == 32) && (tail.suffix(2).elementsEqual([36, 32]) || tail.suffix(2).elementsEqual([35, 32])) { return }
            }
        }
        throw Failure.timedOut
    }

    private func exchange(_ command: String, marker: String, timeout: TimeInterval) throws {
        guard !state.withLock({ stopped }) else { throw Failure.cancelled }
        let bytes = Array((command + "\n").utf8)
        var sent = 0
        while sent < bytes.count {
            if state.withLock({ stopped }) { throw Failure.cancelled }
            var wait = pollfd(fd: master, events: Int16(POLLOUT), revents: 0)
            guard poll(&wait, 1, 50) > 0, wait.revents & Int16(POLLOUT) != 0 else { throw Failure.interrupted }
            state.lock()
            if stopped { state.unlock(); throw Failure.cancelled }
            let count = bytes.withUnsafeBytes { raw in write(master, raw.baseAddress!.advanced(by: sent), bytes.count - sent) }
            state.unlock()
            guard count > 0 else { throw Failure.interrupted }
            sent += count
        }
        let deadline = Date().addingTimeInterval(timeout)
        var line = [UInt8]()
        while Date() < deadline {
            if state.withLock({ stopped }) { throw Failure.cancelled }
            var wait = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 50)
            if ready < 0 { throw Failure.interrupted }
            if ready == 0 { continue }
            guard wait.revents & Int16(POLLIN) != 0 else { throw Failure.interrupted }
            var buffer = [UInt8](repeating: 0, count: 2048)
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { throw Failure.interrupted }
            for byte in buffer.prefix(count) {
                if byte == 10 {
                    let value = String(decoding: line.filter { $0 != 13 }, as: UTF8.self)
                    if value == marker { return }
                    if value.hasPrefix("SM"), value.contains(":") { throw Failure.rejected }
                    line.removeAll(keepingCapacity: true)
                } else {
                    line.append(byte)
                    if line.count > 4096 { line.removeAll(keepingCapacity: true) }
                }
            }
        }
        throw Failure.timedOut
    }

    private func retire() {
        state.withLock { ready = false }
        if master >= 0 { close(master); master = -1 }
        if let process {
            if process.isRunning { process.terminate() }
            let deadline = Date().addingTimeInterval(0.3)
            while process.isRunning && Date() < deadline { usleep(10_000) }
            self.process = nil
        }
    }
}
