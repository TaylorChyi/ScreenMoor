import Darwin
import Foundation

/// One SDK subprocess per mirror session. Its input is line-delimited JSON;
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
    private var process: Process?
    private var input: Pipe?
    private var preparedOutput: Pipe?
    private var stopping = false
    private var contact: (x: Int, y: Int)?

    init(serial: String, hdc: URL, launcher: URL, cancelled: @escaping @Sendable () -> Bool) {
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
        do { try child.run() } catch { lock.unlock(); throw Failure.videoUnavailable }
        let writeFD = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let flags = fcntl(writeFD, F_GETFL)
        _ = fcntl(writeFD, F_SETFL, flags | O_NONBLOCK)
        process = child
        input = stdin
        preparedOutput = stdout
        contact = nil
        lock.unlock()
    }

    typealias Preview = @Sendable (Data) -> Void

    func open(scale: Int, onPreview: Preview? = nil, onPacket: @escaping @Sendable (Data) -> Void,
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
            var command: [String: Any] = ["op": "open", "serial": serial, "hdc": hdc.path, "scale": scale]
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
            self?.receive(child, from: stdout.fileHandleForReading,
                          onPreview: onPreview, onPacket: onPacket, onReady: onReady, onError: onError)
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
        lock.lock()
        if process === child { process = nil; input = nil }
        stopping = false
        lock.broadcast()
        lock.unlock()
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

    private func receive(_ child: Process, from reader: FileHandle, onPreview: Preview?,
                         onPacket: @escaping @Sendable (Data) -> Void,
                         onReady: @escaping @Sendable () -> Void,
                         onError: @escaping @Sendable (Failure) -> Void) {
        var failure: Failure?
        var waitingForVideo = true
        var previews = 0
        loop: while isActive(child) {
            guard let header = readExactly(reader, child: child, count: 5,
                                           timeout: waitingForVideo ? 40 : 24) else {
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
            case 1 where length > 0:
                waitingForVideo = false
                onPacket(payload)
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
        // The bridge grants stopCaptureScreen up to two seconds to release
        // the phone. Give it time to finish before escalating to termination.
        let grace = DispatchTime.now().uptimeNanoseconds + 2_250_000_000
        while child.isRunning && DispatchTime.now().uptimeNanoseconds < grace { usleep(10_000) }
        if child.isRunning { child.terminate() }
        // If the SDK was blocking inside open, only SIGTERM could start
        // its shutdown hook. Give that hook the same two-second stop budget.
        let forced = DispatchTime.now().uptimeNanoseconds + 2_250_000_000
        while child.isRunning && DispatchTime.now().uptimeNanoseconds < forced { usleep(10_000) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
    }
}
