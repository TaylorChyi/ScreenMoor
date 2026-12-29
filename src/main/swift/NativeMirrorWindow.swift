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
    private let header = MirrorAccessory(.title)
    private let footer = MirrorAccessory(.status)
    private let toolbar = MirrorAccessory(.toolbar)
    private let titleLabel = NSTextField(labelWithString: "ScreenMoor")
    private var windowButtons: [MirrorWindowButton] = []
    private var revealed: Set<MirrorAccessory.Kind> = []
    private var draggingTitle = false
    private var showingMenu = false
    private var visibleDock = Dock.right
    private var panels: [MirrorAccessory] { [header, toolbar, footer] }
    var chromePanels: [NSPanel] { panels.filter { revealed.contains($0.kind) } }
    private let grip = NativeMirrorGrip()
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
    private var dock = Dock.right
    private var dockFraction = 0.5
    private var builtActions: [String] = []
    var toolbarPlacement: (side: String, fraction: Double) { (String(describing: dock), dockFraction) }
    var statusText: String { status.stringValue }
    var isMiniRestoreVisible: Bool { !miniRestore.isHidden }
    var isVisible: Bool { window.isVisible }

    enum Dock: String { case top, right, bottom, left }

    init(dark: Bool, english: Bool, persistPlacement: Bool = true) {
        isDark = dark
        isEnglish = english
        self.persistPlacement = persistPlacement
        surface = MirrorSurface(frame: .zero)
        overlay = NativeMirrorOverlay(frame: .zero, english: english)
        root = NativeMirrorRoot(frame: NSRect(x: 0, y: 0, width: 412, height: 710))
        window = MirrorPictureWindow(contentRect: root.frame,
                                     styleMask: [.borderless, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: true)
        super.init()
        window.title = "ScreenMoor"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.acceptsMouseMovedEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 278, height: 250)
        window.delegate = self
        root.owner = self
        root.wantsLayer = true
        root.layer?.cornerRadius = 14
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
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

        for panel in panels { panel.bar.owner = self }
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.alignment = .center
        header.bar.addSubview(titleLabel)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = MirrorWindowButton(kind: kind)
            button.target = self
            button.action = #selector(windowButtonPressed(_:))
            header.bar.addSubview(button)
            windowButtons.append(button)
        }
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        status.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        footer.bar.addSubview(status)
        grip.owner = self
        toolbar.bar.addSubview(grip)

        miniRestore.title = english ? "Restore" : "恢复"
        miniRestore.bezelStyle = .rounded
        miniRestore.isBordered = false
        miniRestore.target = self
        miniRestore.action = #selector(restoreMini(_:))
        header.bar.addSubview(miniRestore)
        miniRestore.isHidden = true
        styleWindowButtons()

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
        hideChrome()
        for panel in panels { panel.close() }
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
        hideChrome()
    }

    func windowWillMiniaturize(_ notification: Notification) { hideChrome() }
    func windowWillEnterFullScreen(_ notification: Notification) { hideChrome() }
    func windowWillExitFullScreen(_ notification: Notification) { hideChrome() }
    func windowDidChangeScreen(_ notification: Notification) { finishPlacement() }
    func windowDidEndLiveResize(_ notification: Notification) { finishPlacement() }
    func windowDidMove(_ notification: Notification) { finishPlacement() }

    private func finishPlacement() {
        root.needsLayout = true
        guard !applyingSavedFrame, window.isVisible, !window.inLiveResize,
              !window.styleMask.contains(.fullScreen), !window.isZoomed,
              let screen = window.screen?.visibleFrame else { return }
        let adjusted = placed(window.frame, in: screen)
        if adjusted != window.frame && screen.contains(window.frame) {
            applyingSavedFrame = true
            window.setFrame(adjusted, display: false)
            applyingSavedFrame = false
        }
        schedulePlacementSave()
    }

    func windowDidResize(_ notification: Notification) { root.needsLayout = true; schedulePlacementSave() }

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
        for panel in panels {
            panel.appearance = window.appearance
            panel.bar.needsDisplay = true
        }
        root.needsDisplay = true
    }

    func setEnglish(_ english: Bool) {
        isEnglish = english
        textComposer?.setEnglish(english)
        miniRestore.title = english ? "Restore" : "恢复"
        styleWindowButtons()
        refreshCoverText()
        buildToolbar()
        refreshStatusText()
        root.needsLayout = true
    }

    func setStatus(_ text: String) {
        status.stringValue = text
        status.toolTip = text
        if revealed.contains(.status) { root.needsLayout = true }
    }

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
        if revealed.contains(.status) { root.needsLayout = true }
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
        window.setFrame(placed(next, in: visual), display: false, animate: window.isVisible)
        applyingSavedFrame = false
        root.needsLayout = true
    }

    static func landscape(for ratio: Double, previous: Bool, fitted: Bool) -> Bool {
        if fitted && (0.92...1.08).contains(ratio) { return previous }
        return ratio > 1
    }

    static func fitFrame(ratio: Double, around current: NSRect, in visible: NSRect,
                         initial: Bool) -> NSRect {
        let maxW = max(180, visible.width - 60)
        let maxH = max(160, visible.height - 88)
        let targetH = initial ? min(ratio > 1 ? 640 : 780, maxH) : min(current.height, maxH)
        var w = CGFloat(ratio) * targetH
        var h = targetH
        if w > maxW { w = maxW; h = w / CGFloat(ratio) }
        w = min(maxW, max(ratio > 1 ? 480 : 278, w))
        h = min(maxH, max(ratio > 1 ? 300 : 420, h))
        return clamped(NSRect(x: current.midX - w / 2, y: current.midY - h / 2,
                              width: w, height: h), in: visible.insetBy(dx: 0, dy: 44))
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

    private func styleWindowButtons() {
        let labels = isEnglish ? ["Stop mirroring", "Minimise", "Full screen"] : ["结束投屏", "最小化", "全屏"]
        for (button, label) in zip(windowButtons, labels) {
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        miniRestore.font = .systemFont(ofSize: 12, weight: .semibold)
        miniRestore.contentTintColor = .labelColor
    }

    @objc private func windowButtonPressed(_ sender: MirrorWindowButton) {
        switch sender.kind {
        case .closeButton: close()
        case .miniaturizeButton: window.miniaturize(sender)
        case .zoomButton:
            if NSEvent.modifierFlags.contains(.option) { window.zoom(sender) }
            else { window.toggleFullScreen(sender) }
        default: break
        }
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
        buttons.values.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        let specs = compact ? toolSpecs.filter { ["pin", "screenshot", "back", "home", "recent", "menu"].contains($0.action) } : toolSpecs
        builtActions = specs.map(\.action)
        for spec in specs {
            let button = MirrorToolButton(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
            button.bezelStyle = .texturedRounded
            button.isBordered = false
            let label = isEnglish ? spec.en : spec.zh
            button.setAccessibilityLabel(label)
            button.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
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
            toolbar.bar.addSubview(button)
            buttons[spec.action] = button
        }
        refreshControls()
    }

    private func refreshControls() {
        for (action, button) in buttons {
            button.isEnabled = ["pin", "mini", "menu"].contains(action) ||
                (controlEnabled && state == "streaming" && !pendingClear)
            button.contentTintColor = action == "pin" && isPinned ? .systemGreen : .labelColor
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

    func togglePin() {
        guard !isMini else { return }
        isPinned.toggle()
        window.level = isPinned ? .floating : .normal
        for panel in panels { panel.level = window.level }
        refreshControls()
        setStatus(isEnglish ? (isPinned ? "Window stays on top" : "Window unpinned") :
            (isPinned ? "窗口已置顶" : "已取消置顶"))
    }

    func toggleMini() {
        if isMini { restoreFromMini() } else { enterMini() }
    }

    private func enterMini() {
        guard !isMini, firstFit else { return }
        hideChrome()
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
        window.setFrame(placed(frame, in: visible), display: false, animate: window.isVisible)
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
        window.setFrame(placed(next, in: visible), display: false, animate: window.isVisible)
        root.needsLayout = true
    }

    private func restoreFromMini() {
        guard isMini else { return }
        hideChrome()
        isMini = false
        surface.blocked = state != "streaming" || pendingClear
        window.level = wasPinned ? .floating : .normal
        window.minSize = NSSize(width: 278, height: 250)
        if let normalFrame {
            let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? normalFrame
            window.setFrame(placed(normalFrame, in: visual), display: false, animate: window.isVisible)
        }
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
        showingMenu = true
        defer { showingMenu = false; scheduleChromeHide() }
        let anchor = buttons["menu"] ?? toolbar.bar
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.midX, y: anchor.bounds.minY), in: anchor)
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

    // Keep only the currently requested edge visible. A child panel can
    // receive the pointer without activating the helper or taking text focus.
    private func reveal(_ kinds: Set<MirrorAccessory.Kind>) {
        hideTask?.cancel()
        hideTask = nil
        guard !isClosing, !window.isMiniaturized, window.attachedSheet == nil else { return }
        if revealed == kinds { return }
        revealed = kinds
        miniRestore.isHidden = !isMini || !kinds.contains(.title)
        layoutAccessories()
        for panel in panels {
            if kinds.contains(panel.kind) {
                if window.isVisible && panel.parent == nil {
                    panel.level = window.level
                    window.addChildWindow(panel, ordered: .above)
                    panel.orderFront(nil)
                }
            } else { panel.detach() }
        }
    }

    private func hideChrome() {
        hideTask?.cancel()
        hideTask = nil
        revealed.removeAll()
        toolbarDragging = false
        draggingTitle = false
        miniRestore.isHidden = true
        for panel in panels { panel.detach() }
    }

    private func scheduleChromeHide() {
        guard !revealed.isEmpty, hideTask == nil, !toolbarDragging, !draggingTitle, !showingMenu else { return }
        let task = DispatchWorkItem { [weak self] in self?.hideChrome() }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
    }

    private func edges(at point: CGPoint) -> Set<MirrorAccessory.Kind> {
        let bounds = root.bounds
        guard !isClosing, bounds.contains(point) else { return [] }
        if isMini { return hasPreview ? [.title, .status] : [.title] }
        let picture = surface.frame.isEmpty ? bounds : surface.frame
        var kinds = Set<MirrorAccessory.Kind>()
        if point.y >= picture.maxY - 18 { kinds.insert(.title) }
        if point.y <= picture.minY + 16 { kinds.insert(.status) }
        let atToolEdge = switch visibleDock {
        case .top: kinds.contains(.title)
        case .bottom: kinds.contains(.status)
        case .left: point.x <= picture.minX + 16
        case .right: point.x >= picture.maxX - 16
        }
        if atToolEdge { kinds.insert(.toolbar) }
        return kinds
    }

    func hoverShouldReveal(at point: NSPoint) -> Bool { !edges(at: point).isEmpty }

    func hover(at point: CGPoint) {
        guard !toolbarDragging, !draggingTitle, !showingMenu, !isClosing, !window.inLiveResize else { return }
        let kinds = edges(at: point)
        if kinds.isEmpty { scheduleChromeHide() }
        else { reveal(kinds) }
    }

    func enterAccessory() {
        hideTask?.cancel()
        hideTask = nil
    }

    func pointerExited() { scheduleChromeHide() }

    private func trackPointer(_ event: NSEvent) {
        guard event.type == .mouseMoved, !isClosing else { return }
        if event.window is MirrorAccessory, event.window?.parent === window { enterAccessory() }
    }

    func setMiniHover(_ visible: Bool) {
        guard isMini else { return }
        if visible { reveal(hasPreview ? [.title, .status] : [.title]) }
        else { hideChrome() }
    }

    fileprivate func titleDrag(_ active: Bool) {
        draggingTitle = active
        if active { enterAccessory() } else { scheduleChromeHide() }
    }

    private func handleMiniPointer(_ event: NSEvent) -> Bool {
        guard isMini, event.window === window else { return false }
        let point = root.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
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
        window.setFrame(placed(NSRect(origin: origin, size: window.frame.size), in: visual), display: false)
    }

    func snapMiniToEdge() {
        guard isMini else { return }
        let visual = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let frame = window.frame
        let x = frame.midX < visual.midX ? visual.minX + 12 : visual.maxX - frame.width - 12
        moveMini(to: CGPoint(x: x, y: frame.minY))
    }

    func beginToolbarDrag() {
        guard !isMini, !isClosing else { return }
        toolbarDragging = true
        reveal([.toolbar])
    }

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
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
    }

    func endToolbarDrag() {
        guard toolbarDragging else { return }
        toolbarDragging = false
        if !window.styleMask.contains(.fullScreen), !window.isZoomed,
           let visible = window.screen?.visibleFrame {
            window.setFrame(placed(window.frame, in: visible), display: false)
        }
        root.layoutSubtreeIfNeeded()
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
        case ("w", false): window.performClose(nil); return true
        case ("m", false): window.performMiniaturize(nil); return true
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
        dock = UserDefaults.standard.string(forKey: key + ".dock").flatMap(Dock.init(rawValue:)) ?? .right
        applyingSavedFrame = true
        window.setFrame(placed(frame, in: visual), display: false)
        applyingSavedFrame = false
        let fraction = UserDefaults.standard.double(forKey: key + ".fraction")
        dockFraction = fraction.isFinite ? min(1, max(0, fraction)) : 0.5
        root.needsLayout = true
        return true
    }

    // Leave space on the desktop for the detached controls. Only resizing or
    // moving the window can change this geometry, never pointer movement.
    private func placed(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let space = Self.availableSpace(screen: screen, dock: dock, mini: isMini)
        var area = space
        if !isMini && (dock == .left || dock == .right) && frame.width <= screen.width - 50 {
            // A side toolbar can switch sides without moving the window.
            let left = frame.minX - screen.minX
            let right = screen.maxX - frame.maxX
            if left >= 50 || right >= 50 {
                area.origin.x = screen.minX
                area.size.width = screen.width
            }
        }
        return Self.clamped(frame, in: area)
    }

    fileprivate func moveByTitle(to origin: NSPoint) {
        var proposal = CGRect(origin: origin, size: window.frame.size)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: proposal.midX, y: proposal.midY)) }) {
            let space = Self.availableSpace(screen: screen.visibleFrame, dock: dock, mini: isMini)
            proposal.origin.y = min(max(space.minY, proposal.minY), space.maxY - proposal.height)
        }
        window.setFrameOrigin(proposal.origin)
    }

    fileprivate func layout() {
        let bounds = root.bounds
        let frame = window.convertToScreen(root.convert(bounds, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? frame.insetBy(dx: -100, dy: -100)
        let arrangement = Self.arrangement(frame: frame, screen: visible, dock: dock, mini: isMini)
        visibleDock = arrangement.edge
        let fillsScreen = window.styleMask.contains(.fullScreen) || window.isZoomed
        let video = fillsScreen ? arrangement.picture.offsetBy(dx: -frame.minX, dy: -frame.minY) : bounds
        surface.frame = video
        overlay.frame = video
        cover.frame = video
        coverIcon.frame = NSRect(x: video.width / 2 - 21, y: video.height / 2 + 13, width: 42, height: 42)
        coverTitle.frame = NSRect(x: 12, y: video.height / 2 - 19, width: max(1, video.width - 24), height: 28)
        coverHint.frame = NSRect(x: 12, y: video.height / 2 - 47, width: max(1, video.width - 24), height: 22)
        layoutAccessories()
    }

    // Keep the picture stable across hover transitions. At a screen edge
    // borrow space from the opposite side first. In full screen the panels
    // have to share the display, so fit the video between their outer rails.
    static func arrangement(frame: CGRect, screen: CGRect, dock: Dock, mini: Bool) -> (picture: CGRect, edge: Dock) {
        var edge = dock
        let spaceRight = screen.maxX - frame.maxX
        let spaceLeft = frame.minX - screen.minX
        if dock == .right && spaceRight < 50 && spaceLeft >= 50 { edge = .left }
        if dock == .left && spaceLeft < 50 && spaceRight >= 50 { edge = .right }
        let area = availableSpace(screen: screen, dock: edge, mini: mini)
        let picture = area.intersection(frame)
        guard picture.width > 120, picture.height > 110 else { return (frame, edge) }
        return (picture, edge)
    }

    private static func availableSpace(screen: CGRect, dock: Dock, mini: Bool) -> CGRect {
        var area = screen
        area.origin.y += 34
        area.size.height -= 74
        if !mini {
            switch dock {
            case .top: area.size.height -= 50
            case .bottom: area.origin.y += 50; area.size.height -= 50
            case .left: area.origin.x += 50; area.size.width -= 50
            case .right: area.size.width -= 50
            }
        }
        return area
    }

    private func layoutAccessories() {
        guard !isClosing, !surface.frame.isEmpty else { return }
        let picture = window.convertToScreen(root.convert(surface.frame, to: nil))
        let width = min(picture.width, isMini ? 92 : 320)
        header.place(NSRect(x: picture.midX - width / 2, y: picture.maxY + 6, width: width, height: 34))
        titleLabel.isHidden = isMini
        titleLabel.frame = NSRect(x: 0, y: 8, width: width, height: 18)
        miniRestore.frame = header.bar.bounds
        for (index, button) in windowButtons.enumerated() {
            button.isHidden = isMini
            button.setFrameOrigin(NSPoint(x: 9 + CGFloat(index * 20), y: 7))
        }
        let statusWidth = min(max(128, ceil(status.intrinsicContentSize.width) + 28),
                              (window.screen ?? NSScreen.main)?.visibleFrame.width ?? picture.width)
        let statusRect = NSRect(x: picture.midX - statusWidth / 2, y: picture.minY - 34, width: statusWidth, height: 28)
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame
        var statusFrame = statusRect
        if let screen { statusFrame.origin.x = Self.clamped(statusRect, in: screen).minX }
        footer.place(statusFrame)
        status.frame = NSRect(x: 12, y: 6, width: statusWidth - 24, height: 16)
        guard !isMini else { return }
        let horizontal = visibleDock == .top || visibleDock == .bottom
        let available = horizontal ? picture.width : picture.height
        let compact = available < 380
        if compact != (builtActions.count < toolSpecs.count) { buildToolbar(compact: compact) }
        let length = CGFloat(builtActions.count * 35 + 24)
        let offset = max(0, min(available - length, available * dockFraction - length / 2))
        let x = horizontal ? picture.minX + offset : visibleDock == .left ? picture.minX - 50 : picture.maxX + 6
        let y = !horizontal ? picture.minY + offset : visibleDock == .top ? picture.maxY + 46 : picture.minY - 84
        var barFrame = NSRect(x: x, y: y, width: horizontal ? length : 44, height: horizontal ? 44 : length)
        if let screen {
            let constrained = Self.clamped(barFrame, in: screen)
            if horizontal { barFrame.origin.x = constrained.minX }
            else { barFrame.origin.y = constrained.minY }
        }
        toolbar.place(barFrame)
        grip.frame = horizontal ? NSRect(x: 3, y: 7, width: 16, height: 30) :
            NSRect(x: 7, y: length - 19, width: 30, height: 16)
        for (index, action) in builtActions.enumerated() {
            let offset = CGFloat(21 + 35 * index)
            buttons[action]?.frame = horizontal ? NSRect(x: offset, y: 6, width: 32, height: 32) :
                NSRect(x: 6, y: length - offset - 32, width: 32, height: 32)
        }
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
            options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }
    override func mouseEntered(with event: NSEvent) { owner?.hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { owner?.hover(at: convert(event.locationInWindow, from: nil)) }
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
        NSColor.secondaryLabelColor.setFill()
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
        guard let window = event.window else { return }
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        let point = owner.window.convertPoint(fromScreen: screen)
        owner.dragToolbar(to: point)
    }
    override func mouseUp(with event: NSEvent) {
        owner?.endToolbarDrag()
        if window?.contentView?.bounds.contains(event.locationInWindow) == true { owner?.enterAccessory() }
    }
}

// A borderless picture window leaves the first row of phone pixels interactive.
@MainActor private final class MirrorPictureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performClose(_ sender: Any?) {
        if attachedSheet == nil { close() }
    }
    override func performMiniaturize(_ sender: Any?) {
        if attachedSheet == nil { miniaturize(sender) }
    }
}

@MainActor private final class MirrorAccessory: NSPanel {
    enum Kind: String { case title, toolbar, status }
    let kind: Kind
    let bar = MirrorBar()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(_ kind: Kind) {
        self.kind = kind
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        identifier = .init(kind.rawValue)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = bar
    }

    func place(_ rect: NSRect) {
        if frame != rect { setFrame(rect, display: isVisible) }
    }

    func detach() {
        parent?.removeChildWindow(self)
        if isVisible { orderOut(nil) }
    }
}

@MainActor private final class MirrorBar: NSView {
    weak var owner: NativeMirrorWindow?
    private var grab: NSPoint?
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { owner?.enterAccessory() }
    override func mouseExited(with event: NSEvent) { owner?.pointerExited() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit is NSTextField ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner, let panel = window as? MirrorAccessory, panel.kind == .title else { return }
        if event.clickCount == 2 { owner.window.zoom(nil); return }
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        grab = NSPoint(x: point.x - owner.window.frame.minX, y: point.y - owner.window.frame.minY)
        owner.titleDrag(true)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let owner, let grab, let point = window?.convertPoint(toScreen: event.locationInWindow),
              !owner.window.styleMask.contains(.fullScreen) else { return }
        owner.moveByTitle(to: NSPoint(x: point.x - grab.x, y: point.y - grab.y))
    }
    override func mouseUp(with event: NSEvent) {
        guard grab != nil else { return }
        grab = nil
        owner?.titleDrag(false)
        if bounds.contains(event.locationInWindow) { owner?.enterAccessory() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius = min(bounds.width, bounds.height) / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor(calibratedWhite: dark ? 0.155 : 0.985, alpha: 0.97).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(dark ? 0.17 : 0.13).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

@MainActor private final class MirrorToolButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovering && isEnabled {
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        super.draw(dirtyRect)
    }
}

// A non-key panel always dims standard window widgets. Keep their colours
// and provide the same three actions without ever making the panel key.
@MainActor private final class MirrorWindowButton: NSButton {
    let kind: NSWindow.ButtonType
    private var hovering = false { didSet { needsDisplay = true } }

    init(kind: NSWindow.ButtonType) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        isBordered = false
        title = ""
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        let colour: NSColor = switch kind {
        case .closeButton: .systemRed
        case .miniaturizeButton: .systemYellow
        default: .systemGreen
        }
        colour.withAlphaComponent(isHighlighted ? 0.65 : 1).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 3.5, dy: 3.5)).fill()
        guard hovering || isHighlighted else { return }
        let glyph = kind == .closeButton ? "xmark" : kind == .miniaturizeButton ? "minus" : "plus"
        let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .bold))
        symbol?.draw(in: bounds.insetBy(dx: 6, dy: 6))
    }
}
