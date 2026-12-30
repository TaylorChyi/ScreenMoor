import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// A capture attempt is valid only until the next privacy transition, retry or disconnect.
/// Keep this policy independent of the AppKit run loop so synthetic clocks can exercise it.
struct MirrorLifecycle {
    enum Decision: Equatable { case wait, start, cover(String), keyframe, switchBackend, restart, fail }
    private(set) var capturing = false
    private(set) var failures = 0
    private var deadline = 0.0
    private var requested = false
    private var awaitingSDK = false
    private var nextAttempt = 0.0

    mutating func check(_ privacy: NativeMirrorDevice.PrivacyState, at now: Double,
                        startingSDK: Bool = false) -> Decision {
        if privacy != .ready {
            capturing = false
            failures = 0
            nextAttempt = 0
            switch privacy {
            case .locked: return .cover("locked")
            case .protected: return .cover("protected")
            default: return .cover("unknown")
            }
        }
        guard failures <= 2, now >= nextAttempt else { return .wait }
        if !capturing {
            capturing = true
            requested = false
            // Cold SDK startup includes USB validation, the JVM and device negotiation.
            // The first frame switches back to the normal streaming watchdog.
            awaitingSDK = startingSDK
            deadline = now + (startingSDK ? 4 : 10)
            return .start
        }
        guard now >= deadline else { return .wait }
        if !requested {
            requested = true
            deadline = now + (awaitingSDK ? 3 : 6)
            return .keyframe
        }
        return interrupted(at: now)
    }

    mutating func frame(at now: Double) {
        guard capturing else { return }
        requested = false
        awaitingSDK = false
        // The phone may emit no frames for a static page. Ask for a keyframe before reconnecting.
        deadline = now + 12
        failures = 0
    }

    mutating func interrupted(at now: Double) -> Decision {
        guard capturing else { return .wait }
        capturing = false
        failures += 1
        // The failed SDK is retired for this session. Waiting another two
        // timer ticks cannot repair it. Only skip backoff on that first
        // transition, before any live frame, never for repeated failures.
        if awaitingSDK && failures == 1 {
            nextAttempt = now
            return .switchBackend
        }
        nextAttempt = now + Double(failures * 2)
        return failures > 2 ? .fail : .restart
    }
}

// Budget failures by phase. An image service reset must leave room for
// one failed AVC handoff, even if neither provider has sent video yet.
struct MirrorStartupRecovery {
    private(set) var serviceTried = false
    private(set) var encoderTried = false
    var previousIdle: MirrorDaemon?

    mutating func begin(stalled: Bool) -> Bool {
        if stalled {
            guard !serviceTried || previousIdle != nil else { return false }
            serviceTried = true
        } else {
            guard !encoderTried else { return false }
            encoderTried = true
        }
        previousIdle = nil
        return true
    }
}

// JPEG and encoder readiness can arrive in either order. Each timer belongs
// to one phase, so a late ready signal supersedes the negotiation timeout.
enum MirrorHandoff {
    case starting, preview, ready, decoding, rendering, complete

    var waiting: Bool { self == .preview || self == .decoding || self == .rendering }
    var timeout: TimeInterval? {
        switch self {
        case .preview: return 8
        case .decoding: return 4.25
        case .rendering: return 1
        default: return nil
        }
    }

    mutating func firstPreview() {
        if self == .starting { self = .preview }
        else if self == .ready { self = .decoding }
    }

    mutating func encoderReady() -> Bool {
        guard self == .starting || self == .preview else { return false }
        self = self == .preview ? .decoding : .ready
        return true
    }

    mutating func allowRender() -> Bool {
        guard self == .decoding || self == .preview else { return false }
        self = .rendering
        return true
    }
}

// Frame pixels can be downscaled. Only a matching physical panel can supply touch coordinates.
struct MirrorPanel {
    typealias Size = NativeMirrorDevice.Size
    private(set) var frame: Size?
    private(set) var pixels: Size?
    private(set) var revision = 0

    mutating func change(to next: Size) {
        revision += 1
        frame = next
        pixels = pixels.flatMap { oriented($0) }
    }

    mutating func accept(_ size: Size?, for token: Int) {
        guard token == revision, let size, let mapped = oriented(size) else { return }
        pixels = mapped
    }

    private func oriented(_ size: Size) -> Size? {
        guard let frame, size.aligns(with: frame) else { return nil }
        let short = min(size.width, size.height), long = max(size.width, size.height)
        return frame.width > frame.height ? Size(width: long, height: short) : Size(width: short, height: long)
    }
}

// Start the first keystroke immediately. If the previous HDC command is
// still running, combine only adjacent strokes that have not yet started.
final class MirrorTypingBatch: @unchecked Sendable {
    typealias Stroke = NativeMirrorDevice.Stroke
    private let lock = NSLock()
    private var pending: [Stroke]
    init(_ first: Stroke) { pending = [first] }

    func append(_ stroke: Stroke) -> Bool {
        lock.withLock {
            guard !pending.isEmpty, pending.count < 4 else { return false }
            pending.append(stroke)
            return true
        }
    }

    func take() -> [Stroke] {
        lock.withLock {
            defer { pending.removeAll() }
            return pending
        }
    }
}

// One writer, consumed once on the session monitor. No device permission
// or frame survives this helper's lifetime.
final class MirrorStartup: @unchecked Sendable {
    private let group = DispatchGroup()
    private var result = NativeMirrorDevice.PrivacyState.unknown

    init(device: NativeMirrorDevice) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            result = (try? device.checkSDKStartup()) ?? .unknown
        }
    }

    func wait() -> NativeMirrorDevice.PrivacyState {
        group.wait()
        return result
    }
}

// Keep typing and dragging independent, but never let a key overtake a lift
// already submitted by the same session. A finished lift adds no latency.
@MainActor
final class MirrorInputQueues {
    let touches = OperationQueue()
    let keys = OperationQueue()
    private weak var pendingLift: Operation?

    init() {
        for queue in [touches, keys] {
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInteractive
        }
    }

    func touch(_ op: NativeMirrorDevice.TouchOp, _ send: @escaping @Sendable () -> Void) {
        let task = BlockOperation(block: send)
        if op == .up { pendingLift = task }
        touches.addOperation(task)
    }

    func key(_ send: @escaping @Sendable () -> Void) {
        let task = BlockOperation(block: send)
        if let pendingLift, !pendingLift.isFinished { task.addDependency(pendingLift) }
        keys.addOperation(task)
    }

    func cancel() {
        keys.cancelAllOperations()
        touches.cancelAllOperations()
        pendingLift = nil
    }
}

@MainActor
final class NativeMirrorSession {
    typealias Device = NativeMirrorDevice
    private let device: Device
    private let probe: Bool
    private let capture = DispatchQueue(label: "mirror.capture", qos: .userInitiated)
    private let monitor = DispatchQueue(label: "mirror.privacy", qos: .userInitiated)
    private let inputs = MirrorInputQueues()
    private var typing: MirrorTypingBatch?
    private var handoff = MirrorHandoff.starting
    private var recoveringSDK = false
    private var recovery = MirrorStartupRecovery()
    private let gestures = NativeMirrorGestures()
    private let window: NativeMirrorWindow
    private let emit: ([String: Any]) -> Void
    private var checking = false
    private var closed = false
    private var tick: Timer?
    private var generation = 0
    private var playback: NativeMirrorPlayout?
    private var life = MirrorLifecycle()
    private var state = ""
    private var opened = false
    private var wantsFocus: Bool
    private var panel = MirrorPanel()
    private var openingSize: Device.Size?
    private let displayQueries = DispatchQueue(label: "mirror.display", qos: .userInitiated)
    private var lastTouch: (Int, Int)?
    private var geometryTask: DispatchWorkItem?
    private var lastStats = 0.0
    private var decodedAtLastSample = 0
    private var lastConfirmed = 0.0
    private var pendingText: (@MainActor @Sendable (Bool) -> Void)?
    private var lastUSBCheck = -Double.infinity
    private var lastClipboard: String?
    private var clipboardBusy = false
    private var currentFrame: CGImage?
    private var sourceFrame: CGImage?
    private var rotated = false
    private lazy var rotationContext = CIContext(options: [.cacheIntermediates: false])
    private var takingShot = false
    private var counts = (decoded: 0, dropped: 0)
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var onClose: (() -> Void)?

    init(device: Device, dark: Bool, english: Bool, automatic: Bool, probe: Bool,
         emit: @escaping ([String: Any]) -> Void) {
        self.device = device
        self.probe = probe
        self.emit = emit
        wantsFocus = !automatic
        window = NativeMirrorWindow(dark: dark, english: english, persistPlacement: !probe)
        window.onClose = { [weak self] in self?.onClose?() }
        window.onAction = { [weak self] in self?.action($0) }
        window.onSendText = { [weak self] text, result in
            guard let self, !self.probe, !self.closed, self.state == "streaming",
                  self.pendingText == nil, let pixels = self.panel.pixels, self.inputs.keys.operationCount < 48
            else { result(false); return }
            self.typing = nil
            self.pendingText = result
            let (x, y) = self.lastTouch ?? Self.physicalPoint(x: pixels.width / 2, y: pixels.height / 2, width: pixels.width, rotated: self.rotated)
            let ticket = self.generation
            self.inputs.key { [device = self.device, weak self] in
                let success = (try? device.inputText(text, x: x, y: y)) != nil
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    let reply = self.pendingText
                    self.pendingText = nil
                    reply?(success)
                }
            }
        }
        window.surface.onInput = { [weak self] in self?.input($0) }
        window.overlay.onDrop = { [weak self] files, gallery in
            guard let self, !self.closed, files.count <= 4096 else { return }
            self.emit(["event": "drop", "paths": files.map { $0.path }, "gallery": gallery])
        }
        window.overlay.onConflictDecision = { [weak self] token, choice, all in
            self?.emit(["event": "choice", "token": token, "choice": choice, "all": all])
        }
        gestures.onTouch = { [weak self] op, x, y in self?.touch(op, x, y) }
    }

    func start(startup: MirrorStartup? = nil) {
        guard !closed, tick == nil else { return }
        check(startup: startup)
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.15
        tick = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func focus() {
        guard !closed, !probe else { return }
        if state == "failed" { life = MirrorLifecycle(); check() }
        if opened {
            NSApp.activate()
            window.focus()
        } else { wantsFocus = true }
    }

    func command(_ command: MirrorCommand) {
        guard !closed else { return }
        switch command.op {
        case "theme": if let dark = command.dark { window.setDark(dark) }
        case "language": if let english = command.english { window.setEnglish(english) }
        case "focus": focus()
        case "feedback": if let text = command.text { window.overlay.showFeedback(text) }
        case "conflict":
            if let token = command.token, let name = command.name {
                window.overlay.showConflict(token: token, name: name, multiple: command.multiple == true)
            }
        case "clear": if let token = command.token { window.overlay.clearConflict(token: token) }
        default: break
        }
    }

    func close(_ finished: @escaping @MainActor () -> Void) {
        guard !closed else { return }
        closed = true
        tick?.invalidate()
        tick = nil
        onClose = nil
        releaseStream()
        window.close()
        monitor.async { [capture] in
            capture.async { DispatchQueue.main.async { finished() } }
        }
    }

    private func check(startup: MirrorStartup? = nil) {
        guard !closed, !recoveringSDK else { return }
        // A stuck HDC query must not leave old privacy permission in effect indefinitely.
        if checking {
            if life.capturing && now - lastConfirmed >= 3.5 {
                apply(life.check(.unknown, at: now))
            }
            return
        }
        checking = true
        let ticket = generation
        let verify = now - lastUSBCheck > 10
        let startingSDK = !life.capturing && life.failures == 0 && device.canStartSDK
        // Recovery is a fresh start. Only a covered session needs to
        // verify its focus before warming up the local runtime.
        let resuming = state == "locked" || state == "protected" || state == "unknown"
        monitor.async { [device, weak self] in
            let privacy: Device.PrivacyState
            do {
                if let startup {
                    privacy = startup.wait()
                } else if startingSDK {
                    privacy = try device.checkSDKStartup(resuming: resuming)
                } else {
                    if verify { try device.verifySingleUSB() }
                    privacy = try device.privacyState()
                }
            } catch { privacy = .unknown }
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                self.checking = false
                guard self.generation == ticket else { return }
                if privacy == .ready { self.lastConfirmed = self.now }
                if startingSDK ? privacy == .ready : (verify && privacy != .unknown) {
                    self.lastUSBCheck = self.now
                }
                let decision = self.life.check(privacy, at: self.now,
                                               startingSDK: !self.life.capturing && device.canStartSDK)
                self.apply(decision)
                if self.state == "streaming" {
                    self.checkClipboard()
                    self.updateRate()
                }
            }
        }
    }

    private func updateRate() {
        let elapsed = now - lastStats
        guard elapsed >= 1 else { return }
        let rate = Int((Double(counts.decoded - decodedAtLastSample) / elapsed).rounded())
        window.setStatistics(fps: rate, decoded: counts.decoded, dropped: counts.dropped)
        decodedAtLastSample = counts.decoded
        lastStats = now
    }

    private func transition(_ next: String) {
        guard next != state else { return }
        state = next
        window.setState(next == "unknown" ? "waiting" : next)
        window.setControlEnabled(next == "streaming")
        emit(["event": "state", "state": next])
    }

    private func apply(_ decision: MirrorLifecycle.Decision) {
        switch decision {
        case .wait: break
        case .start: beginStream()
        case .cover(let reason):
            recovery.previousIdle = nil
            if playback != nil { releaseStream() }
            transition(reason)
        case .keyframe:
            capture.async { [device] in try? device.requestKeyframe() }
            if state != "streaming" { transition("no_video") }
        case .switchBackend, .restart, .fail:
            device.retireInterruptedStream()
            releaseStream()
            transition(decision == .fail ? "failed" : "no_video")
            if decision == .switchBackend {
                // releaseStream queues stopVideo on capture. Recheck USB
                // and privacy after cleanup, without reviving a closed or
                // covered session or competing with a regular monitor tick.
                let ticket = generation
                capture.async { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, !self.closed, self.generation == ticket,
                              !self.life.capturing else { return }
                        self.check()
                    }
                }
            }
        }
    }

    private func watchHandoff(_ ticket: Int) {
        guard !recovery.encoderTried, let delay = handoff.timeout else { return }
        let phase = handoff
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.closed, self.generation == ticket, self.handoff == phase else { return }
            if self.playback?.hasVideoWork == true, self.handoff.allowRender() {
                self.watchHandoff(ticket)
                return
            }
            self.recoverStartup(stalled: false)
        }
    }

    private func beginStream() {
        if !opened && !probe {
            opened = true
            NSApp.setActivationPolicy(.regular)
            window.show()
            if wantsFocus { focus() }
        }
        transition("connecting")
        let ticket = generation
        let base = counts
        let player = NativeMirrorPlayout(onFrame: { [weak self] image, backend, decoded, dropped in
            guard let self, !self.closed, self.generation == ticket else { return }
            self.life.frame(at: self.now)
            self.recovery.previousIdle = nil
            self.counts = (base.decoded + decoded, base.dropped + dropped)
            let early = backend == "ImageIO-JPEG" && self.device.backendSuffix == "-SDK"
            let upgraded = self.handoff.waiting && !early
            if !early && (upgraded || self.state != "streaming") {
                self.device.confirmVideo()
            }
            if !early {
                self.handoff = .complete
            } else if !self.handoff.waiting {
                self.handoff.firstPreview()
                self.watchHandoff(ticket)
            }
            if self.state != "streaming" || upgraded || self.now - self.lastStats >= 1 {
                if self.state == "streaming" { self.updateRate() }
                else {
                    self.lastStats = self.now
                    self.decodedAtLastSample = self.counts.decoded
                }
                let path = backend + self.device.backendSuffix
                self.emit(["event": "stats", "backend": path,
                           "decoded": self.counts.decoded, "dropped": self.counts.dropped])
            }
            if self.state != "streaming", !self.probe, !self.device.supportsDeviceRotation {
                self.window.overlay.showCompatibility()
            }
            self.transition("streaming")
            if let old = self.sourceFrame, (old.width > old.height) != (image.width > image.height) {
                self.gestures.cancel()
                self.rotated = false
            }
            self.sourceFrame = image
            self.presentSource()
        }, onKeyframe: { [device] in try? device.requestKeyframe() })
        playback = player
        let failed: @Sendable (Bool) -> Void = { [weak self] stalled in
            DispatchQueue.main.async {
                guard let self, !self.closed, self.generation == ticket else { return }
                if (stalled || self.handoff.waiting) && self.recoverStartup(stalled: stalled) { return }
                let decision = self.life.interrupted(at: self.now)
                self.apply(decision)
            }
        }
        capture.async { [device, weak self, probe] in
            do {
                let panel = device.openingPanel()
                guard DispatchQueue.main.sync(execute: {
                    guard let self, self.generation == ticket, !self.closed else { return false }
                    self.openingSize = panel
                    return true
                }) else { return }
                try device.startVideo(panel: panel, singleFrame: probe, onPreview: { data in
                    player.pushStartupImage(data)
                }, onHeartbeat: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, self.generation == ticket, self.state == "streaming" else { return }
                        // Static pages send heartbeats. Never count them as decoded frames.
                        self.life.frame(at: self.now)
                    }
                }, onPacket: { player.push($0) }, onReady: { [weak self] in
                    try? device.requestKeyframe()
                    guard device.backendSuffix == "-SDK" else { return }
                    DispatchQueue.main.async {
                        guard let self, self.generation == ticket, !self.closed,
                              self.handoff.encoderReady() else { return }
                        self.watchHandoff(ticket)
                        // Static screens can outlast the encoder's acknowledgement.
                        // Stop requesting as soon as AVC actually decodes.
                        // Leave room for the 400 ms IDR deadline and request
                        // again just after the 1.5 s first-packet retry.
                        for delay in [0.45, 0.95, 1.65, 2.25, 3.25] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                guard let self, !self.closed, self.generation == ticket,
                                      self.handoff != .complete else { return }
                                self.capture.async { try? device.requestKeyframe() }
                            }
                        }
                    }
                }, onError: { [weak self] reason in
                    if reason == .encoderUnavailable {
                        // The encoder can explicitly fail before its first packet.
                        // Do not wait out both watchdogs or discard a working
                        // interactive preview when the retry is already spent.
                        DispatchQueue.main.async {
                            guard let self, !self.closed, self.generation == ticket,
                                  self.handoff != .complete, !self.recovery.encoderTried else { return }
                            self.recoverStartup(stalled: false)
                        }
                        return
                    }
                    guard reason == .orientationUnavailable else { failed(false); return }
                    DispatchQueue.main.async {
                        guard let self, self.generation == ticket, self.state == "streaming" else { return }
                        self.rotateView()
                    }
                })
            } catch { failed(error as? Device.Failure == .sdkStalled) }
        }
    }

    @discardableResult
    private func recoverStartup(stalled: Bool) -> Bool {
        let idle = recovery.previousIdle
        guard !closed, recovery.begin(stalled: stalled) else { return false }
        recoveringSDK = true
        device.retireInterruptedStream()
        releaseStream()
        life = MirrorLifecycle()
        transition("connecting")
        let ticket = generation
        let commands = device.commandTicket
        capture.async { [weak self, device] in
            let outcome = device.recoverSDK(stalled: stalled, ticket: commands, previousIdle: idle)
            DispatchQueue.main.async {
                guard let self, !self.closed, self.generation == ticket else { return }
                if case .idle(let daemon) = outcome { self.recovery.previousIdle = daemon }
                self.recoveringSDK = false
                self.check()
            }
        }
        return true
    }

    private func releaseStream() {
        generation += 1
        geometryTask?.cancel()
        gestures.cancel()
        playback?.close()
        playback = nil
        handoff = .starting
        geometryTask = nil
        panel = MirrorPanel()
        openingSize = nil
        lastTouch = nil
        lastClipboard = nil
        currentFrame = nil
        sourceFrame = nil
        rotated = false
        window.surface.discardFrame()
        let reply = pendingText
        pendingText = nil
        reply?(false)
        typing = nil
        inputs.cancel()
        device.cancelCommands()
        capture.async { [device] in device.stopVideo() }
    }

    // Dynamic encoder resolution is not the touch space, especially while a foldable is opening.
    private func geometry(width: Int, height: Int) {
        let frame = Device.Size(width: width, height: height)
        guard frame != panel.frame else { return }
        let initial = panel.frame == nil
        if let old = panel.frame, let pixels = panel.pixels, pixels.aligns(with: frame),
           (old.width > old.height) == (frame.width > frame.height) {
            // A resolution-only handoff keeps the same physical coordinates.
            panel.change(to: frame)
            return
        }
        gestures.cancel()
        lastTouch = nil
        panel.change(to: frame)
        geometryTask?.cancel()
        if initial {
            let discovered = device.takeOpeningDisplay()
            panel.accept(openingSize ?? discovered, for: panel.revision)
            openingSize = nil
            if panel.pixels != nil { return }
        }
        refreshPanel(after: initial ? 0 : 0.45, retry: true)
    }

    private func refreshPanel(after delay: TimeInterval, retry: Bool) {
        let ticket = generation, revision = panel.revision
        let item = DispatchWorkItem { @Sendable [device, weak self] in
            let size = try? device.displaySize()
            DispatchQueue.main.async {
                guard let self, !self.closed, self.generation == ticket, self.panel.revision == revision else { return }
                self.geometryTask = nil
                let old = self.panel.pixels
                self.panel.accept(size, for: revision)
                if old != self.panel.pixels {
                    self.gestures.cancel()
                    self.lastTouch = nil
                }
                if retry && self.panel.pixels == nil { self.refreshPanel(after: 0.45, retry: false) }
            }
        }
        geometryTask = item
        displayQueries.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // If the phone cannot rotate its display, rotate the Mac view and invert
    // the same quarter turn when sending physical pixels to the device.
    private func rotateView() {
        gestures.cancel()
        lastTouch = nil
        rotated.toggle()
        presentSource()
    }

    private func presentSource() {
        guard let sourceFrame else { return }
        var result = sourceFrame
        if rotated {
            let image = CIImage(cgImage: sourceFrame).oriented(.right)
            guard let output = rotationContext.createCGImage(image, from: image.extent) else {
                rotated = false
                presentSource()
                return
            }
            result = output
        }
        geometry(width: result.width, height: result.height)
        currentFrame = result
        window.present(result)
    }

    nonisolated static func physicalPoint(x: Int, y: Int, width: Int, rotated: Bool) -> (Int, Int) {
        rotated ? (y, max(0, width - 1 - x)) : (x, y)
    }

    private func touch(_ name: String, _ x: Int, _ y: Int) {
        guard !closed, !probe, state == "streaming", let op = Device.TouchOp(rawValue: name) else { return }
        guard let pixels = panel.pixels else { return }
        let (x, y) = Self.physicalPoint(x: x, y: y, width: pixels.width, rotated: rotated)
        if op == .down { lastTouch = (x, y) }
        if op == .move && inputs.touches.operationCount >= 3 { return }
        guard inputs.touches.operationCount < 32 || op == .up else { return }
        inputs.touch(op) { [device] in try? device.sendTouch(op: op, x: x, y: y) }
    }

    private func input(_ event: MirrorInput) {
        guard !closed, !probe, state == "streaming", panel.frame != nil else { return }
        if case .key(let name) = event {
            if name == "backspace" { type(.backspace); return }
            if let key = Self.keysByName[name] {
                if key == .home {
                    // A shortcut or middle click can arrive mid-drag or during a wheel pulse.
                    window.surface.cancelInput()
                    gestures.cancel()
                }
                enqueue { try $0.sendKey(key) }
            }
            return
        }
        guard let pixels = panel.pixels else {
            // New input can recover a static screen after both reads failed. Never replay this event.
            if geometryTask == nil { refreshPanel(after: 0.45, retry: false) }
            return
        }
        let (width, height) = (pixels.width, pixels.height)
        let (x, y) = lastTouch ?? Self.physicalPoint(x: width / 2, y: height / 2, width: width, rotated: rotated)
        switch event {
        case .touch, .scroll, .wheel: gestures.handle(event, width: width, height: height)
        case .key: break
        case .text(let text):
            if let stroke = Device.Stroke.character(text) { type(stroke) }
            else { enqueue { try $0.inputText(text, x: x, y: y) } }
        case .paste(let text): enqueue { try $0.paste(text, x: x, y: y) }
        }
    }

    private static let keysByName: [String: Device.Key] = [
        "volumeUp": .volumeUp, "volumeDown": .volumeDown, "power": .power,
        "home": .home, "back": .back, "recent": .recent, "copy": .copy, "cut": .cut,
        "up": .up, "down": .down, "left": .left, "right": .right, "escape": .escape,
        "enter": .enter, "backspace": .backspace, "tab": .tab
    ]

    private func type(_ stroke: Device.Stroke) {
        if typing?.append(stroke) == true { return }
        let batch = MirrorTypingBatch(stroke)
        enqueue(batch: batch) { try $0.type(batch.take()) }
    }

    private func enqueue(batch: MirrorTypingBatch? = nil, _ work: @escaping @Sendable (Device) throws -> Void) {
        typing = nil
        guard inputs.keys.operationCount < 48 else { feedback("输入繁忙，请稍后再试", "Input busy. Try again shortly."); return }
        typing = batch
        let ticket = generation
        inputs.key { [device, weak self] in
            do { try work(device) }
            catch {
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    self.feedback("手机未接受此操作", "The phone could not complete this action.")
                }
            }
        }
    }

    private func feedback(_ zh: String, _ en: String) {
        window.overlay.showFeedback(window.isEnglish ? en : zh)
    }

    private func action(_ name: String) {
        guard !closed, !probe, state == "streaming" else { return }
        switch name {
        case "screenshot": screenshot()
        case "horizontal", "vertical":
            if rotated || !device.supportsDeviceRotation { rotateView() }
            else { enqueue { try $0.setOrientation(name == "horizontal" ? .horizontal : .vertical) } }
        case "paste":
            if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { input(.paste(text)) }
            else { feedback("剪贴板里没有文本", "No text on the clipboard.") }
        default: input(.key(name))
        }
    }

    private func checkClipboard() {
        guard !probe, !clipboardBusy else { return }
        clipboardBusy = true
        let ticket = generation
        DispatchQueue.global(qos: .utility).async { [device, weak self] in
            let text = try? device.readClipboard()
            DispatchQueue.main.async {
                guard let self else { return }
                self.clipboardBusy = false
                guard self.generation == ticket, let text, text != self.lastClipboard else { return }
                defer { self.lastClipboard = text }
                guard self.lastClipboard != nil, !text.isEmpty else { return }
                let board = NSPasteboard.general
                board.clearContents()
                board.setString(text, forType: .string)
            }
        }
    }

    private func screenshot() {
        guard !takingShot, let image = currentFrame else { return }
        takingShot = true
        let ticket = generation
        DispatchQueue.global(qos: .userInitiated).async { [device, weak self] in
            let url: URL?
            if (try? device.privacyState()) == .ready,
               let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first {
                url = try? Self.saveShot(image, in: pictures.appendingPathComponent("uniscrcpy", isDirectory: true))
            } else { url = nil }
            DispatchQueue.main.async {
                guard let self else { return }
                self.takingShot = false
                guard self.generation == ticket, self.state == "streaming" else { return }
                if let url { self.window.overlay.showScreenshot(url) }
                else { self.feedback("未能截取手机画面", "Could not take a screenshot.") }
            }
        }
    }

    // Preserve the user's PNG beyond the thumbnail lifetime. Never put a phone identifier in its name.
    nonisolated static func saveShot(_ image: CGImage, in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Device.Failure.invalidResponse }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder), data.length > 0 else { throw Device.Failure.invalidResponse }
        let space = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let space, space < data.length + 1024 * 1024 { throw Device.Failure.resourceLimit }
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let url = directory.appendingPathComponent("screenshot-\(stamp)-\(UUID().uuidString.prefix(8)).png")
        try (data as Data).write(to: url, options: .withoutOverwriting)
        return url
    }
}
