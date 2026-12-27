import SwiftUI

// Resolve simultaneous events once. A disconnect always beats a late receipt.
struct CatSignals: Equatable {
    var online, trouble, transferring, syncing, added, dark: Bool
    var delivered: ObjectIdentifier?
    var complete: Bool

    func action(after old: Self, quickReturn: Bool, resting: Bool) -> CatScene? {
        if old.online && !online { return .unplug }
        if trouble && !old.trouble { return .puzzle }
        if online && !old.online { return quickReturn ? .reconnect : .peek }
        if online && ((delivered != nil && delivered != old.delivered) || (complete && !old.complete)) {
            return .catchFile
        }
        if online && old.syncing && !syncing && added { return .photo }
        if !transferring && resting { return .retreat }
        if dark && !old.dark { return .night }
        return nil
    }
}

struct SidebarCat: View {
    @ObservedObject var model: DesktopModel
    let ink: Ink
    @Environment(\.workspaceMotionActive) private var motionActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scene: CatScene?
    @State private var start = Date.distantPast
    @State private var disconnected = Date.distantPast
    @State private var origin: CatPose?
    @State private var asleep = false
    @State private var gaze: CGPoint?
    @State private var twitch = false

    private var active: Bool { motionActive && !reduceMotion }
    private var canNap: Bool {
        active && !model.status.online && !model.status.multiple && !model.detecting &&
        !model.failed && !model.showingHelp
    }
    private var signals: CatSignals {
        let phone = model.status
        return CatSignals(online: phone.online, trouble: model.failed || phone.multiple || phone.mirror == "failed",
                          transferring: model.transferring, syncing: phone.syncing,
                          added: phone.photos.hasPrefix("新增 ") && phone.newPhotoCount > 0, dark: ink.dark,
                          delivered: model.batch.flatMap { $0.complete ? ObjectIdentifier($0) : nil },
                          complete: model.transferOutcome == .complete)
    }
    private var waiting: Bool { active && model.status.online && model.transferring }

    private func play(_ next: CatScene) {
        guard active else { return }
        let now = Date.now
        origin = scene.map { $0.pose(at: now.timeIntervalSince(start) / $0.duration, from: origin) }
        start = now
        asleep = false
        scene = next
    }

    var body: some View {
        ZStack {
            if active, let scene {
                KeyframeAnimator(initialValue: 0.0, trigger: twitch) { ear in
                    TimelineView(.animation(minimumInterval: 1.0 / 24, paused: asleep)) { tick in
                        let phase = asleep ? 1 : tick.date.timeIntervalSince(start) / scene.duration
                        Canvas { context, size in
                            scene.draw(in: &context, size: size, phase: phase, ink: ink, from: origin,
                                       gaze: gaze, ear: ear)
                        }
                    }
                } keyframes: { _ in
                    CubicKeyframe(1, duration: 0.09)
                    CubicKeyframe(-0.4, duration: 0.08)
                    CubicKeyframe(0, duration: 0.14)
                }
                .transition(.identity)
                .overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).onContinuousHover { value in
                            switch value {
                            case .active(let location):
                                if gaze == nil { twitch.toggle() }
                                gaze = CGPoint(x: 2 * location.x / max(1, geo.size.width) - 1,
                                               y: 2 * location.y / max(1, geo.size.height) - 1)
                            case .ended: gaze = nil
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 168, maxHeight: 96)
        .accessibilityHidden(true)
        .onChange(of: active) {
            if !active { scene = nil; gaze = nil; disconnected = .distantPast }
        }
        .onChange(of: signals) { old, new in
            guard active else { return }
            if old.online && !new.online { disconnected = .now }
            if let next = new.action(after: old, quickReturn: Date.now.timeIntervalSince(disconnected) < 4,
                                     resting: scene == .waiting) {
                play(next)
            }
        }
        .task(id: scene == nil && waiting) {
            guard scene == nil && waiting else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if scene == nil && waiting { play(.waiting) }
        }
        .task(id: active ? start : .distantPast) {
            guard active, let scene else { return }
            do {
                try await Task.sleep(for: .seconds(scene.duration))
                if scene == .waiting && waiting {
                    // No running display clock between tail swishes.
                    asleep = true
                    try await Task.sleep(for: .seconds(7))
                    if waiting { play(.waiting) }
                } else {
                    self.scene = nil
                    gaze = nil
                }
            } catch { return }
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

// Carry a single sample across interruptions, never a chain of previous visits.
struct CatPose: Equatable {
    var x, rise, tilt, ledge, paws, rest, reach, pull, cord, tug, blink: Double
}

enum CatScene: CaseIterable {
    case peek, catchFile, unplug, yawn, puzzle, waiting, photo, night, reconnect, retreat

    var duration: Double {
        switch self {
        case .peek: 1.9
        case .catchFile, .reconnect: 2.2
        case .unplug, .puzzle, .photo: 2.4
        case .yawn: 2.8
        case .night, .waiting: 1.6
        case .retreat: 0.46
        }
    }

    private func smooth(_ value: Double) -> Double {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }

    func pose(at t: Double, from origin: CatPose? = nil) -> CatPose {
        func ramp(_ a: Double, _ b: Double) -> Double { smooth((t - a) / (b - a)) }
        let blend = ramp(0, self == .retreat ? 1 : 0.25)
        func move(_ key: KeyPath<CatPose, Double>, _ target: Double) -> Double {
            guard let origin else { return target }
            return origin[keyPath: key] * (1 - blend) + target * blend
        }
        let hidden = self == .retreat
        let rest = self == .waiting
        let entering = origin == nil
        let socket = self == .unplug || self == .reconnect || self == .puzzle
        let glance = ramp(0.25, 0.43) - ramp(0.58, 0.72)
        let surprise = self == .reconnect ? ramp(0.08, 0.25) - ramp(0.25, 0.44) : 0
        let reach = self == .catchFile || self == .photo ? ramp(0.22, 0.47) - ramp(0.54, 0.78) : 0
        let pull = self == .unplug ? ramp(0.28, 0.73)
            : self == .reconnect ? (origin?.pull ?? 1) * (1 - ramp(0.22, 0.55)) : 0
        let x = self == .peek || self == .yawn || self == .night ? 83.0 : 60.0
        let tilt = self == .puzzle ? 19.0 : socket ? 12 : -10
        let blink = self == .night ? ramp(0.22, 0.34) - ramp(0.55, 0.74)
            : ramp(0.60, 0.63) - ramp(0.64, 0.69)
        return CatPose(
            x: move(\.x, hidden ? origin?.x ?? x : x + (rest ? 0 : 4 * glance) - 6 * surprise),
            rise: move(\.rise, hidden ? 0 : (entering ? ramp(0.025, 0.25) : 1)
                        * (rest ? 0.83 : 1) - (rest ? 0 : ramp(0.76, 0.98)) + 0.10 * surprise),
            tilt: move(\.tilt, rest ? -13 : tilt * glance - 9 * surprise),
            ledge: move(\.ledge, hidden ? 0 : (entering ? ramp(0, 0.13) : 1) - (rest ? 0 : ramp(0.85, 1))),
            paws: move(\.paws, hidden ? 0 : (entering ? ramp(0.065, 0.18) : 1) - (rest ? 0 : ramp(0.84, 0.95))),
            rest: move(\.rest, rest ? ramp(0.05, 0.33) : 0),
            reach: move(\.reach, reach), pull: move(\.pull, pull),
            cord: move(\.cord, socket ? (entering ? ramp(0.02, 0.14) : 1) - ramp(0.74, 0.92) : 0),
            tug: move(\.tug, socket ? (entering ? ramp(0.13, 0.29) : 1) - ramp(0.67, 0.80) : 0),
            blink: move(\.blink, blink))
    }

    // Articulated in a 168 × 96 space. The paws hold the ledge while
    // the head rises behind it, then the right paw tracks the object.
    func draw(in g: inout GraphicsContext, size: CGSize, phase t: Double, ink: Ink,
              from origin: CatPose? = nil, gaze: CGPoint? = nil, ear: Double = 0) {
        guard (t > 0 || origin != nil) && (t < 1 || self == .waiting) else { return }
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

        let pose = pose(at: t, from: origin)
        let glance = ramp(0.25, 0.43) - ramp(0.58, 0.72)
        let yawn = self == .yawn ? ramp(0.23, 0.49) - ramp(0.56, 0.76) : 0
        let (rise, x, reach, pull) = (pose.rise, pose.x, pose.reach, pose.pull)
        let baseline = 79.0
        let ledge = pose.ledge
        if pose.rest > 0 {
            var tail = g
            tail.opacity = pose.rest
            let sway = self == .waiting ? sin(.pi * 2 * t) * pow(sin(.pi * t), 2) : 0
            var path = Path()
            path.move(to: CGPoint(x: x + 11, y: 73))
            path.addCurve(to: CGPoint(x: 131 + 12 * sway, y: 49 - 6 * sway),
                          control1: CGPoint(x: 112, y: 69), control2: CGPoint(x: 124, y: 83))
            path.addQuadCurve(to: CGPoint(x: 146 + 15 * sway, y: 44 - 5 * sway),
                              control: CGPoint(x: 138 + 15 * sway, y: 29 - 6 * sway))
            stroke(&tail, path, 10, pen)
            oval(&tail, x + 28, 70, 60, 16, pen)
        }
        var line = Path()
        line.move(to: CGPoint(x: 84 - 72 * ledge, y: baseline))
        line.addLine(to: CGPoint(x: 84 + 72 * ledge, y: baseline))
        stroke(&g, line, 2, pen)

        var face = g
        face.clip(to: Path(CGRect(x: 0, y: 0, width: 168, height: baseline)))
        face.translateBy(x: x, y: 126 - 70 * rise - 4 * yawn - 3 * reach)
        face.rotate(by: .degrees(pose.tilt + 4 * (1 - rise)))
        var head = Path()
        head.move(to: CGPoint(x: -28, y: -10))
        head.addQuadCurve(to: CGPoint(x: -12, y: -23), control: CGPoint(x: -40 - 8 * ear, y: -50 - 5 * glance + 6 * ear))
        head.addQuadCurve(to: CGPoint(x: 10, y: -23), control: CGPoint(x: 0, y: -27))
        head.addQuadCurve(to: CGPoint(x: 29, y: -10), control: CGPoint(x: 35 + 4 * ear, y: -54 + 5 * yawn))
        head.addCurve(to: CGPoint(x: 0, y: 28), control1: CGPoint(x: 42, y: 15), control2: CGPoint(x: 22, y: 28))
        head.addCurve(to: CGPoint(x: -28, y: -10), control1: CGPoint(x: -23, y: 28), control2: CGPoint(x: -39, y: 14))
        face.fill(head, with: pen)
        let closed = max(pose.blink, yawn, gaze == nil ? pose.rest * 0.86 : 0)
        let wide = self == .reconnect ? 1 + 0.23 * (ramp(0.14, 0.25) - ramp(0.31, 0.5)) : 1
        for sign in [-1.0, 1.0] {
            var eye = face
            eye.translateBy(x: sign * 11, y: -3)
            eye.scaleBy(x: wide, y: wide * (1 - 0.86 * closed))
            oval(&eye, 0, 0, 11, 14, paper)
            if closed < 0.8 {
                let dx = self == .peek ? 2.4 - 4.8 * glance : 2.5 * max(glance, reach, pose.tug)
                let dy = pose.cord > 0 ? 2.6 : -1.8 * glance
                oval(&eye, gaze.map { $0.x * 2.6 } ?? dx, gaze.map { $0.y * 3 } ?? dy, 5, 7, pen)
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
        } else if self == .photo {
            var photo = g
            photo.opacity = reach
            photo.translateBy(x: 96 + 19 * reach, y: 76 - 36 * reach)
            photo.rotate(by: .degrees(-12 + 21 * reach))
            let border = Path(roundedRect: CGRect(x: -18, y: -14, width: 36, height: 29), cornerRadius: 2)
            photo.fill(border, with: paper)
            stroke(&photo, border, 2, pen)
            oval(&photo, 8, -6, 5, 5, pen)
            var mountains = Path()
            mountains.move(to: CGPoint(x: -14, y: 9))
            for point in [(-5, -6), (3, 5), (8, 0), (14, 9)] {
                mountains.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            photo.fill(mountains, with: pen)
        }
        if self == .puzzle {
            var question = g
            question.opacity = ramp(0.28, 0.42) - ramp(0.65, 0.8)
            question.draw(Text("?").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(ink.text),
                          at: CGPoint(x: 126, y: 38 - 9 * glance))
        }
        if pose.cord > 0 {
            var cable = g
            cable.opacity = pose.cord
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

        let paws = pose.paws
        for sign in [-1.0, 1.0] {
            let tug = sign > 0 ? pose.tug : 0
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
