import Darwin
import Foundation

/// A user-owned Unix socket for the six local window actions. The wire format
/// retains the one-byte request and UTF-8 response used by earlier releases.
final class BackendSocket: @unchecked Sendable {
    static let actions = ["status", "show", "start", "stop", "sync", "activity"]

    private let directory: URL
    private let guardLock = NSLock()
    private let peers = DispatchSemaphore(value: 8)
    private var listener: Int32 = -1
    private var lease: Int32 = -1
    private var bound = false
    private var handler: (@Sendable (String) -> String)?

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".puralink/ipc", isDirectory: true)) {
        self.directory = directory
    }

    func start(handler: @escaping @Sendable (String) -> String) throws {
        guardLock.lock()
        defer { guardLock.unlock() }
        guard listener < 0 else { throw POSIXError(.EALREADY) }
        try Self.secureDirectory(directory)
        let lockPath = directory.appendingPathComponent("window.lock").path
        let lockFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw Self.lastError() }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lockFD)
            throw POSIXError(.EWOULDBLOCK)
        }
        let socketPath = directory.appendingPathComponent("window.sock").path
        do {
            try Self.removeOwnedStaleSocket(socketPath)
            let address = try Self.address(socketPath)
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Self.lastError() }
            do {
                guard withUnsafePointer(to: address, { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }) == 0 else { throw Self.lastError() }
                guard Darwin.chmod(socketPath, 0o600) == 0 else { throw Self.lastError() }
                guard Darwin.listen(fd, 8) == 0 else { throw Self.lastError() }
                listener = fd
                lease = lockFD
                bound = true
                self.handler = handler
                Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
            } catch {
                Darwin.close(fd)
                _ = Darwin.unlink(socketPath)
                throw error
            }
        } catch {
            _ = flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
            throw error
        }
    }

    func stop() {
        guardLock.lock()
        let fd = listener
        let lockFD = lease
        let shouldUnlink = bound
        listener = -1
        lease = -1
        bound = false
        handler = nil
        guardLock.unlock()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if shouldUnlink { _ = Darwin.unlink(directory.appendingPathComponent("window.sock").path) }
        if lockFD >= 0 {
            _ = flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
        }
    }

    deinit { stop() }

    static func request(_ action: String,
                        directory: URL = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".puralink/ipc", isDirectory: true)) throws -> String {
        guard let index = actions.firstIndex(of: action) else { throw POSIXError(.EINVAL) }
        let socketPath = directory.appendingPathComponent("window.sock").path
        var info = stat()
        if Darwin.lstat(socketPath, &info) != 0 {
            if errno == ENOENT { return "closed" }
            throw lastError()
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), info.st_uid == getuid() else {
            throw POSIXError(.EACCES)
        }
        let address = try self.address(socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw lastError() }
        defer { Darwin.close(fd) }
        try setTimeout(fd)
        let result = withUnsafePointer(to: address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            if errno == ECONNREFUSED || errno == ENOENT { return "closed" }
            throw lastError()
        }
        var op = UInt8(index)
        guard Darwin.write(fd, &op, 1) == 1 else { throw lastError() }
        _ = Darwin.shutdown(fd, SHUT_WR)
        var bytes = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 256)
        while bytes.count <= 2048 {
            let amount = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if amount == 0 { break }
            if amount < 0 {
                if errno == EINTR { continue }
                throw lastError()
            }
            bytes.append(contentsOf: chunk.prefix(amount))
        }
        guard !bytes.isEmpty, bytes.count <= 2048, let text = String(bytes: bytes, encoding: .utf8) else {
            throw POSIXError(.EBADMSG)
        }
        return text
    }

    private func acceptLoop(_ fd: Int32) {
        while guardLock.withLock({ listener == fd }) {
            let peer = Darwin.accept(fd, nil, nil)
            if peer < 0 {
                if errno == EINTR { continue }
                break
            }
            peers.wait()
            // Keep the socket and its permit alive until the peer has closed.
            // During shutdown this worker can be the last owner of the socket.
            DispatchQueue.global(qos: .utility).async { [self] in
                defer { peers.signal() }
                respond(peer)
            }
        }
    }

    private func respond(_ peer: Int32) {
        defer { Darwin.close(peer) }
        var user = uid_t()
        var group = gid_t()
        guard getpeereid(peer, &user, &group) == 0, user == getuid() else { return }
        do { try Self.setTimeout(peer) } catch { return }
        var op = UInt8(0)
        guard Darwin.read(peer, &op, 1) == 1, Int(op) < Self.actions.count else { return }
        guardLock.lock()
        let current = handler
        guardLock.unlock()
        let output = current?(Self.actions[Int(op)]) ?? "closing"
        let payload = Data((output.utf8.count <= 2048 ? output : "response_too_large").utf8)
        payload.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.write(peer, base.advanced(by: offset), bytes.count - offset)
                if sent <= 0 { break }
                offset += sent
            }
        }
    }

    private static func secureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid() else {
            throw POSIXError(.EACCES)
        }
        guard Darwin.chmod(url.path, 0o700) == 0 else { throw lastError() }
    }

    private static func removeOwnedStaleSocket(_ path: String) throws {
        var info = stat()
        if Darwin.lstat(path, &info) != 0 {
            if errno == ENOENT { return }
            throw lastError()
        }
        guard info.st_uid == getuid(), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else {
            throw POSIXError(.EACCES)
        }
        guard Darwin.unlink(path) == 0 else { throw lastError() }
    }

    private static func address(_ path: String) throws -> sockaddr_un {
        var value = sockaddr_un()
        let bytes = Array(path.utf8)
        let length = MemoryLayout.size(ofValue: value.sun_path)
        guard bytes.count < length else { throw POSIXError(.ENAMETOOLONG) }
        value.sun_family = sa_family_t(AF_UNIX)
        value.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &value.sun_path) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: length) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
                destination[bytes.count] = 0
            }
        }
        return value
    }

    private static func setTimeout(_ fd: Int32) throws {
        var timeout = timeval(tv_sec: 6, tv_usec: 0)
        guard withUnsafePointer(to: &timeout, { pointer in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }) == 0 else { throw lastError() }
        guard withUnsafePointer(to: &timeout, { pointer in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }) == 0 else { throw lastError() }
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
