import Foundation

/// A bounded HDC fallback when the device cannot stream separate touch moves.
/// One complete gesture is submitted only after its matching lift. The injected
/// shell closure must perform the owning device's cancellation/generation check.
final class NativeMirrorControl: @unchecked Sendable {
    enum Failure: Error { case invalidPoint, cancelled }

    private struct Contact {
        let start: (x: Int, y: Int)
        var movedAt: TimeInterval?
        let began: TimeInterval
    }

    private let shell: @Sendable (String, TimeInterval) throws -> String
    private let lock = NSLock()
    private var contact: Contact?
    private var cancelled = false
    private static let maxCoordinate = 100_000

    init(shell: @escaping @Sendable (String, TimeInterval) throws -> String) {
        self.shell = shell
    }

    func sendTouch(_ phase: String, x: Int, y: Int) throws {
        guard (0...Self.maxCoordinate).contains(x), (0...Self.maxCoordinate).contains(y) else {
            throw Failure.invalidPoint
        }
        lock.lock()
        if cancelled { lock.unlock(); throw Failure.cancelled }
        let now = ProcessInfo.processInfo.systemUptime
        var command: String?
        switch phase {
        case "down":
            contact = Contact(start: (x, y), movedAt: nil, began: now)
        case "move":
            if let active = contact, active.movedAt == nil {
                let dx = x - active.start.x, dy = y - active.start.y
                if dx * dx + dy * dy >= 16 { contact?.movedAt = now }
            }
        case "up":
            if let active = contact {
                contact = nil
                let dx = x - active.start.x, dy = y - active.start.y
                let distance = dx * dx + dy * dy
                if active.movedAt != nil && distance < 16 {
                    // A drag that returns to its origin is a cancelled gesture.
                    // Replaying its farthest point would move the phone unexpectedly.
                    command = nil
                } else if distance >= 16 {
                    // uinput's documented -m is a complete move ending in a lift.
                    // It cannot be used for individual live move events.
                    if (active.movedAt ?? now) - active.began >= 0.45 {
                        // -g holds before moving; documented total minus press >= 500 ms.
                        command = "uinput -T -g \(active.start.x) \(active.start.y) \(x) \(y) 500 1100"
                    } else {
                        command = "uinput -T -m \(active.start.x) \(active.start.y) \(x) \(y) -k 0 80"
                    }
                } else if now - active.began >= 0.45 {
                    command = "uitest uiInput longClick \(active.start.x) \(active.start.y)"
                } else {
                    command = "uinput -T -c \(active.start.x) \(active.start.y)"
                }
            }
        default: break
        }
        lock.unlock()
        if let command {
            lock.lock()
            let stopped = cancelled
            lock.unlock()
            guard !stopped else { throw Failure.cancelled }
            _ = try shell(command, 5)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        contact = nil
        lock.unlock()
    }
}
