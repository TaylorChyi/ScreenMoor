import Foundation
import Darwin

/// Frame pipes incrementally. A reader holds at most one unfinished packet.
/// A short command must not wait for an entire 64 KiB buffer to arrive.
enum BackendChannel {
    static func lines(_ stream: FileHandle, limit: Int, consume: (Data) throws -> Void) throws {
        var buffer = Data()
        var block = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(stream.fileDescriptor, &block, block.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else {
                guard count == 0, buffer.isEmpty else { throw BackendError("连接已中断") }
                return
            }
            var begin = 0
            while begin < count {
                let end = block[begin..<count].firstIndex(of: 10) ?? count
                guard end - begin <= limit - buffer.count else { throw BackendError("请求过大") }
                buffer.append(contentsOf: block[begin..<end])
                if end < count {
                    try autoreleasepool { try consume(buffer) }
                    buffer.removeAll(keepingCapacity: buffer.count < 256 * 1024)
                }
                begin = end + 1
            }
        }
    }

    static func packet(_ event: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: event, options: [.withoutEscapingSlashes])
        data.append(10)
        return data
    }

    static func reply(_ id: Int64, _ value: any Encodable) throws -> Data {
        var data = Data("{\"id\":\(id),\"value\":".utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        data.append(try encoder.encode(value))
        data.append(contentsOf: [125, 10])
        return data
    }
}

/// Single consumer, bounded by count and bytes. Let a slow desktop throttle producers.
/// If the parent has gone away the writer can stop even with a full pipe.
final class BackendWriter: @unchecked Sendable {
    private let stream: FileHandle
    private let queue = DispatchQueue(label: "screenmoor.pipe")
    private let gate = NSCondition()
    private var finished = false
    private var count = 0
    private var bytes = 0

    init(_ output: FileHandle) {
        stream = output
        let fd = output.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    @discardableResult
    func send(_ data: Data, progress: Bool = false) -> Bool {
        gate.lock()
        defer { gate.unlock() }
        while !finished && (count >= 64 || (count > 0 && bytes + data.count > 8 * 1024 * 1024)) {
            if progress { return false }
            if !gate.wait(until: Date().addingTimeInterval(10)) {
                finished = true
                gate.broadcast()
            }
        }
        guard !finished else { return false }
        count += 1
        bytes += data.count
        queue.async { [self] in
            let ok = write(data)
            gate.lock()
            if !ok { finished = true }
            count -= 1
            bytes -= data.count
            gate.broadcast()
            gate.unlock()
        }
        return true
    }

    private func write(_ data: Data) -> Bool {
        var descriptor = pollfd(fd: stream.fileDescriptor, events: Int16(POLLOUT), revents: 0)
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var cursor = 0
            var limit = DispatchTime.now() + 10
            while cursor < raw.count {
                let n = Darwin.write(descriptor.fd, base.advanced(by: cursor), raw.count - cursor)
                if n > 0 {
                    cursor += n
                    limit = .now() + 10
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && errno == EAGAIN {
                    guard DispatchTime.now() < limit else { return false }
                    gate.lock()
                    let cancelled = finished
                    gate.unlock()
                    if cancelled { return false }
                    _ = poll(&descriptor, 1, 100)
                } else { return false }
            }
            return true
        }
    }

    func stop() {
        gate.lock()
        finished = true
        gate.broadcast()
        gate.unlock()
        queue.sync {}
    }
}
