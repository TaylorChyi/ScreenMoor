import Foundation

/// The shell channel is text-only on some phones. Open the JPEG and unlink it
/// before encoding, so even a slow reader cannot keep a named image around.
final class NativeMirrorFallback: @unchecked Sendable {
    enum Failure: Error { case invalidImage, alreadyStarted }
    typealias Capture = @Sendable (String, Int) throws -> Data
    private static let maxBytes = 8 * 1024 * 1024
    private static let maxText = ((maxBytes + 2) / 3) * 4 + 2
    private let worker = DispatchQueue(label: "screenmoor.snapshot", qos: .userInitiated)
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private let capture: Capture
    private let command: String
    private var stopped = false
    private var started = false

    init(id: UUID = UUID(), capture: @escaping Capture) {
        self.capture = capture
        let dir = Self.directory(id)
        let file = "\(dir)/frame.jpeg"
        command = "umask 077; set -- $(df -k /data/local/tmp | tail -n 1); [ \"$4\" -ge 32768 ] || exit 1; "
            + "mkdir \(dir) || exit 1; trap 'rm -f \(file); rmdir \(dir)' EXIT; trap 'exit 1' HUP INT TERM; "
            + "timeout 3 snapshot_display -f \(file) >/dev/null 2>&1 && test -f \(file) && ! test -L \(file) || exit 1; "
            + "exec 3<\(file) || exit 1; rm -f \(file) && rmdir \(dir) || exit 1; trap - EXIT; base64 -w 0 <&3"
    }

    static func directory(_ id: UUID) -> String {
        "/data/local/tmp/screenmoor-frame-" + id.uuidString.lowercased()
    }

    static func decode(_ text: Data) throws -> Data {
        guard text.count <= maxText else { throw Failure.invalidImage }
        var end = text.endIndex
        while end > text.startIndex, text[end - 1] == 10 || text[end - 1] == 13 { end -= 1 }
        guard let image = Data(base64Encoded: text[..<end]),
              image.count <= maxBytes, image.starts(with: [0xff, 0xd8, 0xff]),
              image.suffix(2).elementsEqual([0xff, 0xd9]) else { throw Failure.invalidImage }
        return image
    }

    func start(singleFrame: Bool = false, onPacket: @escaping @Sendable (Data) -> Void,
               onHeartbeat: @escaping @Sendable () -> Void = {},
               onError: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            guard !started, !stopped else { throw Failure.alreadyStarted }
            started = true
        }
        worker.async { [self] in
            var last: Data?
            var repeats = 0
            while !lock.withLock({ stopped }) {
                let start = DispatchTime.now()
                do {
                    let frame = try autoreleasepool { try Self.decode(capture(command, Self.maxText)) }
                    guard !lock.withLock({ stopped }) else { return }
                    if last == frame {
                        repeats = min(3, repeats + 1)
                        onHeartbeat()
                    } else {
                        last = frame
                        repeats = 0
                        onPacket(frame)
                    }
                } catch {
                    if !lock.withLock({ stopped }) { onError() }
                    return
                }
                if singleFrame { return }
                // One request at a time. Back off on a static desktop.
                _ = wake.wait(timeout: start + .milliseconds(repeats >= 3 ? 1500 : 250))
            }
        }
    }

    func stop() {
        lock.withLock { stopped = true }
        wake.signal()
        worker.sync {}
    }
}
