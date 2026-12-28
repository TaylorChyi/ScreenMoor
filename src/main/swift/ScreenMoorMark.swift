import CoreGraphics

/// ScreenMoor's pair of screens. Render the same artwork at each point size
/// so the sidebar and mirror can use transparent, appearance-aware variants.
enum ScreenMoorMark {
    enum Surface { case app, mirrorApp, phoneApp, lightSidebar, darkSidebar }

    static func image(pixels: Int, surface: Surface, greeting: CGFloat = 0) -> CGImage {
        let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(pixels) / 100
        g.translateBy(x: 0, y: CGFloat(pixels))
        g.scaleBy(x: scale, y: -scale)
        g.setLineJoin(.round)
        g.setLineCap(.round)
        let dark = surface == .darkSidebar || surface == .mirrorApp
        let appIcon = surface == .app || surface == .mirrorApp || surface == .phoneApp
        let ink = CGColor(gray: dark ? 0.985 : 0.083, alpha: 1)
        let paper = CGColor(gray: dark ? 0.083 : 0.985, alpha: 1)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                   cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        if appIcon {
            g.setFillColor(paper)
            let inset: CGFloat = 9.8
            let side = 100 - 2 * inset
            var fit: CGFloat = pixels <= 32 ? 0.75 : 0.70
            if surface == .phoneApp {
                // The launcher masks the whole tile. Preserve the mark's size relative to the paper.
                g.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
                fit *= 100 / side
            } else {
                g.addPath(box(inset, inset, side, side, 18))
                g.fillPath()
            }
            g.translateBy(x: 50, y: 50)
            g.scaleBy(x: fit, y: fit)
            g.translateBy(x: -50, y: -50)
        }
        g.setStrokeColor(ink)
        func tilt(_ x: CGFloat, _ y: CGFloat, _ degrees: CGFloat, draw: () -> Void) {
            g.saveGState()
            g.translateBy(x: x, y: y)
            g.rotate(by: degrees * .pi / 180)
            g.translateBy(x: -x, y: -y)
            draw()
            g.restoreGState()
        }
        func screen(_ outline: CGPath, foreground: Bool = false) {
            if foreground {
                g.saveGState()
                if !appIcon { g.setBlendMode(.clear) }
                g.setLineWidth(12)
                g.setStrokeColor(paper)
                g.addPath(outline)
                g.strokePath()
                g.restoreGState()
            }
            g.setFillColor(paper)
            g.setLineWidth(pixels <= 16 ? 7 : 5.5)
            g.addPath(outline)
            g.drawPath(using: .fillStroke)
            g.setFillColor(ink)
        }
        func eye(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
            g.fillEllipse(in: CGRect(x: x-rx, y: y-ry, width: 2*rx, height: 2*ry))
        }
        func smile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ depth: CGFloat, _ weight: CGFloat) {
            g.move(to: CGPoint(x: x, y: y))
            g.addQuadCurve(to: CGPoint(x: x+w, y: y), control: CGPoint(x: x+w/2, y: y+depth))
            g.setLineWidth(weight)
            g.strokePath()
        }
        // The laptop winks first, then the phone hops and settles.
        func pulse(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            guard greeting > start, greeting < end else { return 0 }
            let rise = sin(.pi * (greeting - start) / (end - start))
            return rise * rise
        }
        let wink = pulse(0.05, 0.37)
        let hop = pulse(0.19, 0.79)
        let settle = pulse(0.73, 1)
        tilt(39, 50, -5 + 6 * pulse(0, 0.52)) {
            screen(box(10, 22, 61, 45, 8))
            eye(30, 41, 3.3, 5.1)
            eye(48, 41, 3.3 + wink, 5.1 - 3.6 * wink)
            smile(32, 52, 14, 8, 4.1)
            g.move(to: CGPoint(x: 4, y: 75))
            g.addQuadCurve(to: CGPoint(x: 15, y: 82), control: CGPoint(x: 6, y: 82))
            g.addLine(to: CGPoint(x: 67, y: 82))
            g.addLine(to: CGPoint(x: 67, y: 75))
            g.closePath()
            g.setLineWidth(3.5)
            g.drawPath(using: .fillStroke)
        }
        g.saveGState()
        g.translateBy(x: 0, y: -11 * hop + 2 * settle)
        tilt(75, 64, 7 - 12 * hop + 4 * settle) {
            screen(box(59, 40, 31, 47, 7), foreground: true)
            if pixels > 16 {
                eye(68, 59, 2.55, 3.7)
                eye(79, 59, 2.55, 3.7)
                smile(70, 71, 9, 5, 3.7)
            }
        }
        g.restoreGState()
        g.translateBy(x: 2 * hop, y: -10 * hop)
        g.move(to: CGPoint(x: 78, y: 25))
        g.addLine(to: CGPoint(x: 84, y: 15))
        g.move(to: CGPoint(x: 84, y: 33))
        g.addLine(to: CGPoint(x: 94, y: 30))
        g.setLineWidth(4.5)
        g.strokePath()
        return g.makeImage()!
    }
}
