import Foundation

@main
struct NativeMirrorControlTest {
    static func main() throws {
        let log = Log()
        let control = NativeMirrorControl { command, timeout in
            log.append(command, timeout)
            return ""
        }
        try control.sendTouch("down", x: 20, y: 30)
        precondition(log.entries.isEmpty)
        try control.sendTouch("up", x: 20, y: 30)
        precondition(log.entries.map(\.0) == ["uinput -T -c 20 30"])

        try control.sendTouch("down", x: 20, y: 30)
        try control.sendTouch("move", x: 20, y: 60)
        try control.sendTouch("move", x: 20, y: 80)
        precondition(log.entries.count == 1, "A paused drag must remain pending")
        try control.sendTouch("up", x: 20, y: 80)
        precondition(log.entries.last?.0 == "uinput -T -m 20 30 20 80 -k 0 80")

        try control.sendTouch("down", x: 30, y: 30)
        try control.sendTouch("move", x: 90, y: 30)
        let beforeReturnedDrag = log.entries.count
        try control.sendTouch("up", x: 30, y: 30)
        precondition(log.entries.count == beforeReturnedDrag)

        try control.sendTouch("down", x: 10, y: 15)
        Thread.sleep(forTimeInterval: 0.47)
        try control.sendTouch("move", x: 70, y: 90)
        try control.sendTouch("up", x: 70, y: 90)
        precondition(log.entries.last?.0 == "uinput -T -g 10 15 70 90 500 1100")

        try control.sendTouch("down", x: 4, y: 5)
        Thread.sleep(forTimeInterval: 0.47)
        try control.sendTouch("up", x: 4, y: 5)
        precondition(log.entries.last?.0 == "uitest uiInput longClick 4 5")
        precondition(log.entries.allSatisfy { $0.1 == 5 })

        let beforeCancel = log.entries.count
        try control.sendTouch("down", x: 40, y: 50)
        try control.sendTouch("move", x: 40, y: 70)
        control.cancel()
        do { try control.sendTouch("up", x: 40, y: 70); preconditionFailure("Expected cancellation") }
        catch NativeMirrorControl.Failure.cancelled { }
        precondition(log.entries.count == beforeCancel)
        do { try control.sendTouch("down", x: 40, y: 50); preconditionFailure("Expected cancellation") }
        catch NativeMirrorControl.Failure.cancelled { }

        let fresh = NativeMirrorControl { command, timeout in
            log.append(command, timeout)
            return ""
        }
        do { try fresh.sendTouch("down", x: -1, y: 0); preconditionFailure("Expected invalid point") }
        catch NativeMirrorControl.Failure.invalidPoint { }
        try fresh.sendTouch("up", x: 2, y: 2)
        precondition(log.entries.count == beforeCancel)
        print("Native mirror HDC fallback touch checks passed")
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(String, TimeInterval)] = []
    var entries: [(String, TimeInterval)] {
        lock.lock(); defer { lock.unlock() }
        return values
    }
    func append(_ command: String, _ timeout: TimeInterval) {
        lock.lock(); values.append((command, timeout)); lock.unlock()
    }
}
