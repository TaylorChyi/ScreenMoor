import SwiftUI

enum HelpDemo: CaseIterable {
    case authorise, usb, status, replug, offline, refresh, sidebar
    case browse, save, add, latest, sync, library, copies
    case upload, download, edit, stream, search, organise, delete
    case start, control, capture, waiting, privacy, toolbar, stop

    var keyFrame: Int {
        switch self {
        case .status, .library, .stop: 4
        case .browse, .control, .capture, .upload, .download, .refresh, .latest: 2
        default: 3
        }
    }
}

struct HelpCarousel: Equatable {
    static let frames = 0...4
    private(set) var selection = 0
    private(set) var frame = 0
    private(set) var stopped = false

    mutating func hold(_ index: Int, at position: Int) {
        selection = index
        frame = position
        stopped = true
    }

    mutating func resume() { stopped = false }

    mutating func advance(count: Int) {
        guard !stopped else { return }
        if frame == Self.frames.upperBound {
            selection = (selection + 1) % count
            frame = 0
        } else {
            frame += 1
        }
    }
}

// Advance the slides and their local gestures from the same playhead.
// Keeping just the start and pause times avoids updating the whole panel on every tick.
struct HelpTiming {
    static let duration = 1.75
    private var elapsed = 0.0
    private(set) var start: Date?

    var remaining: Double { Self.duration - elapsed }

    func progress(at date: Date) -> Double {
        let delta = start.map { max(0, date.timeIntervalSince($0)) } ?? 0
        return min(1, (elapsed + delta) / Self.duration)
    }

    mutating func play(at date: Date) { start = date }

    mutating func pause(at date: Date) {
        elapsed = progress(at: date) * Self.duration
        start = nil
    }

    // A manual jump should show the gesture at its most legible point.
    static var keyPose: Self { Self(elapsed: duration / 2) }

    // Give the item time to appear at the source and settle at its destination.
    static func travel(_ progress: Double) -> Double {
        let x = min(1, max(0, (progress - 0.12) / 0.76))
        return x * x * (3 - 2 * x)
    }
}

struct HelpPlayer: View {
    let article: HelpArticle
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.workspaceMotionActive) private var motionActive
    @State private var visible = false
    @State private var carousel = HelpCarousel()
    @State private var timing = HelpTiming()
    private var topic: HelpArticle.Topic { article.topics[carousel.selection] }
    private var running: Bool { visible && motionActive && !carousel.stopped }

    private func hold(_ index: Int, at frame: Int) {
        if index != carousel.selection || frame != carousel.frame {
            timing = .keyPose
        } else {
            timing.pause(at: .now)
        }
        carousel.hold(index, at: frame)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(article.topics.indices, id: \.self) { index in
                    let item = article.topics[index]
                    let selected = carousel.selection == index
                    Button {
                        hold(index, at: selected ? carousel.frame : item.demo.keyFrame)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).frame(width: 18)
                            Text(item.label).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 14)).padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(minHeight: 46).foregroundStyle(selected ? ink.text : ink.muted)
                        .fontWeight(selected ? .medium : .regular).contentShape(Rectangle())
                    }
                    .buttonStyle(HoverRow(selected: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(item.detail).help(item.detail)
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in min(310, width * 0.365) }
            VStack(spacing: 0) {
                HelpScene(demo: topic.demo, frame: carousel.frame, ink: ink, timing: timing)
                    .id(topic.demo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { hold(carousel.selection, at: carousel.frame) }
                controls
            }
            .frame(minWidth: 308, minHeight: 322)
            .padding(.vertical, 12)
            .background(ink.side, in: RoundedRectangle(cornerRadius: 16))
            .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        }
        .onChange(of: reduced, initial: true) { _, value in
            if value { hold(carousel.selection, at: topic.demo.keyFrame) }
        }
        .task(id: running ? carousel : nil) {
            guard running else { timing.pause(at: .now); return }
            let position = carousel
            timing.play(at: .now)
            do { try await Task.sleep(for: .seconds(timing.remaining)) } catch { return }
            guard !Task.isCancelled && position == carousel && running else { return }
            timing = HelpTiming()
            withAnimation(reduced ? nil : .smooth(duration: 0.46)) {
                carousel.advance(count: article.topics.count)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ForEach(HelpCarousel.frames, id: \.self) { index in
                Button {
                    hold(carousel.selection, at: index)
                } label: {
                    Circle().fill(index == carousel.frame ? ink.text : ink.text.opacity(0.2))
                        .frame(width: 6, height: 6)
                        .frame(width: 22, height: 26).contentShape(Rectangle())
                }
                .accessibilityLabel(ui("第 \(index + 1) 步", "Step \(index + 1)"))
                .accessibilityAddTraits(carousel.frame == index ? .isSelected : [])
            }
        }
        .padding(.horizontal, 32)
        .overlay(alignment: .trailing) {
            if carousel.stopped {
                let label = ui("继续轮播", "Resume slideshow")
                Button { carousel.resume() } label: {
                    Image(systemName: "play.fill").frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .accessibilityLabel(label).help(label)
            }
        }
        .buttonStyle(HoverRow()).font(.system(size: 12)).foregroundStyle(ink.muted)
    }
}

private struct HelpScene: View {
    let demo: HelpDemo
    let frame: Int
    let ink: Ink
    let timing: HelpTiming
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Only the drawing in motion needs a display clock. Grids and labels stay still.
    private func motion<Content: View>(@ViewBuilder _ draw: @escaping (Double) -> Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduced || timing.start == nil)) { tick in
            draw(reduced ? 0.5 : timing.progress(at: tick.date))
        }
    }

    // Only information that the demonstration cannot show on its own.
    private var note: String? {
        switch demo {
        case .usb: ui("下拉手机通知栏，打开 USB 连接方式。", "Swipe down on your phone and open the USB notification.")
        case .replug: ui("拔线重连，再选「传输文件」。", "Reconnect the cable and choose File transfer.")
        case .offline: ui("只接一台手机。解锁后允许 USB 调试。", "Connect one phone, unlock it and allow USB debugging.")
        case .latest: ui("刷新不会导入照片。仅存云端或隐藏的项目可能不显示。", "Refreshing does not import photos. Hidden or cloud-only items may be missing.")
        case .sync: ui("在「导入」中同步全部相册，新增原件存入「华为手机」。", "Use Import to sync all albums. New originals go to the Huawei Phone album.")
        case .library: ui("接入系统图库所在的硬盘，允许完整访问「照片」。将图库完整路径写入", "Connect the drive and allow full Photos access. Save the library path in")
        case .copies: ui("已导入的原件会跳过。删除只影响当前设备。", "Previously imported originals are skipped. Deletions stay on one device.")
        case .stream: ui("支持的视频可直接播放。其他需完整下载的文件超过 64 MB 时，先存到 Mac。", "Supported videos stream directly. Save other files over 64 MB to your Mac if a full copy is needed.")
        case .search: ui("仅显示公共文件。⌘F 只搜索当前文件夹。", "Only public files appear. ⌘F searches the current folder.")
        case .organise: ui("遇到重名会停止传输。按 Return 改名后重试。", "A name conflict stops the transfer. Press Return to rename and try again.")
        case .delete: ui("不能撤销。文件会永久删除，请先保存副本。这里不能删除文件夹。", "Deletion is permanent. Save a copy first. Folders cannot be deleted here.")
        case .waiting: ui("解锁手机并回到桌面。仍无画面时，在工作台重启投屏。", "Unlock your phone and return home. Restart mirroring if the screen stays blank.")
        case .privacy: ui("在手机上离开受保护页面，投屏会自动恢复。", "Leave the protected screen on your phone. Mirroring resumes automatically.")
        case .toolbar: ui("点「查看投屏」，将指针移到工具栏停靠的边缘。", "Click View mirror and move the pointer to the edge where the toolbar is docked.")
        case .stop: ui("可以。结束投屏后保持数据线连接。", "Yes. Keep the cable connected after you stop mirroring.")
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let note {
                VStack(spacing: 3) {
                    Text(note).fixedSize(horizontal: false, vertical: true)
                    if demo == .library {
                        Text("~/.puralink/photos-library.path").font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .font(.system(size: 13)).lineSpacing(2).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.top, 6)
            }
            GeometryReader { bounds in
                let scale = min(1.32, bounds.size.width / 366, bounds.size.height / 236)
                illustration.scaleEffect(scale)
                    .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
            }.frame(minHeight: 208).accessibilityHidden(true)
        }.foregroundStyle(ink.text)
    }

    private var phoneSettings: Bool {
        switch demo {
        case .authorise, .offline, .usb, .replug: true
        default: false
        }
    }

    private var unplugged: Bool {
        (demo == .replug && frame == 1) || (demo == .authorise && frame < 2)
    }

    // The laptop, phone, pointer and cable share a single coordinate system.
    private var illustration: some View {
        ZStack {
            desk
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(0..<3) { _ in Circle().fill(ink.muted).frame(width: 5, height: 5) }
                    Spacer()
                    Text("ScreenMoor").font(.system(size: 10, weight: .semibold))
                    Spacer()
                    Color.clear.frame(width: 23, height: 1)
                }.padding(.horizontal, 10).frame(height: 21).background(ink.side)
                screen.frame(width: 236, height: 132)
            }
            .frame(width: 236, height: 153).background(ink.paper)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(ink.text, lineWidth: 4) }
            .rotationEffect(.degrees(-2.5)).position(x: 142, y: 105)
            handset
                .rotationEffect(.degrees(phoneSettings ? 3 : 5))
                .position(x: phoneSettings ? 260 : 307, y: phoneSettings ? 105 : 120)
            Capsule().fill(ink.text).frame(width: 6, height: phoneSettings ? 16 : 12)
                .position(x: phoneSettings ? 255 : 300, y: phoneSettings ? (unplugged ? 218 : 209) : 197)
            if let direction { travellingItem(direction: direction) }
        }.font(.system(size: 12, weight: .medium)).frame(width: 366, height: 236)
    }

    private var desk: some View {
        Canvas { g, _ in
            let pen = GraphicsContext.Shading.color(ink.text)
            func line(_ points: [CGPoint], width: CGFloat = 2, fill: Color? = nil) {
                var path = Path()
                path.addLines(points)
                if let fill { path.closeSubpath(); g.fill(path, with: .color(fill)) }
                g.stroke(path, with: pen, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            g.fill(Path(ellipseIn: CGRect(x: 10, y: 193, width: 334, height: 14)), with: .color(ink.text.opacity(0.075)))
            let plugX: CGFloat = phoneSettings ? 255 : 300
            var cable = Path()
            cable.move(to: CGPoint(x: 163, y: 191))
            cable.addCurve(to: CGPoint(x: 213, y: 222), control1: CGPoint(x: 191, y: 221), control2: CGPoint(x: 128, y: 226))
            cable.addQuadCurve(to: CGPoint(x: plugX, y: phoneSettings ? 216 : 210), control: CGPoint(x: plugX, y: 222))
            g.stroke(cable, with: pen, lineWidth: 2.6)
            if !phoneSettings { line([.init(x: plugX, y: 211), .init(x: plugX, y: 197)], width: 4) }
            line([.init(x: 26, y: 185), .init(x: 260, y: 175), .init(x: 284, y: 189),
                  .init(x: 279, y: 194), .init(x: 18, y: 203), .init(x: 7, y: 198)], width: 2.6, fill: ink.paper)
            line([.init(x: 8, y: 198), .init(x: 283, y: 189)], width: 2)
            line([.init(x: 45, y: 189), .init(x: 239, y: 182)], width: 2.6)
            line([.init(x: 122, y: 191), .init(x: 163, y: 189.5)], width: 1.6)
            if frame == 4 && !phoneSettings && demo != .delete {
                line([.init(x: 331, y: 39), .init(x: 337, y: 27)], width: 3)
                line([.init(x: 343, y: 47), .init(x: 355, y: 42)], width: 3)
            }
        }
    }

    private var handset: some View {
        VStack(spacing: 5) {
            HStack(spacing: 2) {
                Circle().frame(width: 3, height: 3)
                Capsule().frame(width: 12, height: 3)
            }.foregroundStyle(ink.text)
            if phoneSettings {
                settings.frame(width: 138, height: 152)
            } else {
                VStack(spacing: 6) { phoneScreen }.frame(width: 64, height: 108).clipped()
            }
            Capsule().fill(ink.text).frame(width: 24, height: 2)
        }
        .frame(width: phoneSettings ? 146 : 78, height: phoneSettings ? 198 : 144).background(ink.paper)
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).stroke(ink.text, lineWidth: 4) }
        .overlay(alignment: .trailing) {
            VStack(spacing: 7) {
                Capsule().frame(width: 3, height: 20)
                Capsule().frame(width: 3, height: 10)
            }.foregroundStyle(ink.text).offset(x: 4, y: -14)
        }
        .background(RoundedRectangle(cornerRadius: 18).fill(ink.side).padding(-5))
        .offset(y: unplugged ? -3 : 0)
    }

    @ViewBuilder private var screen: some View {
        switch demo {
        case .authorise, .usb, .replug, .offline:
            VStack(spacing: 10) {
                if demo == .offline && frame == 4 {
                    command(ui("重新连接", "Reconnect"), icon: "arrow.clockwise", pointing: true)
                } else if unplugged {
                    Image(systemName: "cable.connector").font(.largeTitle)
                } else {
                    smile
                    if frame == 4 { connected }
                }
            }.offset(x: -35)
        case .status, .refresh, .sidebar: connection
        case .browse, .save, .add, .latest, .sync, .library, .copies: gallery
        case .upload, .download, .edit, .stream, .search, .organise, .delete: files
        case .start, .control, .capture, .waiting, .privacy, .toolbar, .stop: mirror
        }
    }

    // All four prints use the same ink, including the original USB Cat drawing.
    private func printPhoto(_ index: Int, selected: Bool = false, phase: Double? = nil) -> some View {
        Canvas { g, size in
            let scale = min(size.width, size.height) / 100
            g.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 100 * scale) / 2)
            g.scaleBy(x: scale, y: scale)
            if index == 1 {
                g.withCGContext { context in
                    USBCat.render(in: CGRect(x: -2, y: -4, width: 104, height: 104),
                                  seconds: phase.map { $0 * USBCat.period } ?? 0.05, context: context,
                                  ink: CGColor(gray: ink.dark ? 0.93 : 0.12, alpha: 1),
                                  paper: CGColor(gray: ink.dark ? 0.145 : 0.97, alpha: 1))
                }
                return
            }
            let t = phase ?? 0
            let lift = (1 - cos(2 * .pi * t)) / 2
            let blink = max(0, 1 - abs(t - 0.72) * 12)
            let pen = GraphicsContext.Shading.color(ink.text)
            let paper = GraphicsContext.Shading.color(ink.side)
            var path = Path()
            func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: .init(x: x, y: y)) }
            func bend(_ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                path.addCurve(to: .init(x: x, y: y), control1: .init(x: ax, y: ay), control2: .init(x: bx, y: by))
            }
            func stroke(_ width: CGFloat = 3.5) {
                g.stroke(path, with: pen, style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
                path = Path()
            }
            func fill(_ light: Bool = false) {
                path.closeSubpath()
                g.fill(path, with: light ? paper : pen)
                path = Path()
            }
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, light: Bool = false) {
                g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), with: light ? paper : pen)
            }
            func eye(_ x: CGFloat, _ y: CGFloat, size: CGFloat) {
                let open = 1 - 0.86 * blink
                oval(x, y + size * 0.61 * (1 - open), size, size * 1.22 * open, light: true)
                oval(x + size * (0.12 + 0.24 * lift), y + size * (0.61 - 0.33 * open),
                     size * 0.44, size * 0.61 * open)
            }
            switch index {
            case 0:
                // Peeking over a ledge, with one paw just higher than the other.
                let ledge = g
                g.translateBy(x: 3 * lift, y: -6 * lift)
                move(20,73); bend(12,64,12,52,17,44)
                bend(10,17,13,12,34,26); bend(40,23,45,22,50,22)
                bend(63,1,70,5,73,30); bend(88,41,91,64,77,74)
                bend(64,82,33,83,20,73); fill()
                eye(31,43,size:15); eye(52,38,size:14)
                move(14,64); bend(20,61,25,61,32,61)
                move(17,71); bend(24,67,29,66,34,66)
                move(68,54); bend(73,51,78,49,86,48)
                move(69,59); bend(75,57,80,56,87,56)
                g.stroke(path, with: paper, style: .init(lineWidth: 2, lineCap: .round))
                path = Path()
                g = ledge
                move(8,82); bend(34,82,68,81,92,81); stroke(3)
                oval(21,69,21,24,light: true); oval(23,71,17,20)
                oval(60,66,21,24,light: true); oval(62,68,17,20)
            case 2:
                // A sleeping kitten with its tail curled around its nose.
                move(18,68); bend(9,46,28,21-6*lift,58,23-6*lift)
                bend(92,23-6*lift,105,65,81,78); bend(66,88,26,84,18,68); fill()
                move(15,69); bend(9,64,8,57,11,51)
                bend(6,31,10,29,23,40); bend(27,38,33,38,36,39)
                bend(49,26,52,31,49,48); bend(57,57,54,66,51,71)
                g.stroke(path, with: paper, style: .init(lineWidth: 4, lineJoin: .round))
                bend(34,80,21,77,15,69); fill()
                move(17,57); bend(19,61,22,61,25,58)
                move(33,59); bend(36,63,40,63,43,59)
                move(76,49); bend(80,65,66,74,47,71)
                bend(25,67,21,77,27,83)
                g.stroke(path, with: paper, style: .init(lineWidth: 2.7, lineCap: .round))
                path = Path()
                for (x, y, w) in [(CGFloat(28), CGFloat(22), CGFloat(7)), (39, 9, 10)] {
                    let y = y - lift * (w == 7 ? 4 : 7)
                    let x = x + lift * (w == 7 ? 2 : 5)
                    move(x,y)
                    path.addLine(to: .init(x: x+w, y: y-2))
                    path.addLine(to: .init(x: x+1, y: y+w))
                    path.addLine(to: .init(x: x+w+1, y: y+w-2))
                }
                stroke(2.6)
            default:
                // Front paws stretched forwards, hindquarters high, tail hooked.
                let curl = 12 * sin(2 * .pi * t)
                move(70,44); bend(93,43,96+curl/2,12,80+curl,13)
                bend(71+curl,13,71+curl,25,78+curl,23); stroke(8)
                move(34,62); bend(50,57,49,31,66,32)
                bend(79,32,82,49,79,62); bend(78,74,89,75,85,81)
                bend(82,85,75,84,73,80); bend(69,72,69,63,66,61)
                bend(66,70,74,76,70,81); bend(65,85,60,82,59,77)
                bend(56,68,59,63,57,61); bend(53,71,45,78,35,78)
                bend(24,78,8,82,8,76); bend(8,70,15,71,22,70); fill()
                move(42,76); bend(38,85,14,89,15,83)
                bend(15,79,27,80,32,78); fill()
                g.translateBy(x: -2 * lift, y: 5 * lift)
                move(15,61); bend(10,40,13,38,25,47)
                bend(29,46,32,46,35,47); bend(49,37,51,42,47,58)
                bend(53,78,13,81,15,61); fill()
                eye(21,56,size:7); eye(32,56,size:7)
            }
        }
        .background(ink.side, in: RoundedRectangle(cornerRadius: 7))
        .overlay { if selected { RoundedRectangle(cornerRadius: 7).strokeBorder(ink.text, lineWidth: 2) } }
    }

    private func ripple(_ progress: Double) -> some View {
        let wave = min(1, max(0, (progress - 0.21) / 0.43))
        return Circle().stroke(ink.text, lineWidth: 1.4)
            .frame(width: 26, height: 26)
            .scaleEffect(0.32 + wave)
            .opacity(reduced ? 0 : sin(.pi * wave) * 0.7)
    }

    private var touch: some View {
        motion { progress in
            Circle().fill(ink.text.opacity(0.18)).stroke(ink.muted, lineWidth: 1.2)
                .frame(width: 20, height: 20)
                .scaleEffect(1 - 0.26 * max(0, 1 - abs(progress - 0.25) * 8))
                .overlay { ripple(progress) }
        }
    }

    private var arrow: some View {
        Image(systemName: "cursorarrow").font(.system(size: 14, weight: .medium))
            .foregroundStyle(ink.text).shadow(color: ink.paper, radius: 1).shadow(color: ink.paper, radius: 1)
    }

    private var pointer: some View {
        motion { progress in
            let press = max(0, 1 - abs(progress - 0.25) * 8)
            arrow
                .scaleEffect(1 - 0.2 * press, anchor: .topLeading)
                .background { ripple(progress).offset(x: -4, y: -6) }
        }
    }

    private func key(_ name: String, pressed: Bool = false) -> some View {
        Text(name).font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8).frame(height: 23)
            .foregroundStyle(pressed ? ink.paper : ink.text)
            .background(pressed ? ink.text : ink.side, in: RoundedRectangle(cornerRadius: 6))
    }

    private func command(_ title: String, icon: String, pointing: Bool = false) -> some View {
        Label(title, systemImage: icon)
            .padding(.horizontal, 9).frame(height: 26)
            .foregroundStyle(ink.paper).background(ink.text, in: RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .bottomTrailing) {
                if pointing { pointer.offset(x: -3, y: 8) }
            }
    }

    private var smile: some View {
        Canvas { g, _ in
            for x in [7, 29] {
                g.fill(Path(ellipseIn: CGRect(x: x, y: 3, width: 5, height: 9)), with: .color(ink.text))
            }
            var mouth = Path()
            mouth.move(to: .init(x: 12, y: 19))
            mouth.addQuadCurve(to: .init(x: 29, y: 19), control: .init(x: 20, y: 29))
            g.stroke(mouth, with: .color(ink.text), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }.frame(width: 41, height: 30)
    }

    private var miniGrid: some View {
        VStack(spacing: 4) {
            ForEach(0..<2) { row in
                HStack(spacing: 4) {
                    ForEach(0..<2) { col in
                        printPhoto(2 * row + col).frame(width: 26, height: 26)
                    }
                }
            }
        }
    }

    @ViewBuilder private var phoneScreen: some View {
        switch demo {
        case .browse, .save, .sync: miniGrid
        case .add:
            if frame >= 3 { printPhoto(3).frame(width: 54, height: 54) } else { miniGrid }
        case .latest: printPhoto(1).frame(width: 54, height: 54)
        case .copies:
            if frame < 3 { printPhoto(1).frame(width: 54, height: 54) } else { Image(systemName: "trash") }
        case .download, .upload, .stop, .delete, .organise, .edit, .search:
            Image(systemName: "folder")
            if (demo != .upload || frame >= 3) && (demo != .delete || frame < 4) {
                Image(systemName: "doc.text").font(.title2)
                Text(sampleName + (demo == .edit ? ".txt" : ".pdf")).font(.caption)
            }
        case .stream:
            motion { printPhoto(frame % 4, phase: $0).frame(width: 56, height: 56) }
        case .privacy, .waiting, .start:
            if frame < 2 { Image(systemName: "lock").font(.title2) } else { smile }
        case .control:
            if frame == 2 { Text(ui("你好", "Hello")) } else { smile }
        case .capture, .toolbar: printPhoto(1).frame(width: 54, height: 54)
        default: smile
        }
    }

    private var direction: CGFloat? {
        switch demo {
        case .upload, .add: -1
        case .download, .sync: 1
        default: nil
        }
    }

    private func travellingItem(direction: CGFloat) -> some View {
        let file = demo == .download || demo == .upload
        return ZStack {
            Image(systemName: direction > 0 ? "arrow.left" : "arrow.right")
                .font(.system(size: 21, weight: .semibold))
                .padding(4).background(ink.paper, in: Circle())
                .position(x: 265, y: 65)
            if frame == 2 {
                motion { progress in
                    let travel = HelpTiming.travel(progress)
                    let lift = sin(.pi * travel)
                    let towardPhone = direction < 0 ? travel : 1 - travel
                    let x = 172 + (307 - 172) * towardPhone
                    Group {
                        if file { Image(systemName: "doc.text.fill").font(.title) }
                        else { printPhoto(demo == .add ? 3 : 1).frame(width: 45, height: 45) }
                    }
                    .padding(4).background(ink.paper, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                    .rotationEffect(.degrees(-10 * direction * lift))
                    .scaleEffect(0.65 + 0.35 * lift)
                    .position(x: x, y: 136 - 22 * lift)
                    .opacity(min(1, 8 * min(progress, 1 - progress)))
                }
            }
        }.opacity(frame >= 1 && frame <= 3 ? 1 : 0)
    }

    private func refreshRow(_ page: Page) -> some View {
        HStack(spacing: 8) {
            Label(page.title, systemImage: page.symbol)
            Spacer()
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(frame >= 3 ? 360 : 0))
                .opacity(frame == 0 ? 0 : 1)
        }
        .padding(.horizontal, 10).frame(width: 192, height: 30)
        .background(ink.side, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .trailing) {
            if frame < 4 {
                Group {
                    if frame == 2 { pointer } else { arrow }
                }.offset(x: frame == 0 ? -78 : -6, y: frame == 2 ? 5 : 12)
            }
        }
    }

    private var connected: some View {
        Label(ui("USB 已连接", "USB connected"), systemImage: "checkmark.circle.fill").foregroundStyle(ink.green)
    }

    private var settings: some View {
        VStack(spacing: 10) {
            switch demo {
            case .authorise, .offline:
                if frame < 2 {
                    Text(ui("开发者选项", "Developer options")).bold()
                    HStack {
                        Text(ui("USB 调试", "USB debugging"))
                        Capsule().fill(frame == 0 ? ink.line : ink.green).frame(width: 31, height: 17)
                            .overlay { Circle().fill(.white).padding(2).offset(x: frame == 0 ? -7 : 7) }
                    }
                } else if frame < 4 {
                    Text(ui("允许 USB 调试？", "Allow USB debugging?"))
                    key(ui("允许", "Allow"), pressed: frame == 3)
                        .overlay(alignment: .bottomTrailing) { if frame == 3 { touch.offset(x: 3, y: 7) } }
                } else { Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(ink.green) }
            default:
                Text(ui("USB 连接方式", "USB connection")).bold()
                if frame < 2 {
                    Image(systemName: "arrow.down").font(.title2).offset(y: frame == 0 ? 0 : 16)
                }
                ForEach([false, true], id: \.self) { transfer in
                    let checked = transfer == (frame >= 3)
                    HStack {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(checked ? ink.green : ink.muted)
                        Text(transfer ? ui("传输文件", "File transfer") : ui("仅充电", "Charge only"))
                    }.frame(width: 132, alignment: .leading)
                        .overlay(alignment: .leading) {
                            if transfer && frame == 3 { touch.offset(x: 6, y: 9) }
                        }
                }.opacity(frame < 2 ? 0 : 1)
            }
        }
    }

    private var connection: some View {
        VStack(spacing: 10) {
            switch demo {
            case .sidebar:
                HStack { Image(systemName: "sidebar.left"); key("⌃⌘S", pressed: frame == 1) }
                HStack { Text(ui("帮助", "Help")); key("⇧⌘/", pressed: frame >= 2) }
                if frame >= 3 { Label(ui("ScreenMoor 帮助", "ScreenMoor Help"), systemImage: "questionmark.circle") }
            default:
                if demo == .refresh { refreshRow(.overview) }
                else { HStack { Text(Page.overview.title).bold(); key("⌘1") } }
                if frame >= 1 { connected }
                if frame >= 2 {
                    HStack(spacing: 14) {
                        Label("82%", systemImage: "battery.75percent")
                        Label("128 GB", systemImage: "internaldrive")
                    }
                }
                if frame == 4 { Text("HarmonyOS").foregroundStyle(ink.muted) }
            }
        }
    }

    @ViewBuilder private var gallery: some View {
        switch demo {
        case .browse, .save: albums
        case .latest:
            VStack(spacing: 12) {
                refreshRow(.gallery)
                HStack {
                    ForEach(0..<3) { i in
                        printPhoto(i).frame(width: 48, height: 48).opacity(i == 1 && frame < 3 ? 0 : 1)
                    }
                }
            }
        case .library:
            VStack(spacing: 12) {
                Image(systemName: frame < 2 ? "externaldrive.badge.exclamationmark" : "externaldrive").font(.title)
                Text(ui("系统照片图库", "System Photo Library")).bold()
                Label(ui("完全访问", "Full access"), systemImage: frame >= 3 ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(frame >= 3 ? ink.green : ink.muted)
            }
        case .copies:
            VStack {
                printPhoto(1).frame(width: 62, height: 62)
                Label(ui("已导入 1 项", "1 imported"), systemImage: "checkmark.circle.fill").foregroundStyle(ink.green)
            }
        default:
            VStack(spacing: 8) {
                HStack {
                    Text(demo == .sync ? ui("全部相册", "All albums") : ui("小猫", "Cats")).bold()
                    if demo == .sync { key("⌘R") }
                    else { command(ui("导入", "Import"), icon: "square.and.arrow.up", pointing: frame == 0) }
                }
                if frame < 2 {
                    key(demo == .sync ? ui("同步全部新增项目到 Apple 照片", "Sync all new items to Apple Photos") : ui("从 Finder 选取…", "Choose from Finder…"), pressed: frame == 1)
                        .minimumScaleFactor(0.82).lineLimit(1)
                } else {
                    HStack {
                        Text(demo == .add ? ui("访达", "Finder") : ui("华为手机", "Huawei Phone"))
                        printPhoto(demo == .add ? 3 : 1).frame(width: 56, height: 56)
                        if frame >= 3 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
                    }
                }
            }
        }
    }

    private var albums: some View {
        let browsing = demo == .browse
        let preview = browsing && (2...3).contains(frame)
        return VStack(spacing: 7) {
            HStack(spacing: 10) {
                Text(frame == 0 && browsing ? ui("全部相册", "All albums") : ui("小猫", "Cats")).bold()
                Image(systemName: "chevron.down").font(.caption)
                if browsing { key(["⌘2", ui("空格", "Space"), "←  →", "→", "Esc"][frame]) }
                else { command(ui("保存原件", "Save originals"), icon: "square.and.arrow.down", pointing: frame == 3) }
            }.frame(height: 26)
            ZStack {
                HStack(spacing: 6) {
                    ForEach(0..<4) { i in
                        let chosen = browsing ? i == (frame == 4 ? 2 : 1) && frame > 0
                            : i == 2 || (i == 0 && frame >= 1) || frame >= 2
                        printPhoto(i, selected: chosen).frame(width: 46, height: 46)
                    }
                }.opacity(preview ? 0 : 1)
                if preview {
                    HStack(spacing: 20) {
                        Image(systemName: "chevron.left")
                        motion { printPhoto(frame-1, phase: $0).frame(width: 88, height: 66) }.id(frame)
                            .transition(.asymmetric(insertion: .offset(x: 31), removal: .offset(x: -31)).combined(with: .opacity))
                        Image(systemName: "chevron.right")
                    }.transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                if browsing && frame == 1 { pointer.offset(x: -15, y: 14) }
                if !browsing && frame < 3 { pointer.offset(x: [37,-66,89][frame], y: 14) }
            }.frame(height: 66)
            if !browsing {
                HStack {
                    if frame < 3 {
                        if frame > 0 { key(frame == 1 ? "⌘" : "⇧") }
                        let count = frame == 0 ? 1 : frame == 1 ? 2 : 4
                        Text(ui("已选 \(count) 项", "\(count) selected"))
                    } else {
                        Label(ui("下载/ScreenMoor", "Downloads/ScreenMoor"), systemImage: "folder")
                        if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
                    }
                }.frame(height: 22)
            }
        }
    }

    private var sampleName: String { ui("旅行", "Trip") }

    private var files: some View {
        VStack(spacing: 10) {
            switch demo {
            case .upload, .download:
                let upload = demo == .upload
                command(upload ? ui("发到手机", "Send to phone") : ui("存到 Mac", "Save to Mac"),
                        icon: upload ? "square.and.arrow.up" : "square.and.arrow.down", pointing: frame == 1)
                HStack {
                    Text(upload || frame >= 3 ? sampleName + ".pdf" : ui("访达", "Finder"))
                    Image(systemName: upload || frame >= 3 ? "doc.text" : "folder").font(.title)
                    if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
                }
                if upload && frame == 0 { key("⌘3") }
            case .edit:
                Label(sampleName + ".txt", systemImage: frame == 4 ? "square.and.pencil" : "doc.text").font(.headline)
                switch frame {
                case 0: key(ui("空格", "Space"))
                case 1: Label(ui("快速查看", "Quick Look"), systemImage: "eye")
                case 2: Label(ui("右键", "Right-click"), systemImage: "computermouse")
                case 3: key(ui("存到下载并打开", "Save to Downloads and Open"), pressed: true)
                default: Label(ui("下载/ScreenMoor", "Downloads/ScreenMoor"), systemImage: "folder")
                }
            case .stream:
                motion { progress in
                    let played = (Double(frame) + progress) / Double(HelpCarousel.frames.count)
                    VStack(spacing: 10) {
                        printPhoto(frame % 4, phase: progress).frame(width: 146, height: 74)
                        HStack {
                            Image(systemName: "play.fill").font(.caption)
                            ZStack(alignment: .leading) {
                                Capsule().fill(ink.line).frame(width: 156, height: 3)
                                Capsule().fill(ink.text).frame(width: 5 + 146 * played, height: 3)
                                Circle().frame(width: 10, height: 10)
                                    .overlay { if frame == 2 { arrow.offset(x: 4, y: 7) } }
                                    .offset(x: 146 * played)
                            }
                        }
                    }
                }
            case .search:
                refreshRow(.files)
                HStack { Image(systemName: "magnifyingglass"); Text(frame < 2 ? ui("下载", "Downloads") : sampleName); key("⌘F") }
                if frame >= 3 { Label(sampleName + ".pdf", systemImage: "doc.text") }
            case .organise:
                HStack { Label(sampleName, systemImage: "folder"); key("⇧⌘N") }
                Label(sampleName + (frame < 4 ? ".pdf" : " 2.pdf"), systemImage: "doc.text")
                    .overlay(alignment: .trailing) { if frame == 1 || frame == 2 { pointer.offset(x: 4, y: 8) } }
                    .offset(y: frame == 2 ? -18 : 0)
                if frame >= 3 { key("Return", pressed: frame == 3) }
            default:
                Label(sampleName + ".pdf", systemImage: "doc.text")
                if frame < 2 { command(ui("存到 Mac", "Save to Mac"), icon: "square.and.arrow.down", pointing: frame == 1) }
                else {
                    key("⌘⌫")
                    Label(ui("永久删除", "Delete permanently"), systemImage: "exclamationmark.triangle")
                }
            }
        }
    }

    @ViewBuilder private var mirror: some View {
        HStack(spacing: 12) {
            let landscape = demo == .capture && frame == 4
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(ink.side).strokeBorder(ink.text, lineWidth: 1.8)
                if (demo == .privacy || demo == .waiting || demo == .start) && frame < 2 {
                    Image(systemName: demo == .privacy ? "lock" : "hourglass")
                } else if demo == .stop && frame >= 2 {
                    Image(systemName: "folder").font(.title2)
                } else if demo == .capture || demo == .toolbar {
                    printPhoto(1).frame(width: 44, height: 44)
                        .rotationEffect(.degrees(landscape ? 90 : 0))
                    if demo == .capture && frame == 2 && !reduced {
                        motion { progress in
                            let shutter = max(0, 1 - abs(progress - 0.38) * 5)
                            RoundedRectangle(cornerRadius: 8)
                                .fill(ink.paper.opacity(0.65 * shutter))
                                .strokeBorder(ink.text.opacity(shutter), lineWidth: 3)
                        }
                    }
                } else if demo == .control && frame < 4 {
                    VStack(spacing: 6) {
                        Text(frame == 2 ? ui("你好", "Hello") : "│").frame(width: 44, height: 18)
                            .background(ink.paper, in: RoundedRectangle(cornerRadius: 5))
                            .overlay { if frame == 1 { pointer.offset(x: 9,y: 6) } }
                        ForEach(0..<4) { _ in Capsule().fill(ink.line).frame(width: 39, height: 4) }
                    }.offset(y: frame == 0 ? 14 : 0)
                } else { smile }
            }
            .frame(width: landscape ? 100 : 60, height: landscape ? 60 : 100)
            .overlay(alignment: .top) {
                if (demo == .capture || demo == .toolbar) && frame >= 1 {
                    HStack(spacing: 6) {
                        Image(systemName: "ellipsis.circle")
                        Image(systemName: "camera")
                        Image(systemName: "rotate.right")
                    }.font(.caption).padding(4).background(ink.side, in: Capsule()).offset(y: -9)
                }
            }
            VStack(spacing: 8) {
                switch demo {
                case .start:
                    if frame < 2 { connected }
                    else if frame == 2 { key("⌘P") }
                    else { command(ui("开始投屏", "Start mirroring"), icon: "play", pointing: frame == 3) }
                case .control:
                    switch frame {
                    case 0: Image(systemName: "arrow.up.and.down").font(.title2)
                    case 1: Image(systemName: "cursorarrow.click").font(.title2)
                    case 2: Label(ui("你好", "Hello"), systemImage: "keyboard")
                    case 3: key("⌘⌫"); Image(systemName: "arrow.backward")
                    default: key("⇧⌘H"); Image(systemName: "house")
                    }
                case .capture:
                    if frame < 2 { key(ui("更多", "More"), pressed: frame == 1) }
                    else if frame == 2 { key("⇧⌘S"); Label(ui("截图", "Screenshot"), systemImage: "camera") }
                    else { key("⌘R"); Label(ui("旋转", "Rotate"), systemImage: "rotate.right") }
                case .waiting:
                    connected
                    HStack { key("⌘.", pressed: frame == 2); key("⌘P", pressed: frame >= 3) }
                case .privacy:
                    Image(systemName: frame < 2 ? "lock.shield" : "house").font(.title)
                    Text(frame < 2 ? ui("受保护", "Protected") : ui("手机桌面", "Home screen"))
                case .toolbar:
                    command(ui("查看投屏", "View mirror"), icon: "rectangle.on.rectangle", pointing: frame == 0)
                    if frame >= 1 { arrow.offset(x: -90, y: frame == 1 ? -8 : -55) }
                default:
                    if frame < 2 { key("⌘W") }
                    else { connected; Label(Page.files.title, systemImage: Page.files.symbol) }
                }
            }
        }
    }
}
