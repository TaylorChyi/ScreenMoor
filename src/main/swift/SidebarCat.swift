import SwiftUI

// Each visit owns a short-lived display clock. The disconnected idle timer
// sleeps between visits and is cancelled with the sidebar or active window.
struct SidebarCat: View {
    @ObservedObject var model: DesktopModel
    let ink: Ink
    @Environment(\.workspaceMotionActive) private var motionActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scene: CatScene?
    @State private var start = Date.distantPast

    private var active: Bool { motionActive && !reduceMotion }
    private var canNap: Bool {
        active && !model.status.online && !model.status.multiple && !model.detecting &&
        !model.failed && !model.showingHelp
    }
    private var delivered: ObjectIdentifier? {
        guard let batch = model.batch, batch.complete else { return nil }
        return ObjectIdentifier(batch)
    }

    private func play(_ next: CatScene) {
        guard active else { return }
        start = .now
        scene = next
    }

    var body: some View {
        ZStack {
            if active, let scene {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                    let phase = tick.date.timeIntervalSince(start) / scene.duration
                    Canvas { context, size in
                        scene.draw(in: &context, size: size, phase: phase, ink: ink)
                    }
                }
                .transition(.identity)
            }
        }
        .frame(maxWidth: 168, maxHeight: 96)
        .allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of: active) { if !active { scene = nil } }
        .onChange(of: model.status.online) { play(model.status.online ? .peek : .unplug) }
        .onChange(of: delivered) {
            if delivered != nil && model.status.online { play(.catchFile) }
        }
        .onChange(of: model.transferOutcome) {
            if model.transferOutcome == .complete && model.status.online { play(.catchFile) }
        }
        .task(id: start) {
            guard let scene else { return }
            do { try await Task.sleep(for: .seconds(scene.duration)) } catch { return }
            self.scene = nil
        }
        .task(id: canNap) {
            guard canNap else { return }
            do {
                try await Task.sleep(for: .seconds(90))
                while !Task.isCancelled {
                    if scene == nil { play(.yawn) }
                    try await Task.sleep(for: .seconds(300))
                }
            } catch { return }
        }
    }
}

enum CatScene: CaseIterable {
    case peek, catchFile, unplug, yawn

    var duration: Double {
        switch self {
        case .peek: 1.9
        case .catchFile: 2.2
        case .unplug: 2.4
        case .yawn: 2.8
        }
    }

    // Articulated in a 168 × 96 space. The paws hold the ledge while
    // the head rises behind it, then the right paw tracks the object.
    func draw(in g: inout GraphicsContext, size: CGSize, phase t: Double, ink: Ink) {
        guard t > 0 && t < 1 else { return }
        let scale = min(size.width / 168, size.height / 96)
        g.translateBy(x: (size.width - scale * 168) / 2, y: size.height - scale * 96)
        g.scaleBy(x: scale, y: scale)
        func ramp(_ a: Double, _ b: Double) -> Double {
            let x = min(1, max(0, (t - a) / (b - a)))
            return x * x * (3 - 2 * x)
        }
        let pen = GraphicsContext.Shading.color(ink.text)
        let paper = GraphicsContext.Shading.color(ink.side)
        func stroke(_ ctx: inout GraphicsContext, _ path: Path, _ width: Double, _ colour: GraphicsContext.Shading) {
            ctx.stroke(path, with: colour, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        func oval(_ ctx: inout GraphicsContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                  _ colour: GraphicsContext.Shading) {
            ctx.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)), with: colour)
        }

        let rise = ramp(0.025, 0.25) - ramp(0.76, 0.98)
        let glance = ramp(0.25, 0.43) - ramp(0.58, 0.72)
        let yawn = self == .yawn ? ramp(0.23, 0.49) - ramp(0.56, 0.76) : 0
        let reach = self == .catchFile ? ramp(0.22, 0.47) - ramp(0.54, 0.78) : 0
        let pull = self == .unplug ? ramp(0.28, 0.73) : 0
        let x = self == .peek || self == .yawn ? 83.0 : 60.0
        let baseline = 79.0
        let ledge = ramp(0, 0.13) - ramp(0.85, 1)
        var line = Path()
        line.move(to: CGPoint(x: 84 - 72 * ledge, y: baseline))
        line.addLine(to: CGPoint(x: 84 + 72 * ledge, y: baseline))
        stroke(&g, line, 2, pen)

        var face = g
        face.clip(to: Path(CGRect(x: 0, y: 0, width: 168, height: baseline)))
        face.translateBy(x: x + 4 * glance, y: 126 - 70 * rise - 4 * yawn - 3 * reach)
        face.rotate(by: .degrees((self == .unplug ? 12 : -10) * glance + 4 * (1 - rise)))
        var head = Path()
        head.move(to: CGPoint(x: -28, y: -10))
        head.addQuadCurve(to: CGPoint(x: -12, y: -23), control: CGPoint(x: -40, y: -50 - 5 * glance))
        head.addQuadCurve(to: CGPoint(x: 10, y: -23), control: CGPoint(x: 0, y: -27))
        head.addQuadCurve(to: CGPoint(x: 29, y: -10), control: CGPoint(x: 35, y: -54 + 5 * yawn))
        head.addCurve(to: CGPoint(x: 0, y: 28), control1: CGPoint(x: 42, y: 15), control2: CGPoint(x: 22, y: 28))
        head.addCurve(to: CGPoint(x: -28, y: -10), control1: CGPoint(x: -23, y: 28), control2: CGPoint(x: -39, y: 14))
        face.fill(head, with: pen)
        let blink = ramp(0.60, 0.63) - ramp(0.64, 0.69)
        let closed = max(blink, yawn)
        for sign in [-1.0, 1.0] {
            var eye = face
            eye.translateBy(x: sign * 11, y: -3)
            eye.scaleBy(x: 1, y: 1 - 0.86 * closed)
            oval(&eye, 0, 0, 11, 14, paper)
            if closed < 0.8 {
                let gaze = self == .peek ? 2.4 - 4.8 * glance : 2.5 * glance
                oval(&eye, gaze, self == .unplug ? 2.6 : -1.8 * glance, 5, 7, pen)
            }
            for i in 0...1 {
                let y = 5.0 + 4.0 * Double(i)
                var whisker = Path()
                whisker.move(to: CGPoint(x: sign * 19, y: y))
                whisker.addLine(to: CGPoint(x: sign * 31, y: y + (i == 0 ? -2 : 1)))
                stroke(&face, whisker, 1.5, paper)
            }
        }
        oval(&face, 0, 5, 4, 2.5, paper)
        if yawn > 0 {
            oval(&face, 0, 10 + 4 * yawn, 4 + 7 * yawn, 13 * yawn, paper)
            oval(&face, 0, 17, 6 * yawn, 2 * yawn, pen)
        }

        if self == .catchFile {
            var sheet = g
            let flight = ramp(0.15, 0.47)
            let lower = ramp(0.54, 0.84)
            sheet.opacity = ramp(0.15, 0.23) - ramp(0.73, 0.85)
            sheet.translateBy(x: 151 - 35 * flight - 25 * lower, y: 16 + 25 * flight + 33 * lower)
            sheet.rotate(by: .degrees(32 - 17 * flight - 23 * lower))
            var file = Path()
            file.move(to: CGPoint(x: -10, y: -14))
            for point in [(3, -14), (11, -6), (11, 14), (-10, 14)] {
                file.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            file.closeSubpath()
            sheet.fill(file, with: paper)
            file.move(to: CGPoint(x: 3, y: -14))
            file.addLine(to: CGPoint(x: 3, y: -6))
            file.addLine(to: CGPoint(x: 11, y: -6))
            stroke(&sheet, file, 2.4, pen)
            for y in [0, 5] {
                var rule = Path()
                rule.move(to: CGPoint(x: -5, y: y))
                rule.addLine(to: CGPoint(x: y == 0 ? 6 : 2, y: y))
                stroke(&sheet, rule, 1.7, pen)
            }
        } else if self == .unplug {
            var cable = g
            cable.opacity = ramp(0.02, 0.14) - ramp(0.74, 0.92)
            let socket = 132 - 44 * pull
            var cord = Path()
            cord.move(to: CGPoint(x: 73, y: 77))
            cord.addCurve(to: CGPoint(x: socket, y: 66),
                          control1: CGPoint(x: 104 + 34 * pull, y: 77),
                          control2: CGPoint(x: 78 - 12 * pull, y: 66 - 43 * pull))
            stroke(&cable, cord, 3, pen)
            cable.translateBy(x: socket, y: 66)
            cable.rotate(by: .degrees(-10 - 20 * sin(.pi * pull)))
            cable.fill(Path(roundedRect: CGRect(x: 0, y: -6, width: 15, height: 12), cornerRadius: 3), with: pen)
            stroke(&cable, Path(CGRect(x: 15, y: -4, width: 9, height: 8)), 2, pen)
            oval(&cable, 20, 0, 2.5, 2.5, pen)
        }

        let paws = ramp(0.065, 0.18) - ramp(0.84, 0.95)
        for sign in [-1.0, 1.0] {
            let tug = self == .unplug && sign > 0 ? ramp(0.13, 0.29) - ramp(0.67, 0.80) : 0
            let lift = sign > 0 ? reach : 0
            let px = x + sign * 20 + 28 * lift + (52 - 44 * pull) * tug
            let py = baseline - 26 * lift - 10 * tug
            if lift + tug > 0 {
                var arm = Path()
                arm.move(to: CGPoint(x: x + 18, y: 76))
                arm.addQuadCurve(to: CGPoint(x: px, y: py), control: CGPoint(x: px - 7, y: 77))
                stroke(&g, arm, 9, pen)
            }
            oval(&g, px, py, 19 * paws, 20 * paws, paper)
            oval(&g, px, py, 15 * paws, 16 * paws, pen)
            for dx in [-2.0, 2.0] { oval(&g, px + dx, py + 5, 1.4 * paws, 4 * paws, paper) }
        }
    }
}
