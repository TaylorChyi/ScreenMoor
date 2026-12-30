import Darwin
import Foundation
import CryptoKit

/// A launch receipt is deliberately narrower than a PID. A reused PID, a new
/// listener, a different USB device or an unrelated UiTest owner cannot match.
struct MirrorDaemon: Equatable {
    let pid: UInt32
    let birth: UInt64
    let listener: UInt64
    let peers: Set<UInt64>
    let orphaned: Bool
    let idle: Bool

    // Filter on the phone. Never bring back other process names or sockets.
    static let inspect = #"""
    p=$(pidof uitest)
    if [ "$?" = 1 ] && [ -z "$p" ]; then echo ABSENT; exit 0; fi
    case "$p" in ''|*[!0-9]*) exit 1;; esac
    grep -Eq '^TracerPid:[[:space:]]+0[[:space:]]*$' /proc/$p/status || exit 1
    ps -p "$p" -o PID,PPID,USER,STAT,ARGS | tail -1
    cut -d ' ' -f 22 /proc/$p/stat
    grep '@uitest_socket$' /proc/net/unix || exit 1
    echo END
    """#

    init?(_ report: String) {
        let rows = report.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        guard (4...68).contains(rows.count), rows.last == ["END"], rows[0].count == 7,
              rows[0][1...2] == ["1", "shell"], ["S","R"].contains(rows[0][3]),
              rows[0][4...] == ["uitest","start-daemon","singleness"],
              let pid = UInt32(rows[0][0]), pid > 1, pid <= Int32.max,
              rows[1].count == 1, let birth = UInt64(rows[1][0]), birth > 0 else { return nil }
        var listener: UInt64?
        var peers = Set<UInt64>()
        var active = false
        for row in rows.dropFirst(2).dropLast() {
            guard row.count == 8, row[2] == "0", row[4] == "1", row[7] == "@uitest_socket",
                  let inode = UInt64(row[6]), inode > 0 else { return nil }
            switch (row[3], row[5]) {
            case ("10000", "1") where listener == nil && row[1] == "00000002":
                listener = inode
            case ("0", "3"):
                guard peers.insert(inode).inserted else { return nil }
                if row[1] != "00000001" { active = true }
            default: return nil
            }
        }
        guard let listener, !peers.contains(listener) else { return nil }
        self.pid = pid
        self.birth = birth
        self.listener = listener
        self.peers = peers
        idle = peers.isEmpty && rows[0][3] == "S"
        orphaned = !active && !peers.isEmpty && rows[0][3] == "S"
    }

    func receipt(for serial: String) -> Data {
        Data(SHA256.hash(data: Data("v1:\(serial):\(pid):\(birth):\(listener)".utf8)))
    }

    // Match the entire observed socket set again in the signal's shell. Never
    // interpolate untrusted report text or use a process-name-wide signal.
    func resetCommand(after previousIdle: MirrorDaemon? = nil) -> String? {
        if let previousIdle {
            guard idle, previousIdle == self else { return nil }
        } else if !orphaned { return nil }
        let ids = peers.sorted().map(String.init).joined(separator: "|")
        let peerCheck = #"""
        [ "$(echo "$sockets" | grep -Ec ' 00000001 0 0 1 3 (\#(ids)) @uitest_socket$')" -eq \#(peers.count) ] || exit 1
        """#
        return #"""
        [ "$(pidof uitest)" = "\#(pid)" ] || exit 1
        ps -p \#(pid) -o PPID,USER,STAT,ARGS | grep -Eq '^[[:space:]]*1[[:space:]]+shell[[:space:]]+S[[:space:]]+uitest start-daemon singleness[[:space:]]*$' || exit 1
        tasks=$(ps -A -o ARGS) || exit 1
        [ -n "$tasks" ] || exit 1
        echo "$tasks" | grep -Eq '([a]a test|[h]ypium|[u]itest uiInput|[h]dc file |[s]martperf)'
        [ "$?" = 1 ] || exit 1
        sockets=$(grep '@uitest_socket$' /proc/net/unix) || exit 1
        [ "$(echo "$sockets" | wc -l)" -eq \#(peers.count + 1) ] || exit 1
        echo "$sockets" | grep -Eq ' 00000002 0 10000 1 1 \#(listener) @uitest_socket$' || exit 1
        \#(peers.isEmpty ? ":" : peerCheck)
        grep -Eq '^TracerPid:[[:space:]]+0[[:space:]]*$' /proc/\#(pid)/status || exit 1
        [ "$(cut -d ' ' -f 22 /proc/\#(pid)/stat)" = "\#(birth)" ] && kill -9 \#(pid) && echo RESET
        """#
    }
}

/// One isolated SDK subprocess for an image stream or encoder. Its input is line-delimited JSON;
/// output is a type byte and a four-byte big-endian payload length.
final class NativeMirrorSDK: @unchecked Sendable {
    typealias Failure = NativeMirrorDevice.Failure
    private let serial: String
    private let hdc: URL
    private let launcher: URL
    private let cancelled: @Sendable () -> Bool
    private let lock = NSCondition()
    private let writeLock = NSLock()
    private let touchLock = NSLock()
    private let navigationLock = NSLock()
    private var process: Process?
    private var input: Pipe?
    private var preparedOutput: Pipe?
    private var portDirectory: URL?
    private var inspection: (reply: String, at: TimeInterval)?
    private var idleAt: UInt64?
    typealias Cleanup = @Sendable ([String], TimeInterval) throws -> String
    private let cleanup: Cleanup?
    private var stopping = false
    private var sharedCapture = false
    private var navigationReply: UInt8?
    private var navigationDisabled = false
    private var contact: (x: Int, y: Int)?

    init(serial: String, hdc: URL, launcher: URL, cleanup: Cleanup? = nil, cancelled: @escaping @Sendable () -> Bool) {
        self.cleanup = cleanup
        self.serial = serial
        self.hdc = hdc
        self.launcher = launcher
        self.cancelled = cancelled
    }

    deinit { stop() }

    // Start only the local runtime. The helper blocks on stdin and receives
    // neither a target nor a command until the device checks have passed.
    func prepare() throws {
        guard !cancelled() else { throw Failure.cancelled }
        guard serial.range(of: "^[A-Za-z0-9_-]{8,}$", options: .regularExpression) != nil,
              hdc.isFileURL, launcher.isFileURL, hdc.path.hasPrefix("/"), launcher.path.hasPrefix("/") else {
            throw Failure.invalidConfiguration
        }
        lock.lock()
        if preparedOutput != nil && !stopping { lock.unlock(); return }
        guard process == nil, !stopping else { lock.unlock(); throw Failure.videoUnavailable }
        let child = Process()
        child.executableURL = launcher
        child.qualityOfService = .userInitiated
        child.arguments = ["--mirror-sdk"]
        let stdin = Pipe(), stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        if cleanup != nil {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("ScreenMoor-ports-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch { lock.unlock(); throw Failure.videoUnavailable }
            portDirectory = directory
            var env = ProcessInfo.processInfo.environment
            env["SCREENMOOR_REAL_HDC"] = hdc.path
            env["SCREENMOOR_PORT_DIR"] = directory.path
            child.environment = env
        }
        do { try child.run() } catch {
            if let portDirectory { try? FileManager.default.removeItem(at: portDirectory) }
            portDirectory = nil
            lock.unlock()
            throw Failure.videoUnavailable
        }
        let writeFD = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let flags = fcntl(writeFD, F_GETFL)
        _ = fcntl(writeFD, F_SETFL, flags | O_NONBLOCK)
        process = child
        input = stdin
        preparedOutput = stdout
        navigationDisabled = false
        navigationReply = nil
        contact = nil
        lock.unlock()
    }

    // These are read-only tool metadata queries made by the bundled SDK.
    // Batch them during negotiation, without ever caching USB, focus, process
    // state or permissions. Invalid replies simply use the SDK's normal calls.
    static let inspectTools = "pidof uitest >/dev/null; if [ \"$?\" = 1 ]; then " +
        "printf 'IDLE '; cut -d ' ' -f 22 /proc/self/stat; fi; " +
        "file /system/bin/uitest; /system/bin/uitest --version; " +
        "cat /data/local/tmp/agent.so | grep -a UITEST_AGENT_LIBRARY"

    static func toolInfo(_ text: String) -> [String]? {
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count == 3, text.utf8.count <= 512,
              lines[0].hasPrefix("/system/bin/uitest: ELF "),
              lines[0].utf8.allSatisfy({ (32...126).contains($0) }),
              lines[1].range(of: #"^[0-9]{1,4}(\.[0-9]{1,4}){2,3}$"#, options: .regularExpression) != nil,
              lines[2].range(of: #"^UITEST_AGENT_LIBRARY@v[0-9]+\.[0-9]+\.[0-9]+#[0-9]+\.[0-9]+\.[0-9]+$"#,
                             options: .regularExpression) != nil else { return nil }
        return lines
    }

    func supplyToolInfo(_ response: String, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        var reply = response
        if response.hasPrefix("IDLE "), let end = response.firstIndex(of: "\n"),
           let tick = UInt64(response[..<end].dropFirst(5)), tick > 0 {
            lock.withLock { if !stopping { idleAt = tick } }
            reply = String(response[response.index(after: end)...])
        }
        guard let lines = Self.toolInfo(reply), !cancelled() else { return }
        lock.withLock {
            guard !stopping, let portDirectory else { return }
            inspection = (reply, time)
            // The launcher only reads these during initial negotiation, before
            // it has forwarded a socket or uploaded any SDK component.
            for (name, line) in zip(["tool", "version", "agent"], lines) {
                try? Data((line + "\n").utf8).write(to: portDirectory.appendingPathComponent(name), options: .atomic)
            }
        }
    }

    private func marked(_ name: String) -> Bool {
        guard !stopping, let portDirectory else { return false }
        return FileManager.default.fileExists(atPath: portDirectory.appendingPathComponent(name).path)
    }

    var hasImageForward: Bool { lock.withLock { marked("images-ready") } }
    func takeLaunchStart() -> UInt64? {
        lock.withLock {
            guard marked("launch"), marked("images-ready") else { return nil }
            defer { idleAt = nil }
            return idleAt
        }
    }
    var supportsUpgrade: Bool { lock.withLock { sharedCapture && !stopping && process != nil } }

    // Only the two children of this one open can share metadata. The encoder
    // still checks the current USB target and focused window independently.
    func shareInspection(with encoder: NativeMirrorSDK) -> Bool {
        guard encoder.serial == serial, encoder.hdc == hdc, !cancelled(),
              let sample = lock.withLock({ !stopping && marked("images-ready") && !marked("changed") ? inspection : nil }),
              ProcessInfo.processInfo.systemUptime - sample.at <= 3 else { return false }
        encoder.supplyToolInfo(sample.reply, at: sample.at)
        return true
    }

    typealias Preview = @Sendable (Data) -> Void

    func open(scale: Int, liveImages: Bool = false, onPreview: Preview? = nil, onVideo: Preview? = nil,
              onPacket: @escaping @Sendable (Data) -> Void,
              onReady: @escaping @Sendable () -> Void,
              onError: @escaping @Sendable (Failure) -> Void) throws {
        guard (1...8).contains(scale) else { throw Failure.invalidConfiguration }
        try prepare()
        lock.lock()
        guard let child = process, let stdout = preparedOutput, !stopping else {
            lock.unlock()
            throw Failure.videoUnavailable
        }
        preparedOutput = nil
        lock.unlock()
        do {
            var command: [String: Any] = ["op": liveImages ? "images" : "open", "serial": serial, "hdc": hdc.path, "scale": scale]
            if onPreview != nil { command["preview"] = 1 }
            try send(command)
        } catch {
            stop()
            throw error
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Only the reader closes this descriptor. A concurrent stop must
            // never let poll/read observe a descriptor reused by a new session.
            defer { try? stdout.fileHandleForReading.close() }
            self?.receive(child, from: stdout.fileHandleForReading, liveImages: liveImages,
                          onPreview: onPreview, onVideo: onVideo, onPacket: onPacket, onReady: onReady, onError: onError)
        }
    }

    func touch(_ op: NativeMirrorDevice.TouchOp, x: Int, y: Int) throws {
        guard (0...32_767).contains(x), (0...32_767).contains(y) else { throw Failure.invalidConfiguration }
        touchLock.lock()
        defer { touchLock.unlock() }
        lock.lock()
        let previous = contact
        if op != .down && previous == nil { lock.unlock(); return }
        lock.unlock()
        if op == .up, let previous, previous != (x, y) {
            try? send(["op": "move", "x": x, "y": y])
        }
        try send(["op": op.rawValue, "x": x, "y": y])
        lock.lock()
        if process != nil && !stopping { contact = op == .up ? nil : (x, y) }
        lock.unlock()
    }

    func requestKeyframe() throws { try send(["op": "keyframe"]) }
    func upgrade() throws { try send(["op": "upgrade"]) }
    func retireImages() throws { try send(["op": "retire"]) }
    // Keep just one request outstanding. A lost response must never
    // duplicate a navigation action on the fallback channel.
    func navigate(_ key: NativeMirrorDevice.Key) throws -> Bool {
        guard key == .home || key == .back else { return false }
        navigationLock.lock()
        defer { navigationLock.unlock() }
        guard lock.withLock({
            navigationReply = nil
            return !stopping && sharedCapture && !navigationDisabled
        }) else { return false }
        try send(["op": key == .home ? "home" : "back"])
        let deadline = Date().addingTimeInterval(1.5)
        lock.lock()
        defer { lock.unlock() }
        while navigationReply == nil && !stopping && process != nil && !cancelled() {
            if !lock.wait(until: deadline) { break }
        }
        guard !stopping, process != nil, !cancelled() else { throw Failure.cancelled }
        if navigationReply == 7 { return true }
        navigationDisabled = true
        if navigationReply == 8 { return false }
        throw navigationReply == nil ? Failure.timedOut : Failure.commandFailed
    }
    func setOrientation(_ orientation: NativeMirrorDevice.Orientation) throws {
        try send(["op": orientation.rawValue])
    }

    func stop() { stop(matching: nil) }

    private func stop(matching expected: Process?) {
        lock.lock()
        while stopping { lock.wait() }
        guard let child = process else { lock.unlock(); return }
        if let expected, child !== expected { lock.unlock(); return }
        stopping = true
        sharedCapture = false
        lock.broadcast()
        inspection = nil
        let held = contact
        let unusedOutput = preparedOutput
        preparedOutput = nil
        contact = nil
        lock.unlock()

        writeLock.lock()
        if let fd = input?.fileHandleForWriting.fileDescriptor {
            if let held { try? Self.writeLine(["op": "up", "x": held.x, "y": held.y], to: fd) }
            // A bounded best-effort close; termination below is authoritative.
            if unusedOutput == nil { try? Self.writeLine(["op": "close"], to: fd) }
        }
        try? input?.fileHandleForWriting.close()
        writeLock.unlock()

        try? unusedOutput?.fileHandleForReading.close()
        Self.terminate(child)
        if let portDirectory {
            releasePorts(in: portDirectory)
            self.portDirectory = nil
        }
        lock.lock()
        if process === child { process = nil; input = nil }
        stopping = false
        lock.broadcast()
        lock.unlock()
    }

    private func releasePorts(in directory: URL) {
        defer { try? FileManager.default.removeItem(at: directory) }
        guard let cleanup, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              names.contains(where: { $0.hasPrefix("video-") || $0.hasPrefix("uitest-") ||
                                      $0.hasPrefix("grpc-") || UInt16($0) != nil }),
              let rules = try? cleanup(["fport", "ls"], 1) else { return }
        // A successful add from this child AND a matching current forward are required.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        for (port, endpoint) in Self.ownedPorts(names, rules: rules, serial: serial).prefix(12) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            _ = try? cleanup(["fport", "rm", "tcp:\(port)", endpoint], 0.6)
        }
    }

    static func ownedPorts(_ names: [String], rules: String, serial: String) -> [(UInt16, String)] {
        let markers = Set(names)
        return rules.split(separator: "\n").compactMap { row in
            let items = row.split(whereSeparator: \.isWhitespace)
            guard items.count == 4, items[0] == serial, items[1].hasPrefix("tcp:"),
                  items[3] == "[Forward]",
                  let port = UInt16(items[1].dropFirst(4)), port > 0,
                  items[1] == "tcp:\(port)" else { return nil }
            switch items[2] {
            case "localabstract:uitest_socket" where markers.contains(String(port)),
                 "tcp:8012" where markers.contains("uitest-\(port)"),
                 "tcp:5000" where markers.contains("grpc-\(port)"),
                 "localabstract:scrcpy_grpc_socket" where markers.contains("video-\(port)"):
                return (port, String(items[2]))
            default: return nil
            }
        }
    }

    private func send(_ object: [String: Any]) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !cancelled() else { throw Failure.cancelled }
        lock.lock()
        let fd = !stopping ? input?.fileHandleForWriting.fileDescriptor : nil
        lock.unlock()
        guard let fd else { throw Failure.videoUnavailable }
        try Self.writeLine(object, to: fd)
    }

    private static func writeLine(_ object: [String: Any], to fd: Int32) throws {
        guard let json = try? JSONSerialization.data(withJSONObject: object), json.count < 1024 else {
            throw Failure.invalidResponse
        }
        let data = json + Data([10])
        let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw Failure.invalidResponse }
            var offset = 0
            while offset < data.count {
                let count = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if count > 0 { offset += count; continue }
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EAGAIN && DispatchTime.now().uptimeNanoseconds < deadline {
                    var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&event, 1, 20)
                    continue
                }
                throw Failure.videoUnavailable
            }
        }
    }

    private func receive(_ child: Process, from reader: FileHandle, liveImages: Bool, onPreview: Preview?, onVideo: Preview?,
                         onPacket: @escaping @Sendable (Data) -> Void,
                         onReady: @escaping @Sendable () -> Void,
                         onError: @escaping @Sendable (Failure) -> Void) {
        var failure: Failure?
        var waitingForVideo = true
        var previews = 0
        // The session watchdog covers a missing first image. Once the image
        // stream is interactive, let the SDK finish its own encoder retries.
        // Cancelling during an agent restart would strand the session on JPEG.
        let startupTimeout: UInt64 = liveImages ? 12 : 40
        loop: while isActive(child) {
            guard let header = readExactly(reader, child: child, count: 5,
                                           timeout: waitingForVideo ? startupTimeout : 24) else {
                if isActive(child) { failure = cancelled() ? .cancelled : .videoUnavailable }
                break
            }
            let length = header.dropFirst().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length <= 8 * 1024 * 1024 else { failure = .resourceLimit; break }
            guard let payload = readExactly(reader, child: child, count: Int(length)) else {
                if isActive(child) { failure = cancelled() ? .cancelled : .videoUnavailable }
                break
            }
            guard isActive(child) else { break }
            switch header[0] {
            case 6 where liveImages && length == 0 && waitingForVideo:
                lock.withLock { if !stopping { sharedCapture = true } }
            case 7...9 where length == 0 && supportsUpgrade:
                lock.withLock { navigationReply = header[0]; lock.broadcast() }
            case 10 where length == 0 && liveImages && !waitingForVideo && supportsUpgrade:
                onError(.encoderUnavailable)
            case 5 where liveImages:
                guard length <= 2 * 1024 * 1024, payload.starts(with: [0xff, 0xd8, 0xff]),
                      payload.suffix(2).elementsEqual([0xff, 0xd9]) else { continue }
                waitingForVideo = false
                onPacket(payload)
            case 1 where !liveImages && length > 0:
                waitingForVideo = false
                onPacket(payload)
            case 1 where liveImages && length > 0 && supportsUpgrade && onVideo != nil:
                onVideo?(payload)
            case 2 where length == 0: onReady()
            case 3 where length == 0: failure = .videoUnavailable; break loop
            case 4:
                // A preview must never reset the video watchdog, join the AVC
                // prediction chain, or replace a frame from the live encoder.
                guard waitingForVideo, let onPreview, previews < 3, length <= 2 * 1024 * 1024,
                      payload.starts(with: [0xff, 0xd8, 0xff]), payload.suffix(2).elementsEqual([0xff, 0xd9])
                else { continue }
                previews += 1
                onPreview(payload)
            default: failure = .invalidResponse; break loop
            }
        }
        if let failure, isActive(child) { onError(failure) }
        stop(matching: child)
    }

    private func isActive(_ child: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return process === child && !stopping
    }

    private func readExactly(_ handle: FileHandle, child: Process, count: Int, timeout: UInt64 = 24) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let fd = handle.fileDescriptor
        let deadline = DispatchTime.now().uptimeNanoseconds + timeout * 1_000_000_000
        let complete = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < count && !cancelled() && isActive(child) {
                guard DispatchTime.now().uptimeNanoseconds < deadline else { return false }
                var event = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
                let ready = poll(&event, 1, 100)
                if ready < 0 { if errno == EINTR { continue }; return false }
                if ready == 0 { continue }
                let received = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if received == 0 { return false }
                if received < 0 { if errno == EINTR || errno == EAGAIN { continue }; return false }
                offset += received
            }
            return offset == count
        }
        return complete ? data : nil
    }

    private static func terminate(_ child: Process) {
        // A blocked open cannot consume EOF. Start the JVM shutdown hook
        // promptly, retaining the full device-stop grace period below.
        let grace = DispatchTime.now().uptimeNanoseconds + 500_000_000
        while child.isRunning && DispatchTime.now().uptimeNanoseconds < grace { usleep(10_000) }
        if child.isRunning { child.terminate() }
        // If the SDK was blocking inside open, only SIGTERM could start
        // its shutdown hook. Give that hook the same two-second stop budget.
        let forced = DispatchTime.now().uptimeNanoseconds + 2_250_000_000
        while child.isRunning && DispatchTime.now().uptimeNanoseconds < forced { usleep(10_000) }
        if child.isRunning {
            kill(child.processIdentifier, SIGKILL)
            let exit = DispatchTime.now() + .milliseconds(500)
            while child.isRunning && .now() < exit { usleep(10_000) }
        }
        // Foundation reaps the child. waitUntilExit() on a different queue
        // can pump an unrelated run loop even after the child has exited.
    }
}

/// Reuse a connected image session for AVC when the bridge supports it.
/// Otherwise keep the two SDK instances in separate runtimes.
final class MirrorSDKStream: @unchecked Sendable {
    typealias Failure = NativeMirrorDevice.Failure
    private let cancelled: @Sendable () -> Bool
    private let initial: NativeMirrorSDK
    private let encoder: NativeMirrorSDK
    private let gate = NSLock()
    private var images = false
    private var shared = false
    private var hasImage = false
    private var hasVideo = false
    private var lostEncoder = false
    private var lostSharedImage = false
    func takeLaunchStart() -> UInt64? { initial.takeLaunchStart() }
    private var stopped = false
    private var held: NativeMirrorSDK?
    private var video: NativeMirrorSDK { images && !shared ? encoder : initial }

    init(prepared: NativeMirrorSDK?, serial: String, hdc: URL, launcher: URL,
         cleanup: @escaping NativeMirrorSDK.Cleanup, cancelled: @escaping @Sendable () -> Bool) {
        self.cancelled = cancelled
        initial = prepared ?? NativeMirrorSDK(serial: serial, hdc: hdc, launcher: launcher, cleanup: cleanup, cancelled: cancelled)
        encoder = NativeMirrorSDK(serial: serial, hdc: hdc, launcher: launcher, cleanup: cleanup, cancelled: cancelled)
    }

    func open(scale: Int, onImages: NativeMirrorSDK.Preview?, verifyUpgrade: (NativeMirrorSDK?) throws -> Void,
              onPacket: @escaping @Sendable (Data) -> Void,
              onReady: @escaping @Sendable () -> Void,
              onError: @escaping @Sendable (Failure) -> Void) throws {
        gate.withLock { images = onImages != nil }
        if let onImages {
            // A full interactive stream is never delivered via the still-preview
            // callback. It uses the bounded latest-image decoder and normal input gate.
            let ready = DispatchSemaphore(value: 0)
            let started: Void? = try? initial.open(scale: scale, liveImages: true, onVideo: onPacket, onPacket: { [weak self] data in
                guard let self else { return }
                self.gate.withLock {
                    guard !self.stopped, !self.hasVideo else { return }
                    if !self.hasImage { ready.signal() }
                    self.hasImage = true
                    onImages(data)
                }
            }, onReady: onReady, onError: { [weak self] error in
                guard let self else { return }
                if error == .encoderUnavailable {
                    if self.gate.withLock({ !self.stopped && self.shared && !self.hasVideo }) {
                        onError(error)
                    }
                    return
                }
                let report = self.gate.withLock {
                    ready.signal()
                    if self.hasImage && !self.shared && self.initial.supportsUpgrade {
                        self.lostSharedImage = true
                    }
                    self.hasImage = false
                    return !self.stopped && (self.shared || !self.hasVideo && self.lostEncoder)
                }
                if report { onError(error) }
            })
            // A forward is sufficient to recheck USB and privacy, but only
            // a valid JPEG proves that the shared service is responsive.
            var verified: TimeInterval?
            if started != nil {
                let start = ProcessInfo.processInfo.systemUptime
                var legacyForward: TimeInterval?
                while ready.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                    if cancelled() || gate.withLock({ stopped }) { throw Failure.cancelled }
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    if initial.supportsUpgrade {
                        if verified == nil, initial.hasImageForward {
                            try verifyUpgrade(nil)
                            verified = ProcessInfo.processInfo.systemUptime
                        }
                        // A late forward is progress. Don't immediately tear it down
                        // just because negotiation consumed the initial four seconds.
                        // Never open a parallel encoder against a silent service.
                        if Self.imageTimedOut(elapsed: elapsed, verifiedAfter: verified.map { $0 - start }) {
                            try gate.withLock {
                                if !hasImage {
                                    if verified != nil && !stopped { throw Failure.sdkStalled }
                                    throw Failure.videoUnavailable
                                }
                            }
                            break
                        }
                    } else if initial.hasImageForward {
                        // The HDC marker can beat the reader of the bridge's
                        // sharing announcement. Let it catch up before opening
                        // a separate encoder for an older bridge.
                        if let legacyForward {
                            if elapsed - legacyForward >= 0.15 { break }
                        } else { legacyForward = elapsed }
                    } else if Self.imageTimedOut(elapsed: elapsed, verifiedAfter: nil) {
                        // A slow JVM is not evidence of a legacy bridge. Never
                        // launch two concurrent negotiations without a forward.
                        throw Failure.videoUnavailable
                    }
                }
            }
            if gate.withLock({ hasImage && initial.supportsUpgrade && !stopped }) {
                if verified.map({ ProcessInfo.processInfo.systemUptime - $0 <= 0.25 }) != true {
                    try verifyUpgrade(nil)
                }
                try gate.withLock {
                    guard !stopped && hasImage else { throw Failure.videoUnavailable }
                    shared = true
                    try initial.upgrade()
                }
                return
            }
            // A shared JPEG can fail between the first packet and the USB
            // recheck. Do not silently attach an encoder to that dead input path.
            if gate.withLock({ lostSharedImage }) { throw Failure.videoUnavailable }
            if initial.supportsUpgrade { initial.stop() }
            guard !cancelled(), !gate.withLock({ stopped }) else { throw Failure.cancelled }
            try encoder.prepare()
            try verifyUpgrade(initial.shareInspection(with: encoder) ? nil : encoder)
        }
        try gate.withLock { video }.open(scale: scale, onPacket: onPacket, onReady: onReady, onError: { [weak self] error in
            guard let self else { return }
            let report = self.gate.withLock {
                self.lostEncoder = true
                return !self.stopped && (self.hasVideo || !self.hasImage)
            }
            if report { onError(error) }
        })
    }

    static func imageTimedOut(elapsed: TimeInterval, verifiedAfter: TimeInterval?) -> Bool {
        guard let verifiedAfter else { return elapsed >= 4 }
        // On a busy Mac the connector itself can take seconds to run. Allow
        // proportional headroom after a late forward, within the session watchdog.
        return elapsed >= min(6, verifiedAfter + max(2, verifiedAfter))
    }

    func confirmVideo() {
        let retire = gate.withLock {
            guard !stopped && !hasVideo else { return false }
            hasVideo = true
            if shared {
                DispatchQueue.global(qos: .userInitiated).async { [initial] in try? initial.retireImages() }
                return false
            }
            return images && held !== initial
        }
        if retire { retireImages() }
    }

    private func retireImages() {
        DispatchQueue.global(qos: .utility).async { [initial] in initial.stop() }
    }

    func touch(_ op: NativeMirrorDevice.TouchOp, x: Int, y: Int) throws {
        let retire = try gate.withLock {
            guard !stopped else { throw Failure.cancelled }
            let target = held ?? (images && !hasVideo ? initial : video)
            try target.touch(op, x: x, y: y)
            held = op == .up ? nil : target
            return images && !shared && hasVideo && target === initial && held == nil
        }
        if retire { retireImages() }
    }

    func requestKeyframe() throws { try gate.withLock { video }.requestKeyframe() }

    func navigate(_ key: NativeMirrorDevice.Key) throws -> Bool {
        guard gate.withLock({ !stopped && hasImage && (!hasVideo || shared) }) else { return false }
        return try initial.navigate(key)
    }

    func setOrientation(_ orientation: NativeMirrorDevice.Orientation) throws {
        let target = gate.withLock { images && !hasVideo ? initial : video }
        try target.setOrientation(orientation)
    }

    func stop() {
        gate.withLock { stopped = true; held = nil }
        // Each bridge owns a distinct process and exact forwarding rules.
        // Avoid adding two full shutdown budgets on an early close.
        let retired = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: retired) { [initial] in initial.stop() }
        encoder.stop()
        retired.wait()
    }
}
