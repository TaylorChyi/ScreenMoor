import AppKit

@main
struct NativeMirrorGesturesTest {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let gesture = NativeMirrorGestures()
        var events: [(String, Int, Int)] = []
        gesture.onTouch = { events.append(($0, $1, $2)) }
        gesture.handle(.touch("down", 0.5, 0.5), width: 1000, height: 2000)
        gesture.handle(.touch("move", 0.5, 0.5), width: 1000, height: 2000)
        precondition(events.count == 1, "A stationary mouse must not spend the first drag sample")
        gesture.handle(.touch("move", 0.5, 0.502), width: 1000, height: 2000)
        precondition(events.map { $0.0 } == ["down", "move"] && events.last?.2 == 1003)
        for i in 2..<100 { gesture.handle(.touch("move", 0.5, 0.5 + Double(i) / 500), width: 1000, height: 2000) }
        gesture.handle(.touch("up", 0.5, 0.7), width: 1000, height: 2000)
        precondition(events.first?.0 == "down" && events.last?.0 == "up")
        precondition(events.filter { $0.0 == "move" }.map { $0.2 } == [1003, 1395, 1399])
        precondition(events.last?.2 == 1399)

        events.removeAll()
        gesture.handle(.touch("down", 0.75, 0.5), width: 1000, height: 2000)
        RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        gesture.handle(.touch("move", 0.65, 0.5), width: 1000, height: 2000)
        precondition(events.map { $0.0 } == ["down", "move"], "A paced mouse move must not wait a second frame")
        gesture.cancel()
        precondition(events.last?.0 == "up")

        events.removeAll()
        gesture.handle(.scroll("start", 0.5, 0.5, 0, false), width: 1000, height: 2000)
        gesture.handle(.scroll("move", 0.5, 0.5, 0.1, false), width: 1000, height: 2000)
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        precondition(events.first?.0 == "down")
        precondition(events.last?.0 == "move")
        precondition(events.last!.2 > events.first!.2)
        let firstMove = events.last!.2
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        precondition(events.last?.0 == "move", "A pause within the gesture must keep the finger down")
        gesture.handle(.scroll("move", 0.5, 0.5, 0.05, false), width: 1000, height: 2000)
        gesture.handle(.scroll("move", 0.5, 0.5, 0.03, false), width: 1000, height: 2000)
        gesture.handle(.scroll("move", 0.5, 0.5, 0.02, false), width: 1000, height: 2000)
        gesture.handle(.scroll("end", 0, 0, 0, false), width: 1000, height: 2000)
        precondition(events.last?.0 == "up")
        precondition(events[events.count - 2].0 == "move")
        precondition(events.last!.2 - firstMove == 200, "All movement before end must be delivered")
        let endedCount = events.count
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        precondition(events.count == endedCount, "End must not leave inertia events")

        let lostEnd = NativeMirrorGestures(stalledScrollTimeout: 0.12)
        var lostEvents: [String] = []
        lostEnd.onTouch = { phase, _, _ in lostEvents.append(phase) }
        lostEnd.handle(.scroll("start", 0.5, 0.5, 0, false), width: 1000, height: 2000)
        lostEnd.handle(.scroll("move", 0.5, 0.5, 0.1, false), width: 1000, height: 2000)
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        precondition(lostEvents.last == "up", "Missing end must release the device")

        lostEvents.removeAll()
        lostEnd.handle(.scroll("start", 0.5, 0.5, 0, false), width: 1000, height: 2000)
        lostEnd.handle(.scroll("move", 0.5, 0.5, -0.05, true, contact: true), width: 1000, height: 2000)
        precondition(lostEvents == ["down", "move"], "The first movement should not wait for a timer")
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        precondition(lostEvents.last == "move", "Stationary fingers must override the fallback timer")
        lostEnd.handle(.scroll("move", 0.5, 0.5, -0.01, true, contact: true), width: 1000, height: 2000)
        lostEnd.handle(.scroll("cancel", 0, 0, 0, true), width: 1000, height: 2000)
        precondition(lostEvents == ["down", "move", "up"], "Cancellation must drop unsent motion")

        // AppKit may report the scrolling pair just after the first delta.
        lostEvents.removeAll()
        let surface = MirrorSurface(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        let image = CGContext(data: nil, width: 10, height: 20, bitsPerComponent: 8, bytesPerRow: 40,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        surface.present(image)
        surface.onInput = { lostEnd.handle($0, width: 1000, height: 2000) }
        let a = NSObject(), b = NSObject()
        surface.processScroll(phase: .began, momentumPhase: [], precise: true,
                              deltaX: 0, deltaY: 16, x: 0.5, y: 0.5)
        surface.updateFingers([(a, false), (b, false)])
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        precondition(lostEvents == ["down", "move"])
        surface.updateFingers([(a, true)])
        precondition(lostEvents == ["down", "move", "up"])

        events.removeAll()
        gesture.handle(.wheel(0.5, 0.5, 1), width: 1000, height: 2000)
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        precondition(events.count >= 2)
        precondition(events.first?.0 == "down" && events[1].0 == "move")
        precondition(events[1].2 < events[0].2)
        gesture.cancel()
        precondition(events.last?.0 == "up")
        let count = events.count
        RunLoop.current.run(until: Date().addingTimeInterval(0.16))
        precondition(events.count == count)

        events.removeAll()
        gesture.handle(.touch("down", -5, 5), width: 1000, height: 2000)
        precondition(events.first?.1 == 0 && events.first?.2 == 1999)
        gesture.cancel()
        print("Native mirror touch, scroll, wheel, bounds and cancellation passed")
    }
}
