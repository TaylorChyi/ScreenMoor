import AppKit

@main
struct NativeMirrorInputTest {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let surface = MirrorSurface(frame: CGRect(x: 0, y: 0, width: 240, height: 240))
        var events: [MirrorInput] = []
        surface.onInput = { events.append($0) }
        let pixels = [UInt8](repeating: 130, count: 100 * 200 * 4)
        let image = pixels.withUnsafeBytes { bytes -> CGImage in
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(width: 100, height: 200, bitsPerComponent: 8,
                           bitsPerPixel: 32, bytesPerRow: 400,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)!
        }
        surface.present(image)
        precondition(surface.normalized(CGPoint(x: 120, y: 120))!.x == 0.5)
        precondition(surface.normalized(CGPoint(x: 120, y: 120))!.y == 0.5)
        precondition(surface.normalized(CGPoint(x: 0, y: 120)) == nil)
        precondition(surface.normalized(CGPoint(x: 0, y: 120), clamped: true)!.x == 0)

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, button: Int = 0) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                               timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                               clickCount: 1, pressure: 1)!
        }
        let first = mouse(.leftMouseDown, 120, 120)
        precondition(surface.acceptsFirstMouse(for: first), "the initial press must reach live video")
        precondition(!surface.acceptsFirstMouse(for: mouse(.leftMouseDown, 20, 120)), "ignore letterboxing")
        precondition(!surface.acceptsFirstMouse(for: mouse(.rightMouseDown, 120, 120)))
        surface.blocked = true
        precondition(!surface.acceptsFirstMouse(for: first))
        surface.blocked = false
        surface.discardFrame()
        precondition(!surface.acceptsFirstMouse(for: first), "discarded frames must not be interactive")
        surface.present(image)
        surface.mouseDown(with: mouse(.leftMouseDown, 120, 120))
        surface.mouseDragged(with: mouse(.leftMouseDragged, 140, 140))
        surface.mouseUp(with: mouse(.leftMouseUp, 140, 140))
        precondition(events == [.touch("down", 0.5, 0.5),
                                .touch("move", 2.0 / 3.0, 5.0 / 12.0),
                                .touch("up", 2.0 / 3.0, 5.0 / 12.0)])
        surface.rightMouseDown(with: mouse(.rightMouseDown, 120, 120, button: 1))
        precondition(events.last == .key("back"))
        events.removeAll()

        surface.processScroll(phase: .began, momentumPhase: [], precise: true,
                              deltaX: 0, deltaY: 20, x: 0.5, y: 0.5)
        precondition(events.first == .scroll("start", 0.5, 0.5, 0, false))
        if case let .scroll(phase, _, _, amount, horizontal, _) = events.last {
            precondition(phase == "move" && amount > 0 && !horizontal)
        } else { preconditionFailure("Expected natural-direction scroll") }
        surface.processScroll(phase: .changed, momentumPhase: [], precise: true,
                              deltaX: 0, deltaY: 10, x: 0.5, y: 0.5)
        surface.processScroll(phase: .ended, momentumPhase: [], precise: true,
                              deltaX: 0, deltaY: 0, x: 0.5, y: 0.5)
        precondition(events.last == .scroll("end", 0, 0, 0, false))
        let stoppedCount = events.count
        surface.processScroll(phase: [], momentumPhase: .began, precise: true,
                              deltaX: 0, deltaY: 100, x: 0.5, y: 0.5)
        precondition(events.count == stoppedCount, "Momentum must not create new touches")
        surface.processScroll(phase: .began, momentumPhase: [], precise: true,
                              deltaX: 0, deltaY: 20, x: 0.5, y: 0.5)
        surface.cancelInput()
        precondition(events.last == .scroll("cancel", 0, 0, 0, false), "Window exit must cancel the gesture")
        events.removeAll()

        precondition(surface.allowedTouchTypes.contains(.indirect) && surface.wantsRestingTouches)
        let a = NSObject(), b = NSObject(), thumb = NSObject()
        func scroll(_ phase: NSEvent.Phase, _ dx: CGFloat = 0, _ dy: CGFloat = 0,
                    momentum: NSEvent.Phase = [], x: Double = 0.5) {
            surface.processScroll(phase: phase, momentumPhase: momentum, precise: true,
                                  deltaX: dx, deltaY: dy, x: x, y: 0.5)
        }
        surface.updateFingers([(thumb, true), (a, false), (b, false)])
        scroll(.mayBegin)
        precondition(events.isEmpty)
        scroll([], 0, 24)
        surface.updateFingers([(thumb, true), (a, true), (b, true)])
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        precondition(events == [.scroll("start", 0.5, 0.5, 0, false), .scroll("move", 0.5, 0.5, 0.1, false, contact: true)])
        // One scrolling finger leaves, even though the other finger and thumb remain.
        surface.updateFingers([(thumb, true), (b, true)])
        precondition(events.last == .scroll("end", 0, 0, 0, false))
        scroll(.changed, 0, -24)
        scroll(.ended)
        scroll([], 0, 42, momentum: .began)
        surface.updateFingers([])
        precondition(events.count == 3)

        events.removeAll()
        scroll(.began, -12, 1)
        scroll([], 0, 48, momentum: .ended)
        scroll(.stationary)
        RunLoop.current.run(until: Date().addingTimeInterval(0.16))
        precondition(events.last == .scroll("move", 0.5, 0.5, -0.1, true))
        scroll(.ended, x: .nan)
        precondition(events.last == .scroll("end", 0, 0, 0, true))
        scroll(.began, 0, 24)
        scroll(.cancelled, x: .nan)
        precondition(events.last == .scroll("cancel", 0, 0, 0, false))
        scroll(.began, 0, 24)
        scroll([], 0, 24, momentum: .began, x: .nan)
        precondition(events.last == .scroll("end", 0, 0, 0, false))
        events.removeAll()
        scroll([], 12, 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        precondition(events.last == .scroll("end", 0, 0, 0, true))
        scroll([], 0, 24)
        precondition(events.last == .scroll("move", 0.5, 0.5, 0.1, false))
        surface.blocked = true
        surface.blocked = false
        precondition(events.last == .scroll("cancel", 0, 0, 0, false))
        surface.processScroll(phase: [], momentumPhase: [], precise: false, deltaX: 0, deltaY: -3, x: 0.5, y: 0.5)
        precondition(events.last == .wheel(0.5, 0.5, -1))
        events.removeAll()

        surface.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(surface.hasMarkedText())
        precondition(surface.markedRange().length == 1)
        surface.insertText("屏幕", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(!surface.hasMarkedText())
        precondition(events == [.text("屏幕")])
        surface.blocked = true
        surface.insertText("private", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(events == [.text("屏幕")])
        surface.resetZoom()
        print("Native mirror input geometry, IME commit and privacy guard passed")
    }
}
