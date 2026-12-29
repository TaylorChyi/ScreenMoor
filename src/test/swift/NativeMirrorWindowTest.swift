import AppKit

@main
@MainActor
struct NativeMirrorWindowTest {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkTextComposer()
        try checkChromeLogic()
        try checkExternalPanels()
        try checkConnectingPreview()
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "target/native-mirror-window-test")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try capture(name: "zh-portrait", dark: true, english: false,
                    state: "streaming", size: CGSize(width: 320, height: 680), output: output)
        try capture(name: "en-landscape", dark: false, english: true,
                    state: "streaming", size: CGSize(width: 680, height: 320), output: output)
        try capture(name: "zh-locked", dark: true, english: false,
                    state: "locked", size: CGSize(width: 320, height: 680), output: output)
        try capture(name: "en-protected", dark: false, english: true,
                    state: "protected", size: CGSize(width: 320, height: 680), output: output)
        try capture(name: "zh-mini", dark: true, english: false,
                    state: "mini", size: CGSize(width: 320, height: 680), output: output)
        try capture(name: "zh-compatibility", dark: true, english: false,
                    state: "snapshot", size: CGSize(width: 320, height: 680), output: output)
        try capture(name: "en-compatibility", dark: false, english: true,
                    state: "snapshot", size: CGSize(width: 680, height: 320), output: output)
        try formFactorTransitions(output: output)
        print("NativeMirrorWindowTest passed, 7 offscreen AppKit captures and form-factor transitions")
    }

    private static func checkTextComposer() {
        let composer = NativeMirrorTextComposer(english: false)
        var requests: [String] = []
        var completion: (@MainActor @Sendable (Bool) -> Void)?
        composer.onSubmit = { text, done in requests.append(text); completion = done }
        composer.setDraft("你好\n世界")
        precondition(!composer.handleReturn(shift: true, marked: false), "Shift Return must remain a newline")
        precondition(!composer.handleReturn(shift: false, marked: true), "IME preedit must not send")
        precondition(requests.isEmpty)
        precondition(composer.handleReturn(shift: false, marked: false), "Return sends committed text")
        precondition(requests == ["你好\n世界"] && composer.sending)
        composer.submit()
        precondition(requests.count == 1, "pending send must not duplicate")
        composer.setDraft("你好\n世界，继续写")
        completion?(false)
        precondition(!composer.sending && composer.draft == "你好\n世界，继续写", "failed send keeps draft")
        composer.submit()
        precondition(requests.count == 2)
        composer.setDraft("你好\n世界，继续写\n新增一行")
        completion?(true)
        precondition(composer.draft == "\n新增一行", "successful send removes only the sent prefix")
        composer.setAvailable(false)
        composer.submit()
        precondition(requests.count == 2, "disconnected composer must not send")
        composer.dispose()
    }

    private static func formFactorTransitions(output: URL) throws {
        precondition(NativeMirrorWindow.landscape(for: 1.02, previous: false, fitted: true) == false)
        precondition(NativeMirrorWindow.landscape(for: 0.98, previous: true, fitted: true) == true)
        precondition(NativeMirrorWindow.landscape(for: 1.15, previous: false, fitted: true) == true)
        let visual = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let compact = NativeMirrorWindow.miniSize(ratio: 1, in: visual)
        precondition(abs(compact.width - compact.height) < 1)
        let portrait = NativeMirrorWindow.miniSize(ratio: 0.48, in: visual)
        precondition(portrait.height > portrait.width)
        let wide = NativeMirrorWindow.miniSize(ratio: 2, in: visual)
        precondition(wide.width > wide.height)
        let old = NSRect(x: 180, y: 70, width: 320, height: 780)
        let folded = NativeMirrorWindow.fitFrame(ratio: 0.95, around: old, in: visual, initial: false)
        precondition(folded.width > old.width && folded.maxX <= visual.maxX)

        let mirror = NativeMirrorWindow(dark: true, english: false, persistPlacement: false)
        mirror.setVideoSize(width: 480, height: 1000)
        mirror.toggleMini()
        precondition(mirror.isMini)
        let before = mirror.window.frame
        mirror.setVideoSize(width: 1000, height: 1000)
        let square = mirror.window.frame
        precondition(square.width > before.width, "square mini should resize while mirroring")
        mirror.toggleMini()
        precondition(!mirror.isMini && mirror.window.frame.width > old.width,
                     "restored window should use the new phone shape")
        mirror.close()
    }

    private static func capture(name: String, dark: Bool, english: Bool,
                                state: String, size: CGSize, output: URL) throws {
        let mirror = NativeMirrorWindow(dark: dark, english: english, persistPlacement: false)
        var forwarded: [String] = []
        mirror.onAction = { forwarded.append($0) }
        mirror.setControlEnabled(true)
        mirror.setState("connecting")
        mirror.setStatus(english ? "USB · Connecting" : "USB · 正在连接")
        let image = try sampleImage(width: Int(size.width), height: Int(size.height), english: english)
        mirror.present(image)
        if state == "locked" || state == "protected" {
            mirror.setState(state)
            mirror.setStatus(english ? "USB · Private screen" : "USB · 手机已锁定")
            precondition(mirror.surface.blocked && mirror.surface.isHidden)
            mirror.setState("streaming")
            precondition(mirror.surface.blocked && mirror.surface.isHidden,
                         "privacy cover must wait for a new presented frame")
            mirror.setState(state)
        } else {
            mirror.setState("streaming")
            mirror.present(image)
            precondition(!mirror.surface.blocked)
        }
        if state == "snapshot" { mirror.overlay.showCompatibility() }
        if state == "mini" {
            // Test the same action as the toolbar without sending UI events.
            mirror.setVideoSize(width: Int(size.width), height: Int(size.height))
            mirror.toggleMini()
            precondition(mirror.isMini && mirror.surface.blocked)
            mirror.setMiniHover(true)
            precondition(mirror.isMiniRestoreVisible)
        }
        precondition(!mirror.isVisible && forwarded.isEmpty)
        guard let view = mirror.window.contentView else { fatalError("missing native content") }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("offscreen bitmap") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG encoding") }
        try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        mirror.close()
    }

    private static func checkChromeLogic() throws {
        let mirror = NativeMirrorWindow(dark: true, english: false, persistPlacement: false)
        let image = try sampleImage(width: 320, height: 680, english: false)
        mirror.setState("connecting")
        precondition(mirror.statusText.contains("正在连接"))
        mirror.setState("locked")
        precondition(mirror.statusText.contains("锁定"))
        mirror.setState("streaming")
        precondition(mirror.statusText.contains("等待新画面") && mirror.surface.blocked)
        mirror.present(image)
        precondition(mirror.statusText.contains("投屏中") && !mirror.surface.blocked)
        mirror.setStatistics(fps: 24, decoded: 72, dropped: 3)
        precondition(mirror.statusText.contains("解码 72") && mirror.statusText.contains("丢帧 3"))
        precondition(!mirror.shouldHandleShortcut(for: NSTextField()))
        precondition(!mirror.shouldHandleShortcut(for: NSTextView()))
        precondition(mirror.shouldHandleShortcut(for: mirror.surface))
        let rect = mirror.window.contentView!.bounds
        let top = CGPoint(x: rect.midX, y: rect.maxY - 3)
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let before = mirror.toolbarPlacement
        precondition(mirror.hoverShouldReveal(at: top))
        precondition(!mirror.hoverShouldReveal(at: centre))
        precondition(mirror.toolbarPlacement.side == before.side && mirror.toolbarPlacement.fraction == before.fraction,
                     "hover must not move the toolbar")
        mirror.beginToolbarDrag()
        mirror.dragToolbar(to: CGPoint(x: rect.maxX - 2, y: rect.midY))
        mirror.endToolbarDrag()
        precondition(mirror.toolbarPlacement.side == "right")
        precondition(abs(mirror.toolbarPlacement.fraction - 0.5) < 0.1)
        mirror.toggleMini()
        precondition(mirror.isMini && !mirror.isMiniRestoreVisible)
        let visual = (mirror.window.screen ?? NSScreen.main)?.visibleFrame ?? rect
        mirror.moveMini(to: CGPoint(x: visual.maxX - 120, y: visual.midY))
        mirror.snapMiniToEdge()
        precondition(abs(mirror.window.frame.maxX - (visual.maxX - 12)) < 2)
        mirror.setMiniHover(true)
        precondition(mirror.isMiniRestoreVisible)
        mirror.setMiniHover(false)
        precondition(!mirror.isMiniRestoreVisible)
        mirror.toggleMini()
        precondition(!mirror.isMini)
        mirror.close()
    }

    private static func checkExternalPanels() throws {
        let mirror = NativeMirrorWindow(dark: true, english: false, persistPlacement: false)
        let root = mirror.window.contentView!
        let screen = (mirror.window.screen ?? NSScreen.main)!.visibleFrame
        mirror.present(try sampleImage(width: 320, height: 680, english: false))
        var actions: [String] = []
        mirror.onAction = { actions.append($0) }
        let window = mirror.window
        precondition(window.canBecomeMain && window.canBecomeKey && !window.styleMask.contains(.titled))
        func visible() -> Set<String> { Set(mirror.chromePanels.map { $0.identifier!.rawValue }) }
        func check(_ point: CGPoint, _ names: Set<String>) {
            let before = mirror.surface.frame
            mirror.hover(at: point)
            root.layoutSubtreeIfNeeded()
            precondition(visible() == names, "only the hovered edges should appear")
            precondition(mirror.surface.frame == before && mirror.overlay.frame == before)
            precondition(root.hitTest(point) === mirror.surface, "hover targets must not intercept phone touches")
            for panel in mirror.chromePanels {
                precondition(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isVisible)
                precondition(!window.frame.intersects(panel.frame), "outside the whole picture window")
                precondition(screen.contains(panel.frame), "control must fit on screen")
                let views = descendants(of: panel.contentView!)
                for button in views.compactMap({ $0 as? NSButton }) where !button.isHidden {
                    precondition(button.superview!.bounds.contains(button.frame), "visible button clipped")
                    let centre = NSPoint(x: button.frame.midX, y: button.frame.midY)
                    precondition(panel.contentView!.hitTest(centre) === button, "unreachable panel button")
                }
            }
            if mirror.chromePanels.count == 2 {
                precondition(!mirror.chromePanels[0].frame.intersects(mirror.chromePanels[1].frame))
            }
        }
        for size in [NSSize(width: 330, height: 480), NSSize(width: 520, height: 280)] {
            window.setFrame(NSRect(x: screen.midX - size.width/2, y: screen.midY - size.height/2,
                                   width: size.width, height: size.height), display: false)
            root.layoutSubtreeIfNeeded()
            let b = root.bounds
            precondition(mirror.surface.frame == b && mirror.overlay.frame == b, "no title, border or status inset")
            precondition(!descendants(of: root).contains { $0.identifier?.rawValue == "home" })
            let top = CGPoint(x: b.midX, y: b.maxY - 8)
            let bottom = CGPoint(x: b.midX, y: b.minY + 8)
            let left = CGPoint(x: b.minX + 8, y: b.midY)
            let right = CGPoint(x: b.maxX - 8, y: b.midY)
            check(top, ["title"])
            precondition(mirror.chromePanels.first!.frame.minY > window.frame.maxY)
            check(bottom, ["status"])
            precondition(mirror.chromePanels.first!.frame.maxY < window.frame.minY)
            check(right, ["toolbar"])
            precondition(mirror.chromePanels.first!.frame.minX > window.frame.maxX)
            let buttons = descendants(of: mirror.chromePanels.first!.contentView!).compactMap { $0 as? NSButton }
            let home = buttons.first { $0.identifier?.rawValue == "home" }!
            let press = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: b.midX, y: b.midY),
                                           modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1)!
            precondition(!window.isKeyWindow && mirror.surface.acceptsFirstMouse(for: press))
            precondition(home.acceptsFirstMouse(for: press), "Home must work without activating the panel")
            actions.removeAll()
            _ = home.sendAction(home.action!, to: home.target)
            precondition(actions == ["home"], "toolbar dispatch must still target the mirror")
            for (point, side, others) in [(left, "left", []), (top, "top", ["title"]),
                                          (bottom, "bottom", ["status"]), (right, "right", [])] {
                mirror.beginToolbarDrag()
                mirror.dragToolbar(to: point)
                mirror.endToolbarDrag()
                check(point, Set(others + ["toolbar"]))
                precondition(mirror.toolbarPlacement.side == side)
                let tools = mirror.chromePanels.first { $0.identifier?.rawValue == "toolbar" }!
                precondition((tools.frame.width > tools.frame.height) == (side == "top" || side == "bottom"))
            }
            for _ in 0..<100 { mirror.hover(at: right); mirror.hover(at: top) }
            precondition(visible() == ["title"] && window.childWindows?.isEmpty != false)
            let bar = mirror.chromePanels[0].contentView!
            func crossing(_ kind: NSEvent.EventType) -> NSEvent {
                NSEvent.enterExitEvent(with: kind, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)!
            }
            root.mouseExited(with: crossing(.mouseExited))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            bar.mouseEntered(with: crossing(.mouseEntered))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            precondition(visible() == ["title"], "crossing into a panel cancels the pending hide")
            bar.mouseExited(with: crossing(.mouseExited))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            precondition(visible().isEmpty, "leaving the edge hides the last panel")
            mirror.hover(at: right)
            root.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: press.locationInWindow,
                                                     modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 2, clickCount: 0, pressure: 0)!)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            precondition(visible().isEmpty, "moving to the middle hides the toolbar")
        }
        let other = NSRect(x: -1440, y: 120, width: 1440, height: 900)
        let edge = NSRect(x: -320, y: 200, width: 320, height: 620)
        let swapped = NativeMirrorWindow.arrangement(frame: edge, screen: other, dock: .right, mini: false)
        precondition(swapped.edge == .left && swapped.picture == edge)
        for side in [NativeMirrorWindow.Dock.left, .top, .right, .bottom] {
            let full = NativeMirrorWindow.arrangement(frame: other, screen: other, dock: side, mini: false)
            precondition(full.picture.minY >= other.minY + 34 && full.picture.maxY <= other.maxY - 40)
            switch side {
            case .left: precondition(full.picture.minX >= other.minX + 50)
            case .right: precondition(full.picture.maxX <= other.maxX - 50)
            case .top: precondition(full.picture.maxY <= other.maxY - 90)
            case .bottom: precondition(full.picture.minY >= other.minY + 84)
            }
        }
        mirror.hover(at: NSPoint(x: root.bounds.midX, y: root.bounds.maxY - 6))
        mirror.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification))
        precondition(visible().isEmpty)
        var closes = 0
        mirror.onClose = { closes += 1 }
        mirror.hover(at: NSPoint(x: root.bounds.midX, y: root.bounds.maxY - 6))
        let title = mirror.chromePanels.first!.contentView!
        let stop = title.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }!
        _ = stop.sendAction(stop.action!, to: stop.target)
        precondition(closes == 1 && visible().isEmpty && !window.isVisible)
    }

    private static func checkConnectingPreview() throws {
        let mirror = NativeMirrorWindow(dark: true, english: false, persistPlacement: false)
        let image = try sampleImage(width: 320, height: 680, english: false)
        mirror.setState("connecting")
        mirror.setControlEnabled(false)
        mirror.presentPreview(image)
        precondition(mirror.state == "connecting" && mirror.statusText.contains("预览 · 正在连接"))
        precondition(!mirror.surface.isHidden && mirror.surface.blocked)
        precondition(!mirror.isVisible, "preview must not open or focus a window")
        mirror.window.contentView!.layoutSubtreeIfNeeded()
        let area = mirror.window.contentView!.bounds
        mirror.hover(at: CGPoint(x: area.maxX - 2, y: area.midY))
        let disabled = mirror.chromePanels.flatMap { descendants(of: $0.contentView!) }
            .compactMap { $0 as? NSButton }
            .filter { button in
                guard let action = button.identifier?.rawValue else { return false }
                return !["pin", "mini", "menu"].contains(action)
            }
        precondition(!disabled.isEmpty && disabled.allSatisfy { !$0.isEnabled }, "preview controls must stay disabled")
        for action in ["home", "back", "recent"] {
            let key = disabled.first { $0.identifier?.rawValue == action }!
            let previous = key.sendAction(on: .leftMouseDown)
            precondition(UInt(previous) == NSEvent.EventTypeMask.leftMouseDown.rawValue, "send navigation once on press")
        }
        mirror.setVideoSize(width: 320, height: 680)
        mirror.toggleMini()
        precondition(mirror.isMini && mirror.surface.blocked)
        mirror.window.contentView?.layoutSubtreeIfNeeded()
        precondition(mirror.statusText.contains("正在连接"), "mini preview still identifies connecting")
        precondition(mirror.chromePanels.isEmpty, "mini preview starts clean")
        mirror.setMiniHover(true)
        precondition(mirror.chromePanels.flatMap { descendants(of: $0.contentView!) }
            .compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == mirror.statusText && !$0.isHidden },
            "mini preview identifies its connecting status outside the picture on hover")
        mirror.toggleMini()
        mirror.setState("streaming")
        mirror.setControlEnabled(true)
        precondition(mirror.surface.blocked && !mirror.surface.isHidden,
                     "preview must remain view-only until a stream frame arrives")
        mirror.present(image)
        precondition(mirror.state == "streaming" && !mirror.surface.blocked)
        mirror.setState("protected")
        precondition(mirror.surface.blocked && mirror.surface.isHidden)
        mirror.presentPreview(image)
        precondition(mirror.state == "protected" && mirror.surface.isHidden,
                     "late preview cannot reveal a protected screen")
        mirror.setState("connecting")
        precondition(mirror.surface.isHidden, "new connection must clear the previous frame")
        mirror.presentPreview(image)
        precondition(mirror.surface.blocked && !mirror.surface.isHidden)
        mirror.close()
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private static func sampleImage(width: Int, height: Int, english: Bool) throws -> CGImage {
        let scale = 4
        guard let context = CGContext(data: nil, width: width * scale, height: height * scale,
                                      bitsPerComponent: 8, bytesPerRow: width * scale * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("sample image context")
        }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        defer { NSGraphicsContext.restoreGraphicsState() }
        let w = CGFloat(width), h = CGFloat(height)
        let inset: CGFloat = width > height ? 28 : 20
        let headingSize: CGFloat = width > height ? 22 : 25
        let bodySize: CGFloat = width > height ? 12 : 14
        NSColor(calibratedRed: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        NSColor(calibratedRed: 0.19, green: 0.31, blue: 0.35, alpha: 1).setFill()
        NSRect(x: 0, y: h - 38, width: w, height: 38).fill()
        draw("9:41", x: inset, y: h - 28, width: 80, size: 12, weight: .semibold, colour: .white)
        draw("●●●  ▰", x: w - 99, y: h - 28, width: 84, size: 11, weight: .medium, colour: .white)
        draw(english ? "Notes" : "随手记", x: inset, y: h - 91, width: w - 160,
             size: headingSize, weight: .bold, colour: NSColor(calibratedRed: 0.16, green: 0.27, blue: 0.29, alpha: 1))
        let badge = NSRect(x: w - 91, y: h - 88, width: 69, height: 27)
        NSColor(calibratedRed: 0.87, green: 0.91, blue: 0.87, alpha: 1).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 11, yRadius: 11).fill()
        draw("SAMPLE", x: badge.minX + 11, y: badge.minY + 6, width: 55,
             size: 10, weight: .bold, colour: NSColor(calibratedRed: 0.24, green: 0.42, blue: 0.36, alpha: 1))
        draw(english ? "A quiet morning in the city" : "城市里安静的早晨",
             x: inset, y: h - 121, width: w - inset * 2, size: bodySize,
             weight: .regular, colour: NSColor(calibratedWhite: 0.48, alpha: 1))
        if width > height {
            card(context: context, rect: NSRect(x: inset, y: 42, width: (w - inset * 3) / 2, height: h - 180),
                 number: "01", title: english ? "The small things" : "微小的事", english: english)
            card(context: context, rect: NSRect(x: inset * 2 + (w - inset * 3) / 2, y: 42,
                                                 width: (w - inset * 3) / 2, height: h - 180),
                 number: "02", title: english ? "For later" : "留待以后", english: english)
        } else {
            card(context: context, rect: NSRect(x: inset, y: h * 0.49, width: w - inset * 2, height: h * 0.26),
                 number: "01", title: english ? "The small things" : "微小的事", english: english)
            card(context: context, rect: NSRect(x: inset, y: h * 0.22, width: w - inset * 2, height: h * 0.23),
                 number: "02", title: english ? "For later" : "留待以后", english: english)
        }
        draw(english ? "All notes  ·  Today" : "全部笔记  ·  今天", x: inset, y: width > height ? 10 : 22, width: w - inset * 2,
             size: 11, weight: .medium, colour: NSColor(calibratedWhite: 0.5, alpha: 1))
        guard let image = context.makeImage() else { fatalError("sample image") }
        return image
    }

    private static func card(context: CGContext, rect: NSRect, number: String, title: String, english: Bool) {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18).fill()
        NSColor(calibratedRed: number == "01" ? 0.84 : 0.95,
                green: number == "01" ? 0.90 : 0.82,
                blue: number == "01" ? 0.85 : 0.64, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX + 17, y: rect.maxY - 47, width: 31, height: 31),
                     xRadius: 10, yRadius: 10).fill()
        draw(number, x: rect.minX + 25, y: rect.maxY - 38, width: 24, size: 12, weight: .bold,
             colour: NSColor(calibratedRed: 0.23, green: 0.40, blue: 0.36, alpha: 1))
        draw(title, x: rect.minX + 17, y: rect.maxY - 77, width: rect.width - 34,
             size: 17, weight: .semibold, colour: NSColor(calibratedRed: 0.19, green: 0.29, blue: 0.30, alpha: 1))
        draw(english ? "A few thoughts to keep close." : "记录一些值得记住的片刻。",
             x: rect.minX + 17, y: rect.maxY - 103, width: rect.width - 34,
             size: 12, weight: .regular, colour: NSColor(calibratedWhite: 0.48, alpha: 1))
        context.setStrokeColor(CGColor(gray: 0.89, alpha: 1))
        context.setLineWidth(1)
        context.move(to: CGPoint(x: rect.minX + 17, y: rect.minY + 27))
        context.addLine(to: CGPoint(x: rect.maxX - 17, y: rect.minY + 27))
        context.strokePath()
        draw(english ? "Today  09:41" : "今天  09:41", x: rect.minX + 17, y: rect.minY + 9,
             width: rect.width - 34, size: 10, weight: .medium, colour: NSColor(calibratedWhite: 0.58, alpha: 1))
    }

    private static func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                             size: CGFloat, weight: NSFont.Weight, colour: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                          .foregroundColor: colour]
        NSAttributedString(string: text, attributes: attributes).draw(in: NSRect(x: x, y: y, width: width, height: size + 7))
    }
}
