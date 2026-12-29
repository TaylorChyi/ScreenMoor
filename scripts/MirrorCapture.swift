import AppKit

// Render the installed mirror's AppKit views offscreen with anonymous sample
// pixels. Neither NSWindow nor an input event is presented to the user.
@main
@MainActor
enum MirrorCapture {
    private static let output = URL(fileURLWithPath: "target/mirror-frames", isDirectory: true)
    private static let fileManager = FileManager.default

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let sampleOnly = CommandLine.arguments.contains("--sample")
        for english in [false, true] {
            if sampleOnly && english { continue }
            let language = english ? "en" : "zh"
            let directory = output.appendingPathComponent(language, isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            for dark in [false, true] {
                if sampleOnly && !dark { continue }
                for (width, height) in [(410, 660), (660, 410), (320, 520), (278, 200)] {
                    if sampleOnly && width != 410 { continue }
                    try autoreleasepool {
                        try capture(directory: directory, english: english, dark: dark, width: width, height: height)
                    }
                }
            }
        }
        print("AppKit mirror demo frames generated offscreen")
    }

    private static func capture(directory: URL, english: Bool, dark: Bool, width: Int, height: Int) throws {
        let key = "\(dark ? "dark" : "light")-\(width)"
        let mirror = NativeMirrorWindow(dark: dark, english: english, persistPlacement: false)
        defer { mirror.close() }
        mirror.setControlEnabled(true)
        mirror.setState("waiting")
        try save(mirror, directory: directory, name: key + "-waiting", width: width, height: height)
        mirror.setState("no_video")
        try save(mirror, directory: directory, name: key + "-empty", width: width, height: height)
        let base = try sample(width: width, height: height, english: english, card: .base)
        mirror.setState("streaming")
        mirror.present(base)
        // The samples illustrate controls. Leave measured device statistics unset.
        try save(mirror, directory: directory, name: key, width: width, height: height)
        if dark && width == 410 {
            for (variant, card) in [("ready", Card.ready), ("typing", Card.typing)] {
                mirror.present(try sample(width: width, height: height, english: english, card: card))
                try save(mirror, directory: directory, name: key + "-" + variant, width: width, height: height)
            }
            mirror.present(base)
            let about = try bitmap(mirror, width: width, height: height)
            try addAbout(to: about, english: english).write(to: directory.appendingPathComponent(key + "-about.png"), options: .atomic)
        }
        // Keep the established names used by the promotional compositor and
        // by visual regression checks. These are sampled AppKit control views.
        mirror.hover(at: NSPoint(x: CGFloat(width) / 2, y: 2))
        try saveChrome(mirror, directory: directory, name: key + "-status")
        mirror.hover(at: NSPoint(x: CGFloat(width) / 2, y: CGFloat(height) - 2))
        try saveChrome(mirror, directory: directory, name: key + "-hover")
        mirror.hover(at: NSPoint(x: CGFloat(width) - 2, y: CGFloat(height) / 2))
        try saveChrome(mirror, directory: directory, name: key + "-edge")
        try saveChrome(mirror, directory: directory, name: key + "-handle")
        for side in ["TOP", "RIGHT", "BOTTOM", "LEFT"] {
            mirror.beginToolbarDrag()
            let point: NSPoint = switch side {
            case "RIGHT": NSPoint(x: CGFloat(width) - 2, y: CGFloat(height) / 2)
            case "BOTTOM": NSPoint(x: CGFloat(width) / 2, y: 2)
            case "LEFT": NSPoint(x: 2, y: CGFloat(height) / 2)
            default: NSPoint(x: CGFloat(width) / 2, y: CGFloat(height) - 2)
            }
            mirror.dragToolbar(to: point)
            mirror.endToolbarDrag()
            mirror.hover(at: point)
            try saveChrome(mirror, directory: directory, name: key + "-" + side)
        }
        try savePanel(mirror, directory: directory, name: key + "-toolbar")
        mirror.togglePin()
        try savePanel(mirror, directory: directory, name: key + "-pinned")
        let menu = try menu(english: english, dark: dark)
        try menu.write(to: directory.appendingPathComponent(key + "-menu.png"), options: .atomic)
    }

    private static func save(_ mirror: NativeMirrorWindow, directory: URL, name: String,
                             width: Int, height: Int) throws {
        let image = try bitmap(mirror, width: width, height: height)
        guard let data = image.representation(using: .png, properties: [:]) else { throw CaptureError.png }
        try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private static func bitmap(_ mirror: NativeMirrorWindow, width: Int, height: Int) throws -> NSBitmapImageRep {
        // NativeMirrorWindow chooses its initial size from the phone aspect ratio.
        // The sample renderer fixes the existing promotional dimensions afterwards.
        mirror.window.minSize = NSSize(width: 180, height: 160)
        mirror.window.setContentSize(NSSize(width: width, height: height))
        mirror.window.center()
        guard let view = mirror.window.contentView else { throw CaptureError.window }
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CaptureError.png }
        view.cacheDisplay(in: view.bounds, to: image)
        let scaled = try canvas(width: width * 2, height: height * 2)
        let context = NSGraphicsContext(bitmapImageRep: scaled)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }.draw(in: NSRect(x: 0, y: 0, width: width * 2, height: height * 2))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return scaled
    }

    private static func savePanel(_ mirror: NativeMirrorWindow, directory: URL, name: String) throws {
        guard let panel = mirror.chromePanels.first(where: { $0.identifier?.rawValue == "toolbar" }),
              let view = panel.contentView else { throw CaptureError.window }
        view.layoutSubtreeIfNeeded()
        guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CaptureError.png }
        view.cacheDisplay(in: view.bounds, to: cached)
        let size = panel.frame.size
        let image = try canvas(width: max(1, Int(ceil(size.width * 2))),
                               height: max(1, Int(ceil(size.height * 2))))
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        cached.draw(in: NSRect(origin: .zero, size: NSSize(width: image.pixelsWide, height: image.pixelsHigh)))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = image.representation(using: .png, properties: [:]) else { throw CaptureError.png }
        try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private static func saveChrome(_ mirror: NativeMirrorWindow, directory: URL, name: String) throws {
        guard let root = mirror.window.contentView else { throw CaptureError.window }
        root.layoutSubtreeIfNeeded()
        let panels = mirror.chromePanels
        guard !panels.isEmpty, !mirror.window.isVisible, !panels.contains(where: { $0.isVisible || $0.frame.intersects(mirror.window.frame) }) else {
            throw CaptureError.window
        }
        let bounds = panels.reduce(mirror.window.frame) { $0.union($1.frame) }
        let image = try canvas(width: max(1, Int(ceil(bounds.width * 2))),
                               height: max(1, Int(ceil(bounds.height * 2))))
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for (view, frame) in [(root, mirror.window.frame)] + panels.compactMap({ panel -> (NSView, NSRect)? in
            panel.contentView.map { ($0, panel.frame) }
        }) {
            view.layoutSubtreeIfNeeded()
            guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CaptureError.png }
            view.cacheDisplay(in: view.bounds, to: cached)
            let destination = NSRect(x: (frame.minX - bounds.minX) * 2, y: (frame.minY - bounds.minY) * 2,
                                     width: frame.width * 2, height: frame.height * 2)
            cached.draw(in: destination)
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = image.representation(using: .png, properties: [:]) else { throw CaptureError.png }
        try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private enum Card { case base, ready, typing }

    private static func sample(width: Int, height: Int, english: Bool, card: Card) throws -> CGImage {
        let scale = 2
        guard let context = CGContext(data: nil, width: width * scale, height: height * scale,
                                      bitsPerComponent: 8, bytesPerRow: width * scale * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.png }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        defer { NSGraphicsContext.restoreGraphicsState() }
        let w = CGFloat(width), h = CGFloat(height)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        let square = min(w, h - (card == .base ? 24 : 130))
        if let art = NSImage(contentsOfFile: "docs/media/usb-cat.png") {
            art.draw(in: NSRect(x: (w - square) / 2, y: (h - square) / 2 + (h > w ? 10 : 4), width: square, height: square),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        } else { throw CaptureError.sample }
        if h > w {
            draw("9:41", in: NSRect(x: 22, y: h - 29, width: 70, height: 20), size: 15, weight: .semibold)
            draw("●●●  ▰", in: NSRect(x: w - 85, y: h - 27, width: 78, height: 20), size: 12, weight: .medium)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: (w - 108) / 2, y: 8, width: 108, height: 4), xRadius: 2, yRadius: 2).fill()
        }
        if card != .base && h > w {
            let box = NSRect(x: 30, y: 42, width: w - 60, height: 54)
            NSColor(calibratedWhite: 0.95, alpha: 1).setFill()
            NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
            draw(card == .typing ? (english ? "See you Saturday!" : "周六见！") :
                    (english ? "Type from your Mac…" : "从 Mac 输入文字…"),
                 in: NSRect(x: 46, y: 57, width: w - 103, height: 26), size: 15,
                 colour: NSColor(calibratedWhite: 0.18, alpha: 1))
            NSColor.systemGreen.setFill()
            NSBezierPath(ovalIn: NSRect(x: w - 69, y: 54, width: 30, height: 30)).fill()
            draw("↑", in: NSRect(x: w - 61, y: 57, width: 20, height: 24), size: 19, colour: .white)
        }
        draw(english ? "Demo screen" : "演示画面",
             in: NSRect(x: 0, y: h > w ? 24 : 10, width: w, height: 20), size: 12,
             colour: NSColor(calibratedWhite: 0.48, alpha: 1), alignment: .center)
        guard let image = context.makeImage() else { throw CaptureError.png }
        return image
    }

    private static func addAbout(to frame: NSBitmapImageRep, english: Bool) throws -> Data {
        guard let context = NSGraphicsContext(bitmapImageRep: frame) else { throw CaptureError.png }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let box = NSRect(x: 42, y: 64, width: CGFloat(frame.pixelsWide) - 84, height: 150)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: box, xRadius: 22, yRadius: 22).fill()
        draw("ScreenMoor", in: box.insetBy(dx: 20, dy: 15), size: 24, weight: .semibold, alignment: .center)
        draw(english ? "macOS phone mirroring" : "macOS 手机投屏",
             in: NSRect(x: box.minX + 25, y: box.minY + 54, width: box.width - 50, height: 25),
             size: 17, alignment: .center)
        draw("taxiao213 / uniscrcpy", in: NSRect(x: box.minX + 25, y: box.minY + 18,
            width: box.width - 50, height: 24), size: 16, colour: .secondaryLabelColor, alignment: .center)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = frame.representation(using: .png, properties: [:]) else { throw CaptureError.png }
        return data
    }

    private static func menu(english: Bool, dark: Bool) throws -> Data {
        let image = try canvas(width: 432, height: 728)
        guard let context = NSGraphicsContext(bitmapImageRep: image) else { throw CaptureError.png }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        (dark ? NSColor(calibratedWhite: 0.17, alpha: 1) : .windowBackgroundColor).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 432, height: 728), xRadius: 28, yRadius: 28).fill()
        let names = english ? ["Keep on top", "Mini viewer", "Screenshot", "Rotate", "Paste", "Type text", "Volume up", "Volume down", "Power", "Back", "Home", "Recent apps", "About ScreenMoor", "Stop mirroring"] :
            ["窗口置顶", "迷你窗口", "截图", "旋转", "粘贴", "输入文本", "音量加", "音量减", "电源", "返回", "主页", "最近任务", "关于 ScreenMoor", "结束投屏"]
        for (index, title) in names.enumerated() {
            let y = CGFloat(686 - index * 49)
            draw(title, in: NSRect(x: 31, y: y, width: 355, height: 35), size: 22,
                 colour: dark ? .white : .labelColor)
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = image.representation(using: .png, properties: [:]) else { throw CaptureError.png }
        return data
    }

    private static func canvas(width: Int, height: Int) throws -> NSBitmapImageRep {
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32) else {
            throw CaptureError.png
        }
        return image
    }

    private static func draw(_ text: String, in rect: NSRect, size: CGFloat,
                             weight: NSFont.Weight = .regular, colour: NSColor = .labelColor,
                             alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                      .foregroundColor: colour, .paragraphStyle: style]).draw(in: rect)
    }

    private enum CaptureError: Error { case window, sample, png }
}
