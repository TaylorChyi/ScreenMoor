import AppKit

// Glass owns the app delegate and runs JavaFX callbacks on the AppKit main thread.
@MainActor
private final class MirrorDock: NSObject {
    static let shared = MirrorDock()
    private weak var mirror: NSWindow?
    private weak var titleBackdrop: NSBox?

    func setVisible(_ visible: Bool) {
        let centre = NotificationCenter.default
        centre.removeObserver(self)
        titleBackdrop?.removeFromSuperview()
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
        // Extend the viewport once. Hover changes only the overlay, never the frame.
        if let mirror {
            mirror.styleMask.insert(.fullSizeContentView)
            // Keep phone status icons from showing through the translucent title.
            if let view = mirror.contentView, let layout = mirror.contentLayoutGuide as? NSLayoutGuide {
                let box = NSBox()
                box.boxType = .custom
                box.borderWidth = 0
                box.fillColor = .windowBackgroundColor
                box.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(box)
                NSLayoutConstraint.activate([
                    box.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    box.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    box.topAnchor.constraint(equalTo: view.topAnchor),
                    box.bottomAnchor.constraint(equalTo: layout.topAnchor)
                ])
                titleBackdrop = box
            }
            setTitleBarVisible(false)
        }
        centre.addObserver(self, selector: #selector(activated), name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(reopen(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEReopenApplication))
        NSApp.setActivationPolicy(.regular)
    }

    func setTitleBarVisible(_ visible: Bool) {
        guard let mirror else { return }
        titleBackdrop?.isHidden = !visible
        mirror.titlebarSeparatorStyle = visible ? .automatic : .none
        mirror.titlebarAppearsTransparent = !visible
        mirror.titleVisibility = visible ? .visible : .hidden
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            mirror.standardWindowButton(type)?.isHidden = !visible
        }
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

@_cdecl("Java_com_uniscrcpy_ui_MirrorWindow_setTitleBarVisible")
public func setTitleBarVisible(_ environment: UnsafeRawPointer, _ type: UnsafeRawPointer, _ visible: UInt8) {
    MainActor.assumeIsolated { MirrorDock.shared.setTitleBarVisible(visible != 0) }
}
