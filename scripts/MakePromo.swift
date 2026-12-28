import AppKit

// A small offscreen editor for the native product captures. All coordinates are in points.
// Never reads the desktop, a phone, or the Photos library.
@main
enum Promo {
    static let ink = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.10, alpha: 1)
    static let paper = NSColor(srgbRed: 0.956, green: 0.951, blue: 0.929, alpha: 1)
    static let muted = NSColor(srgbRed: 0.34, green: 0.35, blue: 0.34, alpha: 1)
    static func image(_ path: String) -> NSImage {
        guard let value = NSImage(contentsOfFile: "target/" + path + ".png") else {
            fatalError("Missing capture " + path)
        }
        value.cacheMode = .never
        return value
    }
    static let english = CommandLine.arguments.contains("--en")
    static let lang = english ? "en" : "zh"
    static func localized(_ zh:String, _ en:String) -> String { english ? en : zh }
    static let logo = image("classes/brand/light")
    static func workspace(_ key:String) -> NSImage { image("workspace-frames/" + lang + "/" + key) }
    static func mirror(_ key:String) -> NSImage { image("mirror-frames/" + lang + "/dark-" + key) }
    static let desktop = ["01-waiting", "02-connecting", "03-syncing", "04-complete", "dark"].map(workspace)
    static let phone = mirror("410")
    static let connecting = mirror("410-waiting")
    static let wide = mirror("660")
    static let controls = mirror("660-menu")

    static func write(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat,
                      weight: NSFont.Weight = .regular, color: NSColor = ink, tracking: CGFloat = 0) {
        (string as NSString).draw(at: NSPoint(x:x, y:y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .kern: tracking
        ])
    }
    static func draw(_ source: NSImage, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, radius: CGFloat = 14, region: NSRect = .zero) {
        let selected = region == .zero ? NSRect(origin:.zero, size:source.size) : region
        let rect = NSRect(x:x, y:y, width:w, height:w*selected.height/selected.width)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 26
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        source.draw(in: rect, from:selected, operation:.copy, fraction:1, respectFlipped:true, hints:nil)
        NSGraphicsContext.restoreGraphicsState()
    }
    // Source coordinates are SwiftUI points from the top left, independent of backing scale.
    static func detail(_ source:NSImage, _ crop:CGRect, x:CGFloat, y:CGFloat, width:CGFloat,
                       canvas:CGSize = CGSize(width:1056,height:716), radius:CGFloat = 14) {
        let sx=source.size.width/canvas.width, sy=source.size.height/canvas.height
        let region=NSRect(x:crop.minX*sx,y:(canvas.height-crop.maxY)*sy,width:crop.width*sx,height:crop.height*sy)
        draw(source,x,y,width,radius:radius,region:region)
    }
    static let galleryArea = CGRect(x:222,y:47,width:829,height:286)

    // Animate only the anonymous phone content. Controls come from the offscreen AppKit capture.
    static func display(_ source:NSImage, x:CGFloat, y:CGFloat, width:CGFloat, time:CGFloat,
                        landscape:Bool = false, typing:Bool = false) {
        draw(source,x,y,width,radius:16)
        if source === connecting { return }
        let k=width/(landscape ? 660 : 410)
        let side:CGFloat=landscape ? 386 : 410
        let box=CGRect(x:x+(landscape ? 137 : 0)*k, y:y+(landscape ? 8 : 115)*k,
                       width:side*k,height:side*k)
        // Clear just the square occupied by the sample photo, keeping the toolbar and time.
        NSColor.white.setFill()
        box.insetBy(dx:2,dy:0).fill()
        USBCat.render(in:box,seconds:time)
        if landscape {
            // The native toolbar floats over the sample image's top edge.
            // Restore its actual captured pixels after animating the picture.
            let bar=CGRect(x:142,y:32,width:376,height:47)
            let s=source.size.width/660
            let from=CGRect(x:bar.minX*s,y:source.size.height-bar.maxY*s,
                            width:bar.width*s,height:bar.height*s)
            source.draw(in:CGRect(x:x+bar.minX*k,y:y+bar.minY*k,width:bar.width*k,height:bar.height*k),
                        from:from,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
    }
    static func wordmark(_ x: CGFloat, _ y: CGFloat) {
        logo.draw(in: NSRect(x:x, y:y, width:53, height:53), from:.zero, operation:.sourceOver, fraction:1, respectFlipped:true, hints:nil)
        write("ScreenMoor", x:x+65, y:y+7, size:31, weight:.bold, tracking:-1.0)
    }
    static func feature(_ first: String, _ second: String, _ caption: String, _ dy: CGFloat, english: Bool = false) {
        wordmark(59, 69+dy)
        write(first, x:56, y:196+dy, size:english ? 74 : 78, weight:.heavy, tracking:-3)
        write(second, x:56, y:285+dy, size:english ? 74 : 78, weight:.heavy, tracking:-3)
        // A single pen stroke echoes the mark and keeps both headline lines in the same ink.
        let x: CGFloat = english ? 270 : 213
        let y: CGFloat = (english ? 374 : 381) + dy
        let pen = NSBezierPath()
        pen.move(to: NSPoint(x:x, y:y+4))
        pen.curve(to: NSPoint(x:x+154, y:y+1), controlPoint1: NSPoint(x:x+37, y:y-2),
                  controlPoint2: NSPoint(x:x+117, y:y-6))
        pen.curve(to: NSPoint(x:x, y:y+4), controlPoint1: NSPoint(x:x+106, y:y),
                  controlPoint2: NSPoint(x:x+52, y:y+2))
        ink.setFill()
        pen.fill()
        write(caption, x:62, y:422+dy, size:22, weight:.medium, color:muted, tracking:-0.3)
        write(english ? "APPLE SILICON    /    macOS 27" : "华为鸿蒙手机    ×    Apple Silicon Mac", x:62, y:548+dy, size:16, weight:.semibold, color:muted)
    }
    static func step(_ t: CGFloat, _ start: CGFloat, _ duration: CGFloat = 0.46) -> CGFloat {
        let progress = min(1, max(0, (t-start)/duration))
        return progress * progress * (3 - 2 * progress)
    }
    static func render(frame: Int) -> NSBitmapImageRep {
        let social = frame < 0
        let h = social ? 640 : 720
        let b = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:1280, pixelsHigh:h, bitsPerSample:8, samplesPerPixel:4,
                                hasAlpha:true, isPlanar:false, colorSpaceName:.deviceRGB, bytesPerRow:1280*4, bitsPerPixel:32)!
        let context = NSGraphicsContext(bitmapImageRep:b)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:context.cgContext, flipped:true)
        context.cgContext.translateBy(x:0, y:CGFloat(h))
        context.cgContext.scaleBy(x:1, y:-1)
        NSGraphicsContext.current?.imageInterpolation = .high
        paper.setFill()
        NSRect(x:0, y:0, width:1280, height:h).fill()
        let t = CGFloat(frame)/24
        if social || t < 2 || t >= 10.5 {
            let dy: CGFloat = social ? 0 : 40
            if english {
                feature("HarmonyOS", "meets Mac.", "USB mirroring, files & Apple Photos.", dy, english:true)
            } else {
                feature("鸿蒙手机，", "接上 Mac。", "自动投屏，原片导入 Apple 照片", dy)
            }
            draw(desktop[3], 515, 73+dy, 680)
            display(phone,x:971,y:147+dy,width:250,time:social ? 0 : t)
        } else {
            let phase = t < 4.5 ? 0 : t < 7.5 ? 1 : 2
            let text = [localized("插上 USB，解锁手机","Connect over USB and unlock"),
                        t < 5.62 ? localized("用 Mac 操作手机","Control your phone from your Mac") :
                            localized("横竖屏切换，控制留在底部","Rotate and keep controls in reach"),
                        localized("新照片自动导入 Apple 照片","Import originals into Apple Photos")][phase]
            wordmark(52, 25)
            write(text, x:372, y:32, size:30, weight:.bold, tracking:-0.6)
            write("0\(phase+1)   /   03", x:1129, y:40, size:18, weight:.semibold, color:muted)
            let index = t < 2.8 ? 0 : t < 4.3 ? 1 : t < 8.2 ? 2 : 3
            let arrive = step(t, 2.76)
            let leave: CGFloat = phase == 2 ? 1 : 0
            let offset = (arrive - leave)*183
            let landscape = t >= 5.62 && t < 7.5
            if landscape {
                display(wide,x:244,y:105,width:792,time:t,landscape:true)
                if t > 6.13 {
                    controls.draw(in: NSRect(x:762, y:222, width:270, height:270*controls.size.height/controls.size.width),
                                  from:.zero,operation:.sourceOver,fraction:step(t,6.13,0.14),respectFlipped:true,hints:nil)
                }
            } else {
                draw(desktop[index], 232 - offset, 105, 816)
            }
            if !landscape && arrive > 0 && leave < 1 {
                let x = 915 + 380 * (1-arrive+leave)
                display(t < 4.3 ? connecting : phone,x:x,y:115,width:308,time:t)
            }
            write(localized("界面演示   ·   示例数据","Interface demo   ·   Sample data"), x:53, y:677, size:15, weight:.medium, color:muted)
            write("HarmonyOS    ×    macOS", x:1036, y:677, size:15, weight:.medium, color:muted)
        }
        context.flushGraphics()
        return b
    }

    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        if args.contains("--cat-poses") { try USBCat.samples(); return }
        if args.contains("--cat-gif") { USBCat.stream(alpha:false,fps:25,size:640); return }
        if args.contains("--cat") { USBCat.stream(alpha: !args.contains("--white")); return }
        if let i=args.firstIndex(of:"--chapter") {
            guard i+1 < args.count, let section=Chapter(rawValue:args[i+1]) else { fatalError("Unknown chapter") }
            chapter(section)
            return
        }
        let poster = english ? "screenmoor-social" : "screenmoor-zh"
        let base = URL(fileURLWithPath: "docs/media/")
        try render(frame:english ? -1 : 0).representation(using:.png,properties:[:])!
            .write(to:base.appendingPathComponent(poster+".png"),options:.atomic)
        if args.contains("--proof") {
            for i in [0,55,85,130,139,151,183,220] {
                let png=render(frame:i).representation(using:.png,properties:[:])!
                try png.write(to:URL(fileURLWithPath:"target/promo-\(lang)-\(i).png"))
            }
            return
        }
        for i in 0..<288 {
            autoreleasepool {
                let b = render(frame:i)
                FileHandle.standardOutput.write(Data(bytes:b.bitmapData!, count:b.bytesPerRow * b.pixelsHigh))
            }
        }
    }
}
