import AppKit
import QuartzCore

// Owns the native mirror chrome. Device I/O and frame decoding belong to the session.
@MainActor
final class NativeMirrorWindow: NSObject, NSWindowDelegate {
    let surface: MirrorSurface
    let overlay: NativeMirrorOverlay
    var onAction: ((String) -> Void)?
    var onSendText: ((String, @escaping @MainActor @Sendable (Bool) -> Void) -> Void)?
    var onClose: (() -> Void)?
    private var textComposer: NativeMirrorTextComposer?

    private(set) var window: NSWindow
    private let root: NativeMirrorRoot
    private let cover = NSVisualEffectView()
    private let coverIcon = NSImageView()
    private let coverTitle = NSTextField(labelWithString: "")
    private let coverHint = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let toolbar = NSVisualEffectView()
    private let grip = NativeMirrorGrip()
    private let tools = NSStackView()
    private let miniRestore = NSButton()
    private var buttons: [String: NSButton] = [:]
    private var eventMonitor: Any?
    private var hideTask: DispatchWorkItem?
    private var pendingClear = false
    private var hasPreview = false
    private var firstFit = false
    private var lastFitRatio = 0.0
    private var lastFitLandscape = false
    private var lastVideoSize = CGSize.zero
    private var savedFrameTask: DispatchWorkItem?
    private var applyingSavedFrame = false
    private var normalFrame: NSRect?
    private var wasPinned = false
    private var miniDragging = false
    private var miniDragStart = CGPoint.zero
    private var miniWindowStart = CGPoint.zero
    private var toolbarDragging = false
    private var isClosing = false
    private(set) var isMini = false
    private(set) var isPinned = false
    private(set) var isEnglish: Bool
    private(set) var isDark: Bool
    private let persistPlacement: Bool
    private(set) var state = "waiting"
    private var controlEnabled = true
    private var dock = Dock.top
    private var dockFraction = 0.5
    private var builtActions: [String] = []
    var toolbarPlacement: (side: String, fraction: Double) { (String(describing: dock), dockFraction) }
    var statusText: String { status.stringValue }
    var isMiniRestoreVisible: Bool { !miniRestore.isHidden }
    var isVisible: Bool { window.isVisible }

    private enum Dock { case top, right, bottom, left }

    init(dark: Bool, english: Bool, persistPlacement: Bool = true) {
        isDark = dark
        isEnglish = english
        self.persistPlacement = persistPlacement
        surface = MirrorSurface(frame: .zero)
        overlay = NativeMirrorOverlay(frame: .zero, english: english)
        root = NativeMirrorRoot(frame: NSRect(x: 0, y: 0, width: 412, height: 710))
        window = NSWindow(contentRect: root.frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        super.init()
        window.title = "ScreenMoor"
        window.acceptsMouseMovedEvents = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 278, height: 250)
        window.delegate = self
        root.owner = self
        root.wantsLayer = true
        window.contentView = root
        surface.wantsLayer = true
        root.addSubview(surface)
        overlay.wantsLayer = true
        root.addSubview(overlay)
        root.registerForDraggedTypes([.fileURL])

        cover.material = .underWindowBackground
        cover.blendingMode = .withinWindow
        cover.state = .active
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 18
        cover.layer?.masksToBounds = true
        coverIcon.imageScaling = .scaleProportionallyUpOrDown
        coverIcon.contentTintColor = .secondaryLabelColor
        coverTitle.alignment = .center
        coverTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        coverHint.alignment = .center
        coverHint.font = .systemFont(ofSize: 12)
        coverHint.textColor = .secondaryLabelColor
        cover.addSubview(coverIcon)
        cover.addSubview(coverTitle)
        cover.addSubview(coverHint)
        root.addSubview(cover)

        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        root.addSubview(status)

        toolbar.material = .hudWindow
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.appearance = NSAppearance(named: .darkAqua)
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        toolbar.layer?.cornerRadius = 16
        toolbar.layer?.masksToBounds = true
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.distribution = .fillEqually
        tools.spacing = 5
        toolbar.addSubview(tools)
        grip.owner = self
        toolbar.addSubview(grip)
        root.addSubview(toolbar)

        miniRestore.title = english ? "Restore" : "恢复"
        miniRestore.bezelStyle = .rounded
        miniRestore.isBordered = false
        miniRestore.wantsLayer = true
        miniRestore.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        miniRestore.layer?.cornerRadius = 10
        miniRestore.target = self
        miniRestore.action = #selector(restoreMini(_:))
        root.addSubview(miniRestore)
        miniRestore.isHidden = true
        styleMiniRestore()

        surface.onAction = { [weak self] action in
            guard let self else { return }
            if action == "zoomChanged" {
                self.setStatus(self.isEnglish ? "Local zoom · ⌘0 to reset" : "本地缩放 · ⌘0 还原")
            } else if action == "longPress" {
                self.setStatus(self.isEnglish ? "Long press · release to finish" : "正在长按手机，松开结束")
            } else {
                if self.controlEnabled && self.state == "streaming" && !self.pendingClear {
                    self.onAction?(action)
                }
            }
        }
        buildToolbar()
        setState("waiting")
        setDark(dark)
        root.needsLayout = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            if event.type == .keyDown, self?.handleShortcut(event) == true { return nil }
            if self?.handleMiniPointer(event) == true { return nil }
            self?.trackPointer(event)
            return event
        }
    }

    isolated deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        hideTask?.cancel()
    }

    // Connection-triggered presentation never activates this application.
    func show() {
        guard !isClosing else { return }
        if !window.isVisible { window.orderFront(nil) }
        if !isMini {
            setChromeVisible(true)
            if state == "streaming" && !pendingClear { scheduleChromeHide() }
        }
    }

    // Only an explicit user command should use this path.
    func focus() {
        guard !isClosing else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func close() { finishClose(closeWindow: true) }

    private func finishClose(closeWindow: Bool) {
        guard !isClosing else { return }
        isClosing = true
        hideTask?.cancel()
        hideTask = nil
        savedFrameTask?.cancel()
        if firstFit && !isMini { savePlacement() }
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        surface.cancelInput()
        textComposer?.dispose()
        textComposer = nil
        overlay.dispose()
        window.delegate = nil
        if closeWindow { window.close() }
        onClose?()
    }

    func windowWillClose(_ notification: Notification) { finishClose(closeWindow: false) }

    func windowDidResignKey(_ notification: Notification) {
        surface.cancelInput()
        miniDragging = false
        hideTask?.cancel()
        setChromeVisible(false)
        miniRestore.isHidden = true
    }

    func windowDidMove(_ notification: Notification) { schedulePlacementSave() }
    func windowDidResize(_ notification: Notification) { schedulePlacementSave() }

    func present(_ image: CGImage) {
        guard !isClosing else { return }
        let size = CGSize(width: image.width, height: image.height)
        if size != lastVideoSize { setVideoSize(width: image.width, height: image.height) }
        if state == "locked" || state == "protected" { return }
        surface.present(image)
        if pendingClear || state == "waiting" || state == "connecting" || state == "no_video" {
            state = "streaming"
            pendingClear = false
            hasPreview = false
            surface.blocked = isMini
            surface.isHidden = false
            cover.isHidden = true
            refreshControls()
            textComposer?.setAvailable(controlEnabled && state == "streaming" && !pendingClear)
            refreshStatusText()
            root.needsLayout = true
            if !isMini && hideTask == nil {
                let task = DispatchWorkItem { [weak self] in self?.setChromeVisible(false); self?.hideTask = nil }
                hideTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: task)
            }
        }
    }

    /// A current-session still may be shown while the video stream connects.
    /// It remains view-only until a real stream frame reaches present(_:).
    func presentPreview(_ image: CGImage) {
        guard !isClosing, state == "connecting" else { return }
        let size = CGSize(width: image.width, height: image.height)
        if size != lastVideoSize { setVideoSize(width: image.width, height: image.height) }
        surface.cancelInput()
        surface.blocked = true
        surface.present(image)
        surface.isHidden = false
        cover.isHidden = true
        hasPreview = true
        pendingClear = false
        hideTask?.cancel()
        hideTask = nil
        if !isMini { setChromeVisible(true) }
        overlay.clearScreenshot()
        refreshControls()
        refreshStatusText()
        root.needsLayout = true
    }

    func setState(_ value: String) {
        guard !isClosing else { return }
        let known: Set<String> = ["waiting", "connecting", "streaming", "locked", "protected", "no_video", "failed"]
        state = known.contains(value) ? value : "waiting"
        if state == "streaming" {
            // A fresh decoded and presented frame must clear a privacy cover.
            pendingClear = surface.isHidden || hasPreview
        } else {
            pendingClear = false
            hasPreview = false
            surface.cancelInput()
            surface.blocked = true
            surface.discardFrame()
            surface.isHidden = true
            cover.isHidden = false
            coverIcon.image = NSImage(systemSymbolName: state == "locked" ? "lock.fill" :
                state == "protected" ? "hand.raised.fill" : "iphone.gen3.radiowaves.left.and.right", accessibilityDescription: nil)
            refreshCoverText()
            overlay.clearScreenshot()
        }
        refreshControls()
        refreshStatusText()
        textComposer?.setAvailable(controlEnabled && state == "streaming" && !pendingClear)
        root.needsLayout = true
    }

    func setDark(_ dark: Bool) {
        isDark = dark
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        root.needsDisplay = true
    }

    func setEnglish(_ english: Bool) {
        isEnglish = english
        textComposer?.setEnglish(english)
        miniRestore.title = english ? "Restore" : "恢复"
        styleMiniRestore()
        refreshCoverText()
        buildToolbar()
        refreshStatusText()
        root.needsLayout = true
    }

    func setStatus(_ text: String) { status.stringValue = text }

    private var statistics: (fps: Int, decoded: Int, dropped: Int)?

    func setStatistics(fps: Int, decoded: Int, dropped: Int) {
        guard state == "streaming", !pendingClear else { return }
        statistics = (fps, decoded, dropped)
        refreshStatusText()
    }

    private func refreshStatusText() {
        let labels: [String: (String, String)] = [
            "waiting": ("USB · 等待手机", "USB · Waiting for phone"),
            "connecting": hasPreview ? ("USB · 预览 · 正在连接", "USB · Preview · Connecting") :
                ("USB · 正在连接", "USB · Connecting"),
            "streaming": pendingClear ? ("USB · 等待新画面", "USB · Waiting for a fresh frame") :
                ("USB · 投屏中", "USB · Streaming"),
            "locked": ("USB · 手机已锁定", "USB · Phone locked"),
            "protected": ("USB · 隐私画面已遮挡", "USB · Private screen hidden"),
            "no_video": ("USB · 暂无画面", "USB · No video"),
            "failed": ("USB · 连接失败", "USB · Connection failed")
        ]
        let pair = labels[state] ?? labels["waiting"]!
        status.stringValue = isEnglish ? pair.1 : pair.0
        if state != "streaming" || pendingClear { statistics = nil }
        if let sample = statistics {
            status.stringValue += isEnglish ?
                " · \(sample.fps) fps · \(sample.decoded) decoded · \(sample.dropped) dropped" :
                " · \(sample.fps) 帧/秒 · 解码 \(sample.decoded) · 丢帧 \(sample.dropped)"
        }
        status.toolTip = status.stringValue
    }

    func setControlEnabled(_ enabled: Bool) {
        controlEnabled = enabled
        textComposer?.setAvailable(enabled && state == "streaming" && !pendingClear)
        refreshControls()
    }

    func setVideoSize(width: Int, height: Int) {
        guard width > 0, height > 0, !isClosing else { return }
        lastVideoSize = CGSize(width: width, height: height)
        let wasFitted = firstFit
        let ratio = Double(width) / Double(height)
        let landscape = Self.landscape(for: ratio, previous: lastFitLandscape, fitted: firstFit)
        guard !firstFit || lastFitLandscape != landscape || abs(lastFitRatio - ratio) > 0.12 else { return }
        let restore = !firstFit || lastFitLandscape != landscape
        if firstFit && lastFitLandscape != landscape && !isMini { savePlacement() }
        firstFit = true
        lastFitRatio = ratio
        lastFitLandscape = landscape
        let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if isMini {
            normalFrame = Self.fitFrame(ratio: ratio, around: normalFrame ?? window.frame,
                                        in: visual, initial: false)
            resizeMini(in: visual)
            return
        }
        if restore && restorePlacement(landscape: landscape, ratio: ratio) { return }
        let next = Self.fitFrame(ratio: ratio, around: window.frame, in: visual, initial: !wasFitted)
        applyingSavedFrame = true
        window.setFrame(next, display: false, animate: window.isVisible)
        applyingSavedFrame = false
        root.needsLayout = true
    }

    static func landscape(for ratio: Double, previous: Bool, fitted: Bool) -> Bool {
        if fitted && (0.92...1.08).contains(ratio) { return previous }
        return ratio > 1
    }

    static func fitFrame(ratio: Double, around current: NSRect, in visible: NSRect,
                         initial: Bool) -> NSRect {
        let maxW = max(180, visible.width - 36)
        let maxH = max(160, visible.height - 36)
        let targetH = initial ? min(ratio > 1 ? 640 : 780, maxH) : min(current.height, maxH)
        var w = CGFloat(ratio) * max(1, targetH - 52) + 24
        var h = targetH
        if w > maxW { w = maxW; h = (w - 24) / CGFloat(ratio) + 52 }
        w = min(maxW, max(ratio > 1 ? 480 : 278, w))
        h = min(maxH, max(ratio > 1 ? 300 : 420, h))
        return clamped(NSRect(x: current.midX - w / 2, y: current.midY - h / 2,
                              width: w, height: h), in: visible)
    }

    private static func clamped(_ frame: NSRect, in visible: NSRect) -> NSRect {
        let w = min(frame.width, visible.width)
        let h = min(frame.height, visible.height)
        return NSRect(x: min(max(frame.minX, visible.minX), visible.maxX - w),
                      y: min(max(frame.minY, visible.minY), visible.maxY - h), width: w, height: h)
    }

    private func refreshCoverText() {
        let labels: [String: (String, String)] = isEnglish ? [
            "waiting": ("Waiting for device", "Connect and unlock your phone"),
            "connecting": ("Connecting", "Preparing the video stream"),
            "locked": ("Phone locked", "Unlock the phone to resume"),
            "protected": ("Private content", "Video is hidden until the screen is safe"),
            "no_video": ("No video", "Check the USB connection and phone"),
            "failed": ("Connection failed", "Reconnect the phone or try again")
        ] : [
            "waiting": ("等待设备", "连接手机并解锁"),
            "connecting": ("正在连接", "正在准备画面"),
            "locked": ("手机已锁定", "解锁后继续投屏"),
            "protected": ("隐私画面已遮挡", "离开受保护页面后恢复"),
            "no_video": ("暂无画面", "检查 USB 连接与手机状态"),
            "failed": ("连接失败", "重新连接手机后再试")
        ]
        let pair = labels[state] ?? labels["waiting"]!
        coverTitle.stringValue = pair.0
        coverHint.stringValue = pair.1
    }

    private func styleMiniRestore() {
        miniRestore.attributedTitle = NSAttributedString(string: miniRestore.title,
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                         .foregroundColor: NSColor.white])
    }

    private struct Tool {
        let action: String
        let symbol: String
        let zh: String
        let en: String
        let shortcut: String?
    }

    private let toolSpecs: [Tool] = [
        .init(action: "pin", symbol: "pin", zh: "窗口置顶", en: "Keep on top", shortcut: "⌘T"),
        .init(action: "screenshot", symbol: "camera", zh: "截图", en: "Screenshot", shortcut: "⇧⌘S"),
        .init(action: "rotate", symbol: "rotate.right", zh: "旋转", en: "Rotate", shortcut: "⌘R"),
        .init(action: "paste", symbol: "doc.on.clipboard", zh: "粘贴", en: "Paste", shortcut: "⌘V"),
        .init(action: "textInput", symbol: "keyboard", zh: "输入文本", en: "Type text", shortcut: "⌘I"),
        .init(action: "back", symbol: "chevron.backward", zh: "返回", en: "Back", shortcut: "⌘⌫"),
        .init(action: "home", symbol: "house", zh: "主页", en: "Home", shortcut: "⇧⌘H"),
        .init(action: "recent", symbol: "square.on.square", zh: "最近任务", en: "Recent apps", shortcut: "⇧⌘O"),
        .init(action: "mini", symbol: "pip.enter", zh: "迷你窗口", en: "Mini viewer", shortcut: "⇧⌘M"),
        .init(action: "menu", symbol: "ellipsis", zh: "更多", en: "More", shortcut: nil)
    ]

    private func buildToolbar(compact: Bool = false) {
        tools.arrangedSubviews.forEach { tools.removeArrangedSubview($0); $0.removeFromSuperview() }
        buttons.removeAll()
        let specs = compact ? toolSpecs.filter { ["pin", "screenshot", "back", "home", "recent", "menu"].contains($0.action) } : toolSpecs
        builtActions = specs.map(\.action)
        for spec in specs {
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
            button.bezelStyle = .texturedRounded
            button.isBordered = false
            button.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.toolTip = (isEnglish ? spec.en : spec.zh) + (spec.shortcut.map { "  \($0)" } ?? "")
            button.target = self
            button.action = #selector(toolPressed(_:))
            // Send a single navigation key on press, like the keyboard shortcut.
            // Other actions retain AppKit's release-to-confirm behaviour.
            if ["home", "back", "recent"].contains(spec.action) {
                button.sendAction(on: .leftMouseDown)
            }
            button.identifier = NSUserInterfaceItemIdentifier(spec.action)
            tools.addArrangedSubview(button)
            buttons[spec.action] = button
        }
        refreshControls()
    }

    private func refreshControls() {
        for (action, button) in buttons {
            button.isEnabled = ["pin", "mini", "menu"].contains(action) ||
                (controlEnabled && state == "streaming" && !pendingClear)
            if action == "pin" { button.contentTintColor = isPinned ? .systemGreen : .labelColor }
        }
    }

    @objc private func toolPressed(_ sender: NSButton) {
        guard let action = sender.identifier?.rawValue else { return }
        perform(action)
    }

    private func perform(_ action: String) {
        guard ["pin", "mini", "menu", "about", "close"].contains(action) ||
                (controlEnabled && state == "streaming" && !pendingClear) else { return }
        switch action {
        case "pin": togglePin()
        case "mini": toggleMini()
        case "menu": showMenu()
        case "about": showAbout()
        case "textInput": showTextInput()
        case "close": close()
        case "rotate": onAction?(lastFitRatio > 1 ? "vertical" : "horizontal")
        default: onAction?(action)
        }
    }

    private func togglePin() {
        guard !isMini else { return }
        isPinned.toggle()
        window.level = isPinned ? .floating : .normal
        refreshControls()
        setStatus(isEnglish ? (isPinned ? "Window stays on top" : "Window unpinned") :
            (isPinned ? "窗口已置顶" : "已取消置顶"))
    }

    func toggleMini() {
        if isMini { restoreFromMini() } else { enterMini() }
    }

    private func enterMini() {
        guard !isMini, firstFit else { return }
        normalFrame = window.frame
        wasPinned = isPinned
        isMini = true
        surface.cancelInput()
        surface.blocked = true
        window.level = .floating
        window.minSize = NSSize(width: 180, height: 160)
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let size = Self.miniSize(ratio: lastFitRatio, in: visible)
        let left = window.frame.midX < visible.midX
        let bottom = window.frame.midY < visible.midY
        let frame = NSRect(x: left ? visible.minX + 12 : visible.maxX - size.width - 12,
                           y: bottom ? visible.minY + 12 : visible.maxY - size.height - 12,
                           width: size.width, height: size.height)
        window.setFrame(Self.clamped(frame, in: visible), display: false, animate: window.isVisible)
        toolbar.isHidden = true
        setMiniHover(false)
        root.needsLayout = true
    }

    static func miniSize(ratio: Double, in visible: NSRect) -> NSSize {
        let maxW = min(340, visible.width * 0.42)
        let maxH = min(370, visible.height * 0.42)
        let height = min(maxH, maxW / CGFloat(ratio))
        return NSSize(width: max(180, min(maxW, height * CGFloat(ratio))),
                      height: max(160, height))
    }

    private func resizeMini(in visible: NSRect) {
        let size = Self.miniSize(ratio: lastFitRatio, in: visible)
        let previous = window.frame
        let left = previous.midX < visible.midX
        let bottom = previous.midY < visible.midY
        let next = NSRect(x: left ? visible.minX + 12 : visible.maxX - size.width - 12,
                          y: bottom ? visible.minY + 12 : visible.maxY - size.height - 12,
                          width: size.width, height: size.height)
        window.setFrame(Self.clamped(next, in: visible), display: false, animate: window.isVisible)
        root.needsLayout = true
    }

    private func restoreFromMini() {
        guard isMini else { return }
        isMini = false
        surface.blocked = state != "streaming"
        window.level = wasPinned ? .floating : .normal
        window.minSize = NSSize(width: 278, height: 250)
        if let normalFrame {
            let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? normalFrame
            window.setFrame(Self.clamped(normalFrame, in: visual), display: false, animate: window.isVisible)
        }
        miniRestore.isHidden = true
        setChromeVisible(true)
        scheduleChromeHide()
        root.needsLayout = true
    }

    @objc private func restoreMini(_ sender: Any?) { restoreFromMini() }

    private func showMenu() {
        let menu = NSMenu()
        let items: [(String, String, String, NSEvent.ModifierFlags)] = [
            ("pin", isPinned ? (isEnglish ? "Unpin" : "取消置顶") : (isEnglish ? "Keep on top" : "窗口置顶"), "t", [.command]),
            ("mini", isEnglish ? "Mini viewer" : "迷你窗口", "m", [.command, .shift]),
            ("screenshot", isEnglish ? "Screenshot" : "截图", "s", [.command, .shift]),
            ("rotate", isEnglish ? "Rotate" : "旋转", "r", [.command]),
            ("paste", isEnglish ? "Paste" : "粘贴", "v", [.command]),
            ("textInput", isEnglish ? "Type text" : "输入文本", "i", [.command]),
            ("volumeUp", isEnglish ? "Volume up" : "音量加", "+", [.command, .shift]),
            ("volumeDown", isEnglish ? "Volume down" : "音量减", "-", [.command]),
            ("power", isEnglish ? "Power" : "电源", "", []),
            ("back", isEnglish ? "Back" : "返回", "\u{8}", [.command]),
            ("home", isEnglish ? "Home" : "主页", "h", [.command, .shift]),
            ("recent", isEnglish ? "Recent apps" : "最近任务", "o", [.command, .shift]),
            ("about", isEnglish ? "About ScreenMoor" : "关于 ScreenMoor", "", []),
            ("close", isEnglish ? "Stop mirroring" : "结束投屏", "", [])
        ]
        for (action, label, key, modifiers) in items {
            let item = NSMenuItem(title: label, action: #selector(menuPressed(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.representedObject = action
            item.target = self
            item.isEnabled = ["pin", "mini", "about", "close"].contains(action) ||
                (controlEnabled && state == "streaming" && !pendingClear)
            menu.addItem(item)
            if action == "mini" || action == "recent" { menu.addItem(.separator()) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: toolbar.frame.midX, y: toolbar.frame.minY), in: root)
    }

    @objc private func menuPressed(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? String { perform(action) }
    }

    private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "ScreenMoor"
        alert.informativeText = isEnglish ?
            "Native macOS phone mirroring\n\nBased on taxiao213/uniscrcpy. See the bundled licence and third-party notices." :
            "macOS 原生手机投屏\n\n本应用仍基于 taxiao213/uniscrcpy，许可和第三方声明随应用附带。"
        alert.addButton(withTitle: isEnglish ? "OK" : "好")
        alert.beginSheetModal(for: window)
    }

    private func showTextInput() {
        guard controlEnabled && state == "streaming" && !pendingClear else { return }
        if textComposer == nil { textComposer = NativeMirrorTextComposer(english: isEnglish) }
        guard let composer = textComposer else { return }
        composer.setAvailable(true)
        composer.onSubmit = { [weak self] text, complete in
            guard let self, self.controlEnabled, self.state == "streaming", !self.pendingClear,
                  let send = self.onSendText else {
                complete(false)
                return
            }
            self.setStatus(self.isEnglish ? "Sending text…" : "正在发送文字…")
            send(text) { [weak self] success in
                let accepted = success && self?.state == "streaming" && self?.controlEnabled == true && self?.pendingClear == false
                if let self {
                    self.setStatus(accepted ?
                        (self.isEnglish ? "Text sent · \(text.count) characters" : "已发送 \(text.count) 个字符") :
                        (self.isEnglish ? "Could not send text" : "文字发送失败"))
                }
                complete(accepted)
            }
        }
        composer.show(asSheetOf: window)
    }

    private func setChromeVisible(_ visible: Bool) {
        toolbar.isHidden = !visible || isMini
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = !visible || isMini
        }
    }

    private func scheduleChromeHide() {
        hideTask?.cancel()
        hideTask = nil
        guard !hasPreview, state != "connecting" else { return }
        let task = DispatchWorkItem { [weak self] in
            self?.setChromeVisible(false)
            self?.hideTask = nil
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: task)
    }

    func hoverShouldReveal(at point: NSPoint) -> Bool {
        guard !isMini, root.bounds.contains(point) else { return false }
        let bounds = root.bounds
        if toolbar.frame.insetBy(dx: -12, dy: -12).contains(point) { return true }
        if point.y >= bounds.maxY - 48 { return true }
        switch dock {
        case .top: return point.y >= toolbar.frame.minY - 16 &&
            (toolbar.frame.minX - 18...toolbar.frame.maxX + 18).contains(point.x)
        case .bottom: return point.y <= bounds.minY + 18
        case .left: return point.x <= bounds.minX + 18
        case .right: return point.x >= bounds.maxX - 18
        }
    }

    private func trackPointer(_ event: NSEvent) {
        guard event.window === window, !isClosing else { return }
        let point = root.convert(event.locationInWindow, from: nil)
        if isMini {
            if event.type == .mouseMoved { setMiniHover(true) }
            return
        }
        if event.type == .leftMouseDragged { return }
        let reveal = hoverShouldReveal(at: point)
        hideTask?.cancel()
        hideTask = nil
        if reveal { setChromeVisible(true) }
        else { scheduleChromeHide() }
    }

    func setMiniHover(_ visible: Bool) {
        miniRestore.isHidden = !visible || !isMini
    }

    fileprivate func pointerExited() {
        if isMini { setMiniHover(false) }
        else { scheduleChromeHide() }
    }

    private func handleMiniPointer(_ event: NSEvent) -> Bool {
        guard isMini, event.window === window else { return false }
        let point = root.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            if !miniRestore.isHidden && miniRestore.frame.contains(point) { return false }
            if overlay.hitTest(point) != nil { return false }
            if event.clickCount >= 2 {
                miniDragging = false
                restoreFromMini()
                return true
            }
            miniDragging = true
            miniDragStart = window.convertPoint(toScreen: event.locationInWindow)
            miniWindowStart = window.frame.origin
            return true
        case .leftMouseDragged:
            guard miniDragging else { return false }
            let current = window.convertPoint(toScreen: event.locationInWindow)
            moveMini(to: CGPoint(x: miniWindowStart.x + current.x - miniDragStart.x,
                                 y: miniWindowStart.y + current.y - miniDragStart.y))
            return true
        case .leftMouseUp:
            guard miniDragging else { return false }
            miniDragging = false
            snapMiniToEdge()
            return true
        default: return false
        }
    }

    func moveMini(to origin: CGPoint) {
        guard isMini else { return }
        let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        window.setFrame(Self.clamped(NSRect(origin: origin, size: window.frame.size), in: visual), display: false)
    }

    func snapMiniToEdge() {
        guard isMini else { return }
        let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let frame = window.frame
        let x = frame.midX < visual.midX ? visual.minX + 12 : visual.maxX - frame.width - 12
        moveMini(to: CGPoint(x: x, y: frame.minY))
    }

    func beginToolbarDrag() { toolbarDragging = !isMini }

    func dragToolbar(to point: CGPoint) {
        guard toolbarDragging, !isMini else { return }
        let bounds = root.bounds
        let distances: [(Dock, CGFloat)] = [(.top, bounds.maxY - point.y),
                                           (.right, bounds.maxX - point.x),
                                           (.bottom, point.y - bounds.minY),
                                           (.left, point.x - bounds.minX)]
        guard let nearest = distances.min(by: { $0.1 < $1.1 }) else { return }
        dock = nearest.0
        dockFraction = dock == .top || dock == .bottom ?
            min(1, max(0, point.x / max(1, bounds.width))) :
            min(1, max(0, point.y / max(1, bounds.height)))
        setChromeVisible(true)
        root.needsLayout = true
    }

    func endToolbarDrag() {
        guard toolbarDragging else { return }
        toolbarDragging = false
        savePlacement()
        scheduleChromeHide()
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.window === window, window.isKeyWindow,
              event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        guard shouldHandleShortcut(for: window.firstResponder) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        let action: String?
        switch (key, shift) {
        case ("t", false): action = "pin"
        case ("r", false): action = "rotate"
        case ("v", false): action = "paste"
        case ("i", false): action = "textInput"
        case ("s", true): action = "screenshot"
        case ("m", true): action = "mini"
        case ("h", true): action = "home"
        case ("o", true): action = "recent"
        case ("-", false): action = "volumeDown"
        case ("=", true), ("+", true): action = "volumeUp"
        default: action = event.keyCode == 51 && !shift ? "back" : nil
        }
        guard let action else { return false }
        if ["pin", "mini"].contains(action) ||
            (controlEnabled && state == "streaming" && !pendingClear) { perform(action) }
        return true
    }

    func shouldHandleShortcut(for responder: NSResponder?) -> Bool {
        !(responder is NSTextView || responder is NSTextField)
    }

    private func schedulePlacementSave() {
        guard persistPlacement, firstFit, !isMini, !applyingSavedFrame, !window.isZoomed else { return }
        savedFrameTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.savePlacement() }
        savedFrameTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
    }

    private var placementKey: String { "NativeMirrorWindow." + (lastFitLandscape ? "landscape" : "portrait") }

    private func savePlacement() {
        guard persistPlacement, firstFit, !isMini, !applyingSavedFrame, !window.isZoomed, !window.styleMask.contains(.fullScreen) else { return }
        let frame = window.frame
        guard frame.width >= 180, frame.height >= 160 else { return }
        UserDefaults.standard.set([frame.minX, frame.minY, frame.width, frame.height], forKey: placementKey + ".frame")
        UserDefaults.standard.set(lastFitRatio, forKey: placementKey + ".ratio")
        UserDefaults.standard.set(String(describing: dock), forKey: placementKey + ".dock")
        UserDefaults.standard.set(dockFraction, forKey: placementKey + ".fraction")
    }

    private func restorePlacement(landscape: Bool, ratio: Double) -> Bool {
        guard persistPlacement else { return false }
        let key = "NativeMirrorWindow." + (landscape ? "landscape" : "portrait")
        guard let numbers = UserDefaults.standard.array(forKey: key + ".frame") as? [Double],
              numbers.count == 4, numbers.allSatisfy(\.isFinite), numbers[2] >= 180, numbers[3] >= 160 else { return false }
        let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var frame = NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let storedRatio = UserDefaults.standard.double(forKey: key + ".ratio")
        if storedRatio <= 0 || abs(storedRatio - ratio) > 0.12 {
            frame = Self.fitFrame(ratio: ratio, around: frame, in: visual, initial: false)
        }
        applyingSavedFrame = true
        window.setFrame(Self.clamped(frame, in: visual), display: false)
        applyingSavedFrame = false
        switch UserDefaults.standard.string(forKey: key + ".dock") {
        case "right": dock = .right
        case "bottom": dock = .bottom
        case "left": dock = .left
        default: dock = .top
        }
        let fraction = UserDefaults.standard.double(forKey: key + ".fraction")
        dockFraction = fraction.isFinite ? min(1, max(0, fraction)) : 0.5
        root.needsLayout = true
        return true
    }

    fileprivate func layout() {
        let bounds = root.bounds
        let inset: CGFloat = isMini ? 0 : 12
        let statusHeight: CGFloat = isMini ? 0 : 24
        let video = NSRect(x: inset, y: statusHeight + inset,
                           width: max(1, bounds.width - inset * 2),
                           height: max(1, bounds.height - statusHeight - inset * 2))
        surface.frame = video
        overlay.frame = video
        cover.frame = video
        cover.layer?.cornerRadius = isMini ? 0 : 18
        coverIcon.frame = NSRect(x: video.midX - 21 - video.minX, y: video.height / 2 + 13, width: 42, height: 42)
        coverTitle.frame = NSRect(x: 12, y: video.height / 2 - 19, width: max(1, video.width - 24), height: 28)
        coverHint.frame = NSRect(x: 12, y: video.height / 2 - 47, width: max(1, video.width - 24), height: 22)
        status.frame = NSRect(x: inset + 4, y: 3, width: max(1, bounds.width - inset * 2 - 8), height: 18)
        status.isHidden = isMini && !hasPreview
        status.wantsLayer = isMini && hasPreview
        status.layer?.backgroundColor = isMini && hasPreview ? NSColor.black.withAlphaComponent(0.72).cgColor : nil
        status.textColor = isMini && hasPreview ? .white : .secondaryLabelColor
        status.layer?.cornerRadius = isMini && hasPreview ? 5 : 0
        let horizontal = dock == .top || dock == .bottom
        let availableLength = horizontal ? bounds.width : bounds.height
        let compact = availableLength < 410
        let desired = (compact ? toolSpecs.filter { ["pin", "screenshot", "back", "home", "recent", "menu"].contains($0.action) } : toolSpecs).map(\.action)
        if desired != builtActions { buildToolbar(compact: compact) }
        tools.orientation = horizontal ? .horizontal : .vertical
        let count = CGFloat(builtActions.count)
        let length = count * 30 + (count - 1) * 5 + 30
        let size = horizontal ? NSSize(width: length, height: 46) : NSSize(width: 46, height: length)
        let x = horizontal ? min(max(10, bounds.width * dockFraction - size.width / 2), max(10, bounds.width - size.width - 10)) :
            (dock == .left ? 10 : max(10, bounds.width - size.width - 10))
        let y = horizontal ? (dock == .top ? max(10, bounds.height - size.height - 32) : 10) :
            min(max(10, bounds.height * dockFraction - size.height / 2), max(10, bounds.height - size.height - 10))
        toolbar.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        if horizontal {
            grip.frame = NSRect(x: 3, y: 8, width: 16, height: 30)
            tools.frame = NSRect(x: 22, y: 8, width: size.width - 30, height: 30)
        } else {
            grip.frame = NSRect(x: 8, y: size.height - 20, width: 30, height: 16)
            tools.frame = NSRect(x: 8, y: 8, width: 30, height: size.height - 30)
        }
        miniRestore.frame = NSRect(x: max(8, bounds.midX - 42), y: max(8, bounds.height - 40), width: 84, height: 29)
    }

    fileprivate func dragEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard controlEnabled, state == "streaming", !pendingClear else { return [] }
        return overlay.dragEntered(sender)
    }
    fileprivate func dragUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard controlEnabled, state == "streaming", !pendingClear else { return [] }
        return overlay.dragUpdated(sender)
    }
    fileprivate func dragExited(_ sender: NSDraggingInfo) { overlay.dragExited(sender) }
    fileprivate func performDrop(_ sender: NSDraggingInfo) -> Bool {
        guard controlEnabled, state == "streaming", !pendingClear else { return false }
        return overlay.performDrop(sender)
    }
}

@MainActor
final class NativeMirrorTextComposer: NSObject, NSTextViewDelegate {
    var onSubmit: ((String, @escaping @MainActor @Sendable (Bool) -> Void) -> Void)?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 450, height: 326),
                                styleMask: [.titled], backing: .buffered, defer: true)
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let feedback = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private let sendButton = NSButton()
    private let cancelButton = NSButton()
    private var english: Bool
    private var available = true
    private(set) var sending = false
    private var pendingID: UUID?
    var draft: String { textView.string }

    init(english: Bool) {
        self.english = english
        super.init()
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 350, height: 260)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 450, height: 326))
        panel.contentView = content
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.frame = NSRect(x: 22, y: 278, width: 400, height: 27)
        content.addSubview(title)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 22, y: 253, width: 400, height: 20)
        content.addSubview(hint)
        scroll.frame = NSRect(x: 22, y: 86, width: 406, height: 154)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        textView.frame = NSRect(x: 0, y: 0, width: 390, height: 150)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 8, height: 7)
        textView.font = .systemFont(ofSize: 14)
        textView.delegate = self
        scroll.documentView = textView
        content.addSubview(scroll)
        feedback.font = .systemFont(ofSize: 11)
        feedback.textColor = .secondaryLabelColor
        feedback.frame = NSRect(x: 22, y: 59, width: 405, height: 17)
        content.addSubview(feedback)
        cancelButton.frame = NSRect(x: 257, y: 16, width: 82, height: 30)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        content.addSubview(cancelButton)
        sendButton.frame = NSRect(x: 347, y: 16, width: 81, height: 30)
        sendButton.bezelStyle = .rounded
        sendButton.keyEquivalent = ""
        sendButton.target = self
        sendButton.action = #selector(sendPressed(_:))
        content.addSubview(sendButton)
        setEnglish(english)
    }

    func setEnglish(_ value: Bool) {
        english = value
        panel.title = "ScreenMoor"
        title.stringValue = value ? "Send text to phone" : "发送到手机"
        hint.stringValue = value ? "Tap a phone text field first. Return sends · Shift Return adds a line." :
            "先点按手机输入框。回车发送 · Shift 回车换行。"
        cancelButton.title = value ? "Cancel" : "取消"
        refreshSendButton()
    }

    func setAvailable(_ value: Bool) {
        available = value
        refreshSendButton()
    }

    func setDraft(_ value: String) {
        textView.string = value
        refreshSendButton()
    }

    func show(asSheetOf owner: NSWindow) {
        if panel.sheetParent === owner { return }
        owner.beginSheet(panel)
        panel.makeFirstResponder(textView)
    }

    func dispose() {
        onSubmit = nil
        pendingID = nil
        closeSheet()
    }

    private func closeSheet() {
        if let owner = panel.sheetParent { owner.endSheet(panel) }
        panel.orderOut(nil)
    }

    @objc private func cancelPressed(_ sender: Any?) { closeSheet() }
    @objc private func sendPressed(_ sender: Any?) { submit() }

    func textDidChange(_ notification: Notification) { refreshSendButton() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard NSStringFromSelector(selector) == "insertNewline:" else { return false }
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        return handleReturn(shift: shift, marked: textView.hasMarkedText())
    }

    @discardableResult
    func handleReturn(shift: Bool, marked: Bool) -> Bool {
        if shift || marked { return false }
        submit()
        return true
    }

    func submit() {
        guard !sending, available, !textView.hasMarkedText(), !draft.isEmpty,
              let onSubmit else { return }
        let sent = draft
        let id = UUID()
        pendingID = id
        sending = true
        feedback.stringValue = english ? "Sending…" : "正在发送…"
        refreshSendButton()
        onSubmit(sent) { [weak self] success in
            self?.complete(id: id, sent: sent, success: success)
        }
    }

    private func complete(id: UUID, sent: String, success: Bool) {
        guard pendingID == id else { return }
        pendingID = nil
        sending = false
        if success, draft.hasPrefix(sent) {
            textView.string = String(draft.dropFirst(sent.count))
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        }
        feedback.stringValue = success ?
            (english ? "Sent. You can continue typing." : "发送成功，可以继续输入。") :
            (english ? "Could not send. Your draft is kept." : "发送失败，草稿已保留。")
        refreshSendButton()
        if panel.sheetParent != nil { panel.makeFirstResponder(textView) }
    }

    private func refreshSendButton() {
        sendButton.title = sending ? (english ? "Sending…" : "发送中…") :
            (english ? "Send" : "发送")
        sendButton.isEnabled = available && !sending && !draft.isEmpty && !textView.hasMarkedText()
    }
}

@MainActor
private final class NativeMirrorRoot: NSView {
    weak var owner: NativeMirrorWindow?
    private var pointerTracking: NSTrackingArea?
    override var isFlipped: Bool { false }
    override func layout() { super.layout(); owner?.layout() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }
    override func mouseExited(with event: NSEvent) { owner?.pointerExited() }
    override func draw(_ dirtyRect: NSRect) {
        (owner?.isDark == true ? NSColor(calibratedWhite: 0.085, alpha: 1) :
            NSColor(calibratedWhite: 0.93, alpha: 1)).setFill()
        bounds.fill()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { owner?.dragEntered(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { owner?.dragUpdated(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { if let sender { owner?.dragExited(sender) } }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { owner?.performDrop(sender) ?? false }
}

@MainActor
private final class NativeMirrorGrip: NSView {
    weak var owner: NativeMirrorWindow?
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.6).setFill()
        let horizontal = bounds.height > bounds.width
        for index in 0..<3 {
            let x = horizontal ? bounds.midX - 1.5 : bounds.midX - 9 + CGFloat(index) * 7
            let y = horizontal ? bounds.midY - 9 + CGFloat(index) * 7 : bounds.midY - 1.5
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 3, height: 3)).fill()
        }
    }
    override func mouseDown(with event: NSEvent) { owner?.beginToolbarDrag() }
    override func mouseDragged(with event: NSEvent) {
        guard let owner else { return }
        let point = owner.window.contentView?.convert(event.locationInWindow, from: nil) ?? .zero
        owner.dragToolbar(to: point)
    }
    override func mouseUp(with event: NSEvent) { owner?.endToolbarDrag() }
}
