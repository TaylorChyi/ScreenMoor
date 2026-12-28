import CryptoKit
import Darwin
import Foundation

/// An exclusive, short-lived reverse USB connection. The listener never accepts
/// LAN traffic. Each capture attempt has a fresh rendezvous and a separate nonce.
final class NativeMirrorTransport: @unchecked Sendable {
    typealias Failure = NativeMirrorDevice.Failure
    typealias HDC = @Sendable ([String], TimeInterval) throws -> String
    private let serial: String
    private let extensionURL: URL
    private let run: HDC
    private let cancelled: @Sendable () -> Bool
    private let lock = NSLock()
    private var closed = false
    private var channel: Int32 = -1
    private var point: (Int, Int)?
    private var lease: MirrorCaptureLease?
    private let reader = DispatchQueue(label: "screenmoor.capture.frames", qos: .userInitiated)

    init(serial: String, extensionURL: URL, run: @escaping HDC, cancelled: @escaping @Sendable () -> Bool) {
        self.serial = serial
        self.extensionURL = extensionURL
        self.run = run
        self.cancelled = cancelled
    }

    // Only the session's serial capture queue may open or close a lease.
    func open(scale: Int) throws {
        guard !cancelled(), FileManager.default.isReadableFile(atPath: extensionURL.path) else {
            throw Failure.videoUnavailable
        }
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw Failure.videoUnavailable }
        defer { Darwin.close(listener) }
        try Self.configure(listener)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, length) == 0 && listen(listener, 3) == 0 &&
                    getsockname(listener, $0, &length) == 0
            }
        }
        guard listening else { throw Failure.videoUnavailable }
        let port = Int(UInt16(bigEndian: address.sin_port))
        let resource = try MirrorCaptureLease.acquire(serial: serial, localPort: port, run: run)
        lease = resource
        do {
            try ensureActive()
            let result = try run(["file", "send", extensionURL.path, resource.remotePath], 5)
            guard result.lowercased().contains("finish"), !result.lowercased().contains("fail") else {
                throw Failure.commandFailed
            }
            try ensureActive()
            try resource.forward(using: run)
            try ensureActive()
            let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            let ratio = max(100, min(999, 1000 / max(1, scale)))
            let command = "uitest start-daemon singleness --extension-name \(resource.name) \(resource.phone) \(token) \(ratio)"
            _ = try run(["shell", command], 3)
            let socket = try authenticate(listener, token: Data(token.utf8))
            lock.withLock { channel = socket }
            // The library is mapped now. Remove its directory entry before allowing capture.
            resource.removeExtension(using: run)
            try ensureActive()
            try send([0x11])
            let header = try receive(socket, size: 5, timeout: 3)
            guard header == Data([2, 0, 0, 0, 0]) else { throw Failure.invalidResponse }
        } catch {
            stop()
            throw error
        }
    }

    private func ensureActive() throws {
        guard !cancelled(), !lock.withLock({ closed }) else { throw Failure.cancelled }
    }

    private static func configure(_ fd: Int32) throws {
        var yes: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0
        else { throw Failure.videoUnavailable }
    }

    private func authenticate(_ listener: Int32, token: Data) throws -> Int32 {
        let deadline = ProcessInfo.processInfo.systemUptime + 2.0
        while ProcessInfo.processInfo.systemUptime < deadline {
            try ensureActive()
            var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            if poll(&poller, 1, 50) < 1 { continue }
            let fd = accept(listener, nil, nil)
            if fd < 0 { continue }
            do {
                try Self.configure(fd)
                if try receive(fd, size: token.count, timeout: 0.65) == token { return fd }
            } catch { }
            Darwin.close(fd)
        }
        throw Failure.timedOut
    }

    private func receive(_ fd: Int32, size: Int, timeout: TimeInterval) throws -> Data {
        guard size > 0, size <= 8 * 1024 * 1024 else { throw Failure.resourceLimit }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var bytes = Data(count: size)
        try bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < size {
                try ensureActive()
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timedOut }
                let n = recv(fd, buffer.baseAddress!.advanced(by: offset), size - offset, 0)
                if n > 0 { offset += n; continue }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == EAGAIN {
                    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    _ = poll(&poller, 1, 100)
                    continue
                }
                throw Failure.videoUnavailable
            }
        }
        return bytes
    }

    func start(onPacket: @escaping @Sendable (Data) -> Void, onHeartbeat: @escaping @Sendable () -> Void,
               onError: @escaping @Sendable (Failure) -> Void) {
        reader.async { [self] in
            let fd = lock.withLock { channel }
            do {
                var pingAt: TimeInterval = 0
                let initialDeadline = ProcessInfo.processInfo.systemUptime + 6
                var awaitingFrame = true
                while true {
                    let now = ProcessInfo.processInfo.systemUptime
                    // A working command channel does not guarantee the capture
                    // callback is supported. Fall back if only heartbeats arrive.
                    if awaitingFrame && now >= initialDeadline { throw Failure.timedOut }
                    if now >= pingAt { try send([7]); pingAt = now + 1.5 }
                    let h = try receive(fd, size: 5, timeout: awaitingFrame ? min(5, initialDeadline - now) : 5)
                    let length = h.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
                    switch (h[0], length) {
                    case (1, 1...8_388_608):
                        let packet = try receive(fd, size: length, timeout: 3)
                        guard packet.starts(with: [0xff, 0xd8]) else { throw Failure.invalidResponse }
                        try ensureActive()
                        awaitingFrame = false
                        onPacket(packet)
                    case (4, 0): onHeartbeat()
                    case (5, 0): onError(.orientationUnavailable)
                    default: throw Failure.invalidResponse
                    }
                }
            } catch {
                if !cancelled(), !lock.withLock({ closed }) {
                    onError(error as? Failure ?? .videoUnavailable)
                }
            }
        }
    }

    private func writeLocked(_ data: [UInt8]) throws {
        guard channel >= 0 && !closed else { throw Failure.cancelled }
        let sent = data.withUnsafeBytes { Darwin.send(channel, $0.baseAddress, data.count, 0) }
        guard sent == data.count else {
            // The byte stream cannot be resynchronised after a partial command.
            shutdown(channel, SHUT_RDWR)
            throw Failure.videoUnavailable
        }
    }

    func send(_ data: [UInt8]) throws {
        try ensureActive()
        try lock.withLock { try writeLocked(data) }
    }

    private func contact(_ op: UInt8, _ x: Int, _ y: Int) throws {
        let bytes = [op] + [x, y].flatMap { value in
            withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
        }
        try writeLocked(bytes)
        point = op == 3 ? nil : (x, y)
    }

    func touch(_ op: NativeMirrorDevice.TouchOp, x: Int, y: Int) throws {
        try ensureActive()
        try lock.withLock {
            if op != .down && point == nil { return }
            if let last = point {
                if op == .down { try contact(3, last.0, last.1) }
                if op == .up && last != (x, y) { try contact(2, x, y) }
            }
            try contact(op == .down ? 1 : op == .move ? 2 : 3, x, y)
        }
    }

    func stop() {
        let fd = lock.withLock { () -> Int32 in
            if closed { return -1 }
            if let point { try? contact(3, point.0, point.1) }
            try? writeLocked([8])
            closed = true
            if channel >= 0 { shutdown(channel, SHUT_RDWR) }
            return channel
        }
        if fd >= 0 {
            reader.sync { }
            Darwin.close(fd)
        }
        lease?.release(using: run)
        lease = nil
    }
}

// Keep only the generated resource names, never the device ID, session secret or frames.
// An advisory lock distinguishes an interrupted launch from a second active client.
final class MirrorCaptureLease {
    let id: UUID
    let phone: Int
    let pair: [String]
    let name: String
    let file: URL
    let descriptor: Int32
    var remotePath: String { "/data/local/tmp/" + name }
    private enum Forwarding { case none, pending, linked }
    private var forwarding: Forwarding
    private let serial: String
    private var removed = false

    private init?(_ file: URL, serial: String, create: Bool) {
        let pieces = file.lastPathComponent.split(separator: ".").map(String.init)
        guard pieces.count == 3, let id = UUID(uuidString: pieces[0]),
              let remote = Int(pieces[1]), let local = Int(pieces[2]),
              (remote == 0 && local == 0) || ((47000...60999).contains(remote) && (1024...65535).contains(local)) else { return nil }
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (create ? O_CREAT | O_EXCL : 0)
        let fd = open(file.path, flags, 0o600)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            return nil
        }
        self.id = id
        self.file = file
        self.serial = serial
        forwarding = create || remote == 0 ? .none : .pending
        descriptor = fd
        phone = remote
        pair = ["tcp:\(remote)", "tcp:\(local)"]
        name = "screenmoor-" + id.uuidString.lowercased().replacingOccurrences(of: "-", with: "") + ".so"
    }

    deinit { Darwin.close(descriptor) }

    static func acquire(serial: String, localPort: Int, run: NativeMirrorTransport.HDC) throws -> MirrorCaptureLease {
        let fm = FileManager.default
        let key = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
        #if MIRROR_TEST
        let cache = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("isolated-transport-tests")
        #else
        let cache = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        #endif
        let base = cache.appendingPathComponent("com.taylorchyi.puralink/capture/" + key, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let list = try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        for item in list.prefix(4) {
            guard let old = MirrorCaptureLease(item, serial: serial, create: false) else { continue }
            old.release(using: run)
        }
        guard try fm.contentsOfDirectory(atPath: base.path).count < 16 else { throw NativeMirrorDevice.Failure.resourceLimit }
        let port = localPort == 0 ? 0 : Int.random(in: 47000...60999)
        let file = base.appendingPathComponent("\(UUID().uuidString).\(port).\(localPort)")
        guard let lease = MirrorCaptureLease(file, serial: serial, create: true) else { throw NativeMirrorDevice.Failure.commandFailed }
        return lease
    }

    func forward(using run: NativeMirrorTransport.HDC) throws {
        // The server can install a rule even if the client never sees its reply.
        forwarding = .pending
        let reply = try run(["rport"] + pair, 3)
        guard reply.contains("Forwardport result:OK") else { throw NativeMirrorDevice.Failure.commandFailed }
        forwarding = .linked
    }

    func removeExtension(using run: NativeMirrorTransport.HDC) {
        if !removed {
            removed = (try? run(["shell", "rm -f \(remotePath) && echo removed"], 1.5))?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "removed"
        }
    }

    func release(using run: NativeMirrorTransport.HDC) {
        if phone == 0 {
            // After an interrupted snapshot remove only the file in this
            // session’s private directory. Never follow a replacement symlink.
            let dir = NativeMirrorFallback.directory(id)
            let cleanup = "test ! -L \(dir) && (test ! -e \(dir) || (rm -f \(dir)/frame.jpeg && rmdir \(dir))) && echo removed"
            removed = (try? run(["shell", cleanup], 1.5))?.trimmingCharacters(in: .whitespacesAndNewlines) == "removed"
        } else {
            removeExtension(using: run)
        }
        if forwarding == .pending {
            guard let rules = try? run(["fport", "ls"], 1), !rules.contains("[Fail]") else { return }
            let found = rules.split(separator: "\n").contains {
                $0.split(whereSeparator: \.isWhitespace).map(String.init) == [serial] + pair + ["[Reverse]"]
            }
            forwarding = found ? .linked : .none
        }
        if forwarding == .linked, let response = try? run(["fport", "rm"] + pair, 1.5) {
            if response.contains("Remove forward ruler success") || response.contains("ruler is not exist") { forwarding = .none }
        }
        if forwarding == .none && removed { try? FileManager.default.removeItem(at: file) }
    }
}
