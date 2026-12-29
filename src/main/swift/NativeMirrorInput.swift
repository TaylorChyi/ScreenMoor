import AppKit
import QuartzCore

/// Events use screen coordinates in the current decoded frame, with the origin at its top left.
enum MirrorInput: Sendable, Equatable {
    case touch(String, Double, Double)
    case key(String)
    case text(String)
    case paste(String)
    case wheel(Double, Double, Double)
    case scroll(String, Double, Double, Double, Bool, contact: Bool = false)
}

@MainActor
final class MirrorSurface: NSView, @preconcurrency NSTextInputClient {
    var onInput: ((MirrorInput) -> Void)?
    var onAction: ((String) -> Void)?
    var blocked = false { didSet { if blocked { cancelInput() } } }
    private let imageLayer = CALayer()
    private let ringLayer = CAShapeLayer()
    private var imageSize = CGSize.zero
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    private var pressPoint: CGPoint?
    private var pressLocation: CGPoint?
    private var pressTime: Timer?
    private var panning = false
    private var movingWindow = false
    private var lastPanPoint = CGPoint.zero
    private var marked = NSAttributedString(string: "")
    private var selection = NSRange(location: 0, length: 0)
    private enum ScrollState { case idle, unphased, phased, ended }
    private static let unphasedTimeout: TimeInterval = 0.12
    private var scrollState = ScrollState.idle
    private var scrollActive: Bool { scrollState == .unphased || scrollState == .phased }
    private var fingers: [NSObjectProtocol] = []
    private var fallbackLift: Timer?
    private var scrollHorizontal: Bool?
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private var scrollTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = .indirect
        // A finger coming to rest must not be reported as a synthetic lift.
        wantsRestingTouches = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspect
        // A cross-fade would add latency and leave the last private image on the presentation layer.
        imageLayer.actions = ["contents": NSNull()]
        imageLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer?.addSublayer(imageLayer)
        ringLayer.fillColor = NSColor.clear.cgColor
        ringLayer.strokeColor = NSColor(calibratedRed: 0.30, green: 0.82, blue: 0.67, alpha: 1).cgColor
        ringLayer.lineWidth = 2
        ringLayer.isHidden = true
        layer?.addSublayer(ringLayer)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // An automatically opened mirror is deliberately inactive. Let its first
    // click start the same touch or drag as subsequent clicks on live video.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown, !blocked, !isHiddenOrHasHiddenAncestor,
              imageLayer.contents != nil else { return false }
        return normalized(point(event)) != nil
    }

    override func resignFirstResponder() -> Bool {
        cancelInput()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelInput() }
    }

    override func updateTrackingAreas() {
        if let scrollTrackingArea { removeTrackingArea(scrollTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        scrollTrackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseExited(with event: NSEvent) {
        cancelInput()
        super.mouseExited(with: event)
    }

    override func layout() {
        super.layout()
        updateImageFrame()
    }

    func present(_ image: CGImage) {
        let size = CGSize(width: image.width, height: image.height)
        imageLayer.contents = image
        guard size != imageSize else { return }
        imageSize = size
        updateImageFrame()
    }

    func discardFrame() { imageLayer.contents = nil }

    func resetZoom() {
        zoom = 1
        pan = .zero
        updateImageFrame()
        onAction?("zoomChanged")
    }

    func cancelInput() {
        pressTime?.invalidate()
        pressTime = nil
        ringLayer.isHidden = true
        if let pressLocation, let point = normalized(pressLocation, clamped: true) {
            onInput?(.touch("up", point.x, point.y))
        }
        pressPoint = nil
        pressLocation = nil
        panning = false
        movingWindow = false
        fingers.removeAll()
        endScroll(cancelled: true)
        marked = NSAttributedString(string: "")
    }

    private func updateImageFrame() {
        guard bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else { return }
        let fit = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * fit * zoom
        let height = imageSize.height * fit * zoom
        pan.x = max(-max(0, (width - bounds.width) / 2), min(max(0, (width - bounds.width) / 2), pan.x))
        pan.y = max(-max(0, (height - bounds.height) / 2), min(max(0, (height - bounds.height) / 2), pan.y))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(x: (bounds.width - width) / 2 + pan.x,
                                  y: (bounds.height - height) / 2 + pan.y,
                                  width: width, height: height)
        CATransaction.commit()
    }

    func normalized(_ point: CGPoint, clamped: Bool = false) -> (x: Double, y: Double)? {
        let frame = imageLayer.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        let x = (point.x - frame.minX) / frame.width
        let y = (point.y - frame.minY) / frame.height
        if !clamped && !(0...1).contains(x) || !clamped && !(0...1).contains(y) { return nil }
        return (Double(max(0, min(1, x))), Double(max(0, min(1, y))))
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        guard !blocked else { return }
        endScroll(cancelled: true)
        let location = point(event)
        if event.modifierFlags.contains(.option) {
            movingWindow = true
            lastPanPoint = event.locationInWindow
            return
        }
        if event.modifierFlags.contains(.shift), zoom > 1 {
            panning = true
            lastPanPoint = location
            return
        }
        guard let xy = normalized(location) else { return }
        window?.makeFirstResponder(self)
        pressPoint = location
        pressLocation = location
        onInput?(.touch("down", xy.x, xy.y))
        pressTime?.invalidate()
        let ringTimer = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pressLocation != nil else { return }
                self.showRing(at: location)
                self.onAction?("longPress")
            }
        }
        pressTime = ringTimer
        RunLoop.main.add(ringTimer, forMode: .common)
    }

    override func mouseDragged(with event: NSEvent) {
        let location = point(event)
        if movingWindow {
            let delta = CGPoint(x: event.locationInWindow.x - lastPanPoint.x,
                                y: event.locationInWindow.y - lastPanPoint.y)
            if let window { window.setFrameOrigin(NSPoint(x: window.frame.minX + delta.x, y: window.frame.minY + delta.y)) }
            return
        }
        if panning {
            pan.x += location.x - lastPanPoint.x
            pan.y += location.y - lastPanPoint.y
            lastPanPoint = location
            updateImageFrame()
            return
        }
        guard !blocked, let pressPoint else { return }
        pressLocation = location
        if hypot(location.x - pressPoint.x, location.y - pressPoint.y) > 9 {
            pressTime?.invalidate()
            pressTime = nil
            ringLayer.isHidden = true
        }
        if let xy = normalized(location, clamped: true) { onInput?(.touch("move", xy.x, xy.y)) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressPoint = nil; pressLocation = nil; panning = false; movingWindow = false }
        pressTime?.invalidate()
        pressTime = nil
        ringLayer.isHidden = true
        guard !blocked, pressLocation != nil, let xy = normalized(point(event), clamped: true) else { return }
        onInput?(.touch("up", xy.x, xy.y))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !blocked, normalized(point(event)) != nil else { return }
        endScroll(cancelled: true)
        window?.makeFirstResponder(self)
        onInput?(.key("back"))
    }

    override func otherMouseDown(with event: NSEvent) {
        guard !blocked, event.buttonNumber == 2, normalized(point(event)) != nil else { return }
        endScroll(cancelled: true)
        window?.makeFirstResponder(self)
        onInput?(.key("home"))
    }

    override func magnify(with event: NSEvent) {
        guard !blocked, event.magnification.isFinite, let anchor = normalized(point(event)) else { return }
        endScroll(cancelled: true)
        let next = max(1, min(3, zoom * (1 + event.magnification)))
        if next == zoom { return }
        let before = imageLayer.frame
        let anchorPoint = CGPoint(x: before.minX + CGFloat(anchor.x) * before.width,
                                  y: before.minY + CGFloat(anchor.y) * before.height)
        zoom = next
        updateImageFrame()
        let after = imageLayer.frame
        pan.x += anchorPoint.x - (after.minX + CGFloat(anchor.x) * after.width)
        pan.y += anchorPoint.y - (after.minY + CGFloat(anchor.y) * after.height)
        updateImageFrame()
        onAction?("zoomChanged")
    }

    override func touchesBegan(with event: NSEvent) { updateTouches(event) }
    override func touchesMoved(with event: NSEvent) {
        if fingers.count < 2 { updateTouches(event) }
    }
    override func touchesEnded(with event: NSEvent) { updateTouches(event) }
    override func touchesCancelled(with event: NSEvent) {
        fingers.removeAll()
        endScroll(cancelled: true)
    }

    private func updateTouches(_ event: NSEvent) {
        let contacts = event.touches(matching: .touching, in: self)
        updateFingers(contacts.map { ($0.identity, $0.isResting) })
    }

    func updateFingers(_ contacts: [(id: NSObjectProtocol, resting: Bool)]) {
        guard !blocked else { return }
        // Ignore an idle thumb, but keep a participating finger even if it stops moving.
        let previous = fingers
        fingers = contacts.compactMap { touch in
            !touch.resting || previous.contains(where: { $0.isEqual(touch.id) }) ? touch.id : nil
        }
        if fingers.count >= 2 {
            fallbackLift?.invalidate()
            fallbackLift = nil
            // The first scroll delta can precede AppKit's second touch notification.
            if previous.count < 2, scrollActive, let horizontal = scrollHorizontal {
                onInput?(.scroll("contact", 0, 0, 0, horizontal, contact: true))
            }
            if scrollState == .ended { scrollState = .idle }
        } else if previous.count >= 2 || contacts.isEmpty {
            endScroll()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !blocked, zoom == 1 else { return }
        let xy = normalized(point(event)) ?? (x: Double.nan, y: Double.nan)
        processScroll(phase: event.phase, momentumPhase: event.momentumPhase,
                      precise: event.hasPreciseScrollingDeltas,
                      deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                      x: xy.x, y: xy.y)
    }

    func processScroll(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase,
                       precise: Bool, deltaX: CGFloat, deltaY: CGFloat,
                       x: Double, y: Double) {
        // Terminal events can arrive outside the image, or without a usable position.
        if phase.contains(.cancelled) { endScroll(cancelled: true); return }
        if !momentumPhase.isEmpty {
            // A trailing momentum-end from the old flick can arrive after re-contact.
            if momentumPhase.contains(.began) || (scrollState == .unphased && fingers.count < 2) {
                endScroll()
            }
            return
        }
        let ending = phase.contains(.ended)
        defer { if ending { endScroll() } }
        if phase.contains(.began) { endScroll() }
        guard !blocked, zoom == 1, pressLocation == nil, !movingWindow, !panning,
              x.isFinite, y.isFinite, deltaX.isFinite, deltaY.isFinite else { endScroll(); return }
        if !precise {
            guard !ending, deltaY != 0 else { return }
            endScroll()
            onInput?(.wheel(x, y, deltaY > 0 ? 1 : -1))
            return
        }
        guard !phase.contains(.mayBegin), !phase.contains(.stationary) else { return }
        if !scrollActive {
            guard !ending, !(scrollState == .ended && phase.contains(.changed)) else { return }
            scrollState = phase.contains(.began) ? .phased : .unphased
            onInput?(.scroll("start", x, y, 0, false))
        }
        if scrollState == .unphased && fingers.count < 2 { scheduleFallbackLift() }
        scrollX += deltaX
        scrollY += deltaY
        if scrollHorizontal == nil {
            guard hypot(scrollX, scrollY) >= 4 else { return }
            scrollHorizontal = abs(scrollX) > abs(scrollY)
        }
        let horizontal = scrollHorizontal ?? false
        let delta = horizontal ? scrollX : scrollY
        scrollX = 0
        scrollY = 0
        let axisPoints = horizontal ? imageLayer.frame.width : imageLayer.frame.height
        if delta != 0, axisPoints > 0 {
            onInput?(.scroll("move", x, y, Double(delta / axisPoints), horizontal, contact: fingers.count >= 2))
        }
    }

    // Only sources without a gesture phase or a pair of contacts need an idle timeout.
    private func scheduleFallbackLift() {
        if let fallbackLift {
            fallbackLift.fireDate = Date(timeIntervalSinceNow: Self.unphasedTimeout)
            return
        }
        let timer = Timer(timeInterval: Self.unphasedTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endScroll()
                self?.scrollState = .idle
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fallbackLift = timer
    }

    private func endScroll(cancelled: Bool = false) {
        guard scrollActive else { return }
        fallbackLift?.invalidate()
        fallbackLift = nil
        scrollState = .ended
        onInput?(.scroll(cancelled ? "cancel" : "end", 0, 0, 0, scrollHorizontal ?? false))
        scrollHorizontal = nil
        scrollX = 0
        scrollY = 0
    }

    private func showRing(at point: CGPoint) {
        ringLayer.path = CGPath(ellipseIn: CGRect(x: point.x - 17, y: point.y - 17, width: 34, height: 34), transform: nil)
        ringLayer.isHidden = false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !blocked, window?.firstResponder === self,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": onInput?(.key("copy")); return true
        case "x": onInput?(.key("cut")); return true
        case "v": if let value = NSPasteboard.general.string(forType: .string), !value.isEmpty { onInput?(.paste(value)) }; return true
        case "0": resetZoom(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !blocked else { return }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            interpretKeyEvents([event])
        } else {
            super.keyDown(with: event)
        }
    }

    override func doCommand(by selector: Selector) {
        guard !blocked, !hasMarkedText() else { return }
        let key: String?
        switch selector {
        case #selector(insertNewline(_:)): key = "enter"
        case #selector(deleteBackward(_:)): key = "backspace"
        case #selector(insertTab(_:)): key = "tab"
        case #selector(moveUp(_:)): key = "up"
        case #selector(moveDown(_:)): key = "down"
        case #selector(moveLeft(_:)): key = "left"
        case #selector(moveRight(_:)): key = "right"
        case #selector(cancelOperation(_:)): key = "escape"
        default: key = nil
        }
        if let key { onInput?(.key(key)) }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard !blocked else { return }
        let value = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        marked = NSAttributedString(string: "")
        selection = NSRange(location: 0, length: 0)
        if !value.isEmpty { onInput?(.text(value)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string: string as? String ?? "")
        selection = selectedRange
    }

    func unmarkText() { marked = NSAttributedString(string: "") }
    func selectedRange() -> NSRange { selection }
    func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location != NSNotFound, NSMaxRange(range) <= marked.length else { return nil }
        actualRange?.pointee = range
        return marked.attributedSubstring(from: range)
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let anchor = convert(NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1), to: nil)
        return window?.convertToScreen(anchor) ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}
