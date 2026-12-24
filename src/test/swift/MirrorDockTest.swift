import AppKit

// Record activation requests without presenting a real window or entering the Dock.
@MainActor final class ProbeApp: NSApplication {
    var requests = [NSApplication.ActivationPolicy]()
    var stages = [NSWindow]()
    override var windows: [NSWindow] { stages }
    override func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        requests.append(policy)
        return true
    }
    func prohibit() { _ = super.setActivationPolicy(.prohibited) }
}
@MainActor final class ProbeWindow: NSWindow {
    var fronts = 0
    var mini = true
    override var isVisible: Bool { true }
    override var isMiniaturized: Bool { mini }
    override func deminiaturize(_ sender: Any?) { mini = false }
    override func makeKeyAndOrderFront(_ sender: Any?) { fronts += 1 }
}
@main enum Test {
    @MainActor static func main() {
        let app = ProbeApp.shared as! ProbeApp
        app.prohibit()
        let window = ProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 412, height: 710),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = "Demo  ·  ScreenMoor"
        app.stages = [window]
        let ptr = UnsafeRawPointer(Unmanaged.passUnretained(app).toOpaque())
        setDockVisible(ptr, ptr, 1)
        precondition(window.styleMask.contains(.fullSizeContentView))
        let backdrop = window.contentView!.subviews.compactMap { $0 as? NSBox }.first!
        let frame = window.frame
        let viewport = window.contentView!.bounds
        for i in 0...100 {
            let visible = i % 2 == 1
            if i > 0 { setTitleBarVisible(ptr, ptr, visible ? 1 : 0) }
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(backdrop.isHidden == !visible)
            if visible { precondition(backdrop.frame.height > 0 && backdrop.frame.width == viewport.width) }
            precondition(window.titleVisibility == (visible ? .visible : .hidden))
            precondition(window.titlebarAppearsTransparent == !visible)
            precondition(window.frame == frame && window.contentView!.bounds == viewport)
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                precondition(window.standardWindowButton(button)?.isHidden == !visible)
            }
        }
        precondition(app.requests.last == .regular && window.fronts == 0)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        precondition(window.fronts == 1 && !window.mini)
        setDockVisible(ptr, ptr, 0)
        precondition(backdrop.superview == nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        precondition(window.fronts == 1 && app.requests.last == .accessory)
        print("PASS: dock registration, activation, unminimise, detach")
    }
}
