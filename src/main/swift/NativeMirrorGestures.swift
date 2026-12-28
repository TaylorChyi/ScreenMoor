import Foundation

/// Converts viewport input into one bounded phone touch sequence at a time.
@MainActor
final class NativeMirrorGestures {
    var onTouch: ((String, Int, Int) -> Void)?

    private enum Owner { case direct, scroll, wheel }
    private var owner: Owner?
    private var finger = (x: 0, y: 0)
    private var pendingMove: (x: Int, y: Int)?
    private var moveTimer: Timer?
    private var lastDirectEvent = 0.0
    private var liftTimer: Timer?
    private var stalledScrollTimer: Timer?
    private var wheelTimer: Timer?
    private var wheelPending = 0
    private var wheelLastAt = Date.distantPast
    private var wheelNotchAt = Date.distantPast
    private var wheelNotchCount = 0
    private var wheelNotchEstimate = 1
    private var wheelDirection = 0
    private var scrollPixels = 0.0
    private var scrollHorizontal = false
    private var scrollSize = (width: 0, height: 0)
    private var scrollAnchor = (x: 0, y: 0)
    private let stalledScrollTimeout: TimeInterval

    init(stalledScrollTimeout: TimeInterval = 5) {
        self.stalledScrollTimeout = max(0.1, stalledScrollTimeout)
    }

    private func timer(_ interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    func handle(_ input: MirrorInput, width: Int, height: Int) {
        guard width >= 4, height >= 4 else { cancel(); return }
        switch input {
        case let .touch(phase, nx, ny):
            guard let p = pixel(nx, ny, width, height) else { return }
            direct(phase, p.x, p.y)
        case let .scroll(phase, nx, ny, amount, horizontal, contact):
            if phase == "contact" {
                watchForLostScrollEnd(contact: true)
                return
            }
            if phase == "end" || phase == "cancel" {
                endScroll(cancelled: phase == "cancel")
                return
            }
            guard let p = pixel(nx, ny, width, height) else { return }
            if phase == "start" {
                endScroll()
                wheelTimer?.invalidate(); wheelTimer = nil
                wheelPending = 0
                if owner == .wheel { release() }
                scrollHorizontal = horizontal
                scrollSize = (width, height)
                scrollAnchor = p
                return
            }
            guard phase == "move", amount.isFinite else { return }
            if owner == .direct { return }
            if owner == .wheel { release() }
            if scrollHorizontal != horizontal || scrollSize.width != width || scrollSize.height != height {
                if owner == .scroll { release() }
                scrollPixels = 0
            }
            scrollHorizontal = horizontal
            scrollSize = (width, height)
            scrollAnchor = p
            watchForLostScrollEnd(contact: contact)
            let length = horizontal ? width : height
            scrollPixels = max(-Double(length) / 2, min(Double(length) / 2,
                                scrollPixels + amount * Double(length)))
            flushScroll()
        case let .wheel(nx, ny, tick):
            guard let p = pixel(nx, ny, width, height), tick.isFinite, tick != 0 else { return }
            if owner == .direct || owner == .scroll { return }
            queueWheel(tick > 0 ? 1 : -1, anchor: p, width: width, height: height)
        default: break
        }
    }

    func cancel() {
        moveTimer?.invalidate(); moveTimer = nil
        liftTimer?.invalidate(); liftTimer = nil
        stalledScrollTimer?.invalidate(); stalledScrollTimer = nil
        wheelTimer?.invalidate(); wheelTimer = nil
        pendingMove = nil
        wheelPending = 0
        scrollPixels = 0
        release(flushPending: false)
    }

    private func pixel(_ nx: Double, _ ny: Double, _ width: Int, _ height: Int) -> (x: Int, y: Int)? {
        guard nx.isFinite, ny.isFinite else { return nil }
        return (Int((max(0, min(1, nx)) * Double(width - 1)).rounded()),
                Int((max(0, min(1, ny)) * Double(height - 1)).rounded()))
    }

    private func direct(_ phase: String, _ x: Int, _ y: Int) {
        switch phase {
        case "down":
            stalledScrollTimer?.invalidate(); stalledScrollTimer = nil
            if owner != nil { release() }
            wheelPending = 0
            // Down does not consume the first drag sample’s frame budget.
            lastDirectEvent = -.infinity
            begin(.direct, x, y)
        case "move":
            guard owner == .direct else { return }
            offer(x, y)
        case "up":
            guard owner == .direct else { return }
            flushMove()
            if finger.x != x || finger.y != y { onTouch?("move", x, y); finger = (x, y) }
            release()
        default: break
        }
    }

    private func begin(_ source: Owner, _ x: Int, _ y: Int) {
        owner = source
        finger = (x, y)
        onTouch?("down", x, y)
    }

    private func offer(_ x: Int, _ y: Int) {
        pendingMove = (x, y)
        // Pace a drag from the last event actually sent. A mouse already
        // sampling at 60 Hz should not wait another frame for every move.
        var delay = 0.016
        if owner == .direct {
            delay -= ProcessInfo.processInfo.systemUptime - lastDirectEvent
            if delay <= 0 { flushMove(); return }
        }
        guard moveTimer == nil else { return }
        moveTimer = timer(delay) { [weak self] in self?.flushMove() }
    }

    private func flushMove() {
        moveTimer?.invalidate(); moveTimer = nil
        guard owner != nil, let pendingMove else { return }
        self.pendingMove = nil
        guard finger.x != pendingMove.x || finger.y != pendingMove.y else { return }
        finger = pendingMove
        if owner == .direct { lastDirectEvent = ProcessInfo.processInfo.systemUptime }
        onTouch?("move", finger.x, finger.y)
    }

    private func release(flushPending: Bool = true) {
        liftTimer?.invalidate(); liftTimer = nil
        if flushPending { flushMove() }
        else {
            moveTimer?.invalidate(); moveTimer = nil
            pendingMove = nil
        }
        guard owner != nil else { return }
        onTouch?("up", finger.x, finger.y)
        owner = nil
    }

    private func endScroll(cancelled: Bool = false) {
        stalledScrollTimer?.invalidate(); stalledScrollTimer = nil
        scrollPixels = 0
        if owner == .scroll { release(flushPending: !cancelled) }
    }

    private func watchForLostScrollEnd(contact: Bool) {
        // A confirmed pair can stay still indefinitely. Only rely on inactivity
        // when the source reports a scroll phase without physical contacts.
        if contact {
            stalledScrollTimer?.invalidate(); stalledScrollTimer = nil
            return
        }
        if let stalledScrollTimer {
            stalledScrollTimer.fireDate = Date(timeIntervalSinceNow: stalledScrollTimeout)
            return
        }
        stalledScrollTimer = timer(stalledScrollTimeout) { [weak self] in self?.endScroll() }
    }

    private func flushScroll() {
        let w = scrollSize.width, h = scrollSize.height
        let length = scrollHorizontal ? w : h
        let pad = min(340, min(w, h) / 4)
        let high = max(pad, length - 1 - pad)
        var step = Int(scrollPixels.rounded())
        if step == 0 { return }
        let threshold = max(4, Int((Double(min(w, h)) * 8 / 412).rounded()))
        if owner != .scroll && abs(step) < threshold { return }
        if owner == .scroll {
            let current = pendingMove ?? finger
            let axis = scrollHorizontal ? current.x : current.y
            if axis + step < pad || axis + step > high {
                guard abs(step) >= threshold else { return }
                release()
            }
        }
        scrollPixels -= Double(step)
        let first = owner != .scroll
        if first {
            let room = min(high - pad, max(abs(step), (high - pad) / 3))
            let axis = step < 0
                ? max(pad + room, min(high, scrollHorizontal ? scrollAnchor.x : scrollAnchor.y))
                : max(pad, min(high - room, scrollHorizontal ? scrollAnchor.x : scrollAnchor.y))
            let x = scrollHorizontal ? axis : max(pad, min(w - 1 - pad, scrollAnchor.x))
            let y = scrollHorizontal ? max(pad, min(h - 1 - pad, scrollAnchor.y)) : axis
            begin(.scroll, x, y)
        }
        let current = pendingMove ?? finger
        let from = scrollHorizontal ? current.x : current.y
        step = max(pad - from, min(high - from, step))
        let x = current.x + (scrollHorizontal ? step : 0)
        let y = current.y + (scrollHorizontal ? 0 : step)
        if first {
            finger = (x, y)
            onTouch?("move", x, y)
        } else {
            offer(x, y)
        }
    }

    private var wheelAnchor = (x: 0, y: 0)
    private var wheelSize = (width: 0, height: 0)

    private func queueWheel(_ direction: Int, anchor: (x: Int, y: Int), width: Int, height: Int) {
        let now = Date()
        let gap = now.timeIntervalSince(wheelNotchAt)
        if direction != wheelDirection {
            wheelPending = 0
            wheelNotchCount = 0
            wheelNotchEstimate = max(1, wheelNotchEstimate)
        } else if gap > 0.1 {
            if wheelNotchCount > 0 && wheelNotchCount <= 16 {
                wheelNotchEstimate = max(1, (wheelNotchEstimate + wheelNotchCount) / 2)
            }
            wheelNotchCount = 0
        }
        wheelNotchAt = now
        wheelDirection = direction
        wheelNotchCount += 1
        wheelLastAt = now
        wheelAnchor = anchor
        wheelSize = (width, height)
        if wheelNotchCount == 1 || wheelNotchCount % wheelNotchEstimate == 0 {
            let add = direction
            if wheelPending != 0 && (wheelPending > 0) != (add > 0) { wheelPending = add }
            else { wheelPending = max(-8, min(8, wheelPending + add)) }
        }
        if wheelTimer == nil && owner != .wheel { scheduleWheel() }
    }

    private func scheduleWheel() {
        wheelTimer?.invalidate()
        wheelTimer = timer(0.016) { [weak self] in self?.flushWheel() }
    }

    private func flushWheel() {
        wheelTimer?.invalidate(); wheelTimer = nil
        guard owner == nil, wheelPending != 0 else { return }
        if Date().timeIntervalSince(wheelLastAt) > 0.35 { wheelPending = 0; return }
        let w = wheelSize.width, h = wheelSize.height
        guard w >= 4, h >= 4 else { wheelPending = 0; return }
        let pad = min(340, min(w, h) / 4)
        let lo = pad, hi = max(lo, h - 1 - pad)
        let step = max(32, min(320, Int((64.0 * Double(min(w, h)) / 412.0).rounded())))
        let maxTicks = max(1, min(8, (hi - lo) / max(1, step)))
        let count = max(-maxTicks, min(maxTicks, wheelPending))
        wheelPending -= count
        let distance = min(hi - lo, abs(count) * step)
        let x = max(pad, min(w - 1 - pad, wheelAnchor.x))
        let middle = max(lo + distance / 2, min(hi - distance / 2, wheelAnchor.y))
        let from = middle + (count > 0 ? distance / 2 : -distance / 2)
        let to = middle + (count > 0 ? -distance / 2 : distance / 2)
        begin(.wheel, x, from)
        onTouch?("move", x, to)
        finger = (x, to)
        liftTimer = timer(0.12) { [weak self] in
            guard let self else { return }
            self.release()
            if self.wheelPending != 0 { self.scheduleWheel() }
        }
    }
}
