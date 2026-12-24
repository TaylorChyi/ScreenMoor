import AppKit

// Glass owns the app delegate and runs JavaFX callbacks on the AppKit main thread.
@MainActor
private final class MirrorDock: NSObject {
    static let shared = MirrorDock()
    private weak var mirror: NSWindow?

    func setVisible(_ visible: Bool) {
        let centre = NotificationCenter.default
        centre.removeObserver(self)
        mirror = nil
        guard visible else {
            NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kCoreEventClass),
                andEventID: AEEventID(kAEReopenApplication))
            NSApp.setActivationPolicy(.accessory)
            return
        }
        // The desktop helper owns one stage. Ignore JavaFX popups and hidden stages.
        let windows = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
        mirror = windows.first { $0.title.hasSuffix("  ·  ScreenMoor") } ?? windows.first { $0.canBecomeKey }
        mirror?.titleVisibility = .hidden
        centre.addObserver(self, selector: #selector(activated), name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(reopen(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEReopenApplication))
        NSApp.setActivationPolicy(.regular)
    }

    @objc private func activated() {
        guard let mirror, NSApp.modalWindow == nil, mirror.attachedSheet == nil else { return }
        if mirror.isMiniaturized { mirror.deminiaturize(nil) }
        mirror.makeKeyAndOrderFront(nil)
    }

    @objc private func reopen(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard mirror != nil else { return }
        NSApp.unhide(nil)
        NSApp.activate()
        activated()
    }
}

@_cdecl("Java_com_uniscrcpy_ui_MirrorWindow_setDockVisible")
public func setDockVisible(_ environment: UnsafeRawPointer, _ type: UnsafeRawPointer, _ visible: UInt8) {
    MainActor.assumeIsolated { MirrorDock.shared.setVisible(visible != 0) }
}
