import SwiftUI

enum HelpDemo: CaseIterable {
    case authorise, usb, status, browse, save, add, upload, download, edit, start, control, capture

    var keyFrame: Int {
        switch self {
        case .status: 4
        case .browse, .control, .capture, .upload, .download: 2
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

struct HelpPlayer: View {
    let article: HelpArticle
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.appearsActive) private var active
    @State private var visible = false
    @State private var carousel = HelpCarousel()
    private var step: HelpArticle.Step { article.steps[carousel.selection] }
    private var running: Bool { visible && active && !carousel.stopped }

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader).padding(.leading, 8).padding(.bottom, 8)
                ForEach(article.steps.indices, id: \.self) { index in
                    let item = article.steps[index]
                    let selected = carousel.selection == index
                    Button {
                        carousel.hold(index, at: selected ? carousel.frame : item.demo.keyFrame)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).frame(width: 18)
                            Text(item.label).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 14)).padding(9).foregroundStyle(selected ? ink.text : ink.muted)
                        .fontWeight(selected ? .medium : .regular).contentShape(Rectangle())
                    }
                    .buttonStyle(HoverRow(selected: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(item.detail)
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in min(255, width * 0.33) }
            VStack(spacing: 6) {
                HelpScene(demo: step.demo, frame: carousel.frame, ink: ink)
                    .id(step.demo)
                    .frame(maxWidth: .infinity, minHeight: 166)
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .overlay {
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            carousel.hold(carousel.selection, at: carousel.frame)
                        }
                    }
                controls
            }.frame(minWidth: 304)
        }
        .padding(16).background(ink.side, in: RoundedRectangle(cornerRadius: 16))
        .onScrollVisibilityChange(threshold: 0.6) { visible = $0 }
        .onChange(of: reduced, initial: true) { _, value in
            if value { carousel.hold(carousel.selection, at: step.demo.keyFrame) }
        }
        .task(id: running ? carousel : nil) {
            guard running else { return }
            let position = carousel
            do { try await Task.sleep(for: .milliseconds(1750)) } catch { return }
            guard !Task.isCancelled && position == carousel && running else { return }
            withAnimation(reduced ? nil : .smooth(duration: 0.46)) {
                carousel.advance(count: article.steps.count)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ForEach(HelpCarousel.frames, id: \.self) { index in
                Button {
                    carousel.hold(carousel.selection, at: index)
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

    var body: some View {
        Group {
            switch demo {
            case .browse, .save, .add: gallery
            case .upload, .download: transfer
            case .edit: document
            case .authorise, .usb, .status: connection
            case .start, .control, .capture: mirror
            }
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(ink.text)
    }

    private func chip(_ text: String, pressed: Bool = false) -> some View {
        Text(text).padding(.horizontal, 9).frame(height: 24)
            .foregroundStyle(pressed ? ink.paper : ink.text)
            .background(pressed ? ink.text : ink.text.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) {
                if pressed { Image(systemName: "cursorarrow").foregroundStyle(ink.text)
                    .shadow(color: ink.paper, radius: 1).offset(x: 4, y: 9) }
            }
    }

    // Keep the same landscape recognisable in the grid, preview and destination.
    private func photo(_ index: Int, selected: Bool = false) -> some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let colour = ink.text
            func ridge(_ points: [(CGFloat, CGFloat)], _ opacity: Double) {
                var p = Path()
                p.move(to: .init(x: 0, y: h))
                for (x, y) in points { p.addLine(to: .init(x: x * w, y: y * h)) }
                p.addLine(to: .init(x: w, y: h))
                p.closeSubpath()
                context.fill(p, with: .color(colour.opacity(opacity)))
            }
            let sun = min(w, h) * 0.21
            let x: CGFloat = [0.72, 0.32, 0.64, 0.42][index] * w
            context.fill(Path(ellipseIn: CGRect(x: x - sun/2, y: h * 0.18, width: sun, height: sun)),
                         with: .color(colour.opacity(0.72)))
            if index == 2 {
                context.fill(Path(ellipseIn: CGRect(x: x - sun/5, y: h * 0.14, width: sun, height: sun)), with: .color(ink.paper))
            }
            ridge([(0,0.55),(0.22,0.43),(0.5,0.62),(0.8,0.46),(1,0.54)], 0.14)
            switch index {
            case 0:
                ridge([(0,0.72),(0.36,0.28),(0.67,0.71),(0.8,0.57),(1,0.8)], 0.55)
                ridge([(0,0.84),(0.35,0.74),(0.58,0.82),(1,0.64)], 0.8)
            case 1:
                ridge([(0,0.66),(1,0.66)], 0.36)
                ridge([(0,0.86),(0.32,0.91),(0.74,0.81),(1,0.84)], 0.65)
                var sail = Path()
                sail.move(to: .init(x: w*0.48, y: h*0.64))
                sail.addLine(to: .init(x: w*0.65, y: h*0.33))
                sail.addLine(to: .init(x: w*0.65, y: h*0.64))
                sail.closeSubpath()
                context.fill(sail, with: .color(colour))
            case 2:
                ridge([(0,0.77),(0.18,0.4),(0.3,0.72),(0.43,0.51),(0.56,0.8),(0.81,0.37),(1,0.75)], 0.76)
            default:
                ridge([(0,0.7),(0.32,0.58),(0.68,0.76),(1,0.44)], 0.56)
                ridge([(0,0.64),(0.52,0.8),(1,0.68)], 0.78)
            }
        }
        .background(ink.paper)
        .clipShape(galleryMediaShape)
        .overlay { if selected { GallerySelectionBorder(ink: ink) } }
    }

    private var pointer: some View {
        Image(systemName: "cursorarrow").font(.system(size: 15, weight: .medium))
            .foregroundStyle(ink.text).shadow(color: ink.paper, radius: 1)
            .shadow(color: ink.paper, radius: 1)
    }
    private func action(_ title: String, icon: String, primary: Bool, pointing: Bool) -> some View {
        Button {} label: {
            HStack(spacing: 9) {
                Label(title, systemImage: icon)
                if demo == .save { Rectangle().opacity(0.3).frame(width: 1, height: 16) }
                if demo == .save || demo == .add {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
            }
        }
        .buttonStyle(WorkspaceAction(primary: primary))
        .focusable(false)
        .overlay(alignment: .bottomTrailing) {
            if pointing {
                Image(systemName: "cursorarrow").shadow(color: ink.paper, radius: 1)
                    .offset(x: demo == .save ? -32 : 2, y: 6)
            }
        }
    }

    private var gallery: some View {
        let browsing = demo == .browse
        return VStack(spacing: 10) {
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Text(frame == 0 && demo != .save ? ui("全部相册", "All albums") : ui("旅行", "Travel"))
                        .font(.system(size: 16, weight: .semibold))
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(ink.muted)
                }.overlay(alignment: .bottomTrailing) {
                    if demo != .save && frame == 0 { pointer.offset(x: 4, y: 10) }
                }
                if demo == .save {
                    action(ui("保存原件", "Save originals"), icon: "square.and.arrow.down", primary: true, pointing: frame == 3)
                } else if demo == .add {
                    action(ui("导入", "Import"), icon: "square.and.arrow.up", primary: false, pointing: frame == 1)
                } else {
                    chip(["⌘2", ui("空格", "Space"), "←  →", "→", "Esc"][frame])
                }
            }.frame(height: 34)
            if demo == .add {
                importScene
            } else {
                ZStack {
                    let preview = browsing && (2...3).contains(frame)
                    HStack(spacing: 10) {
                        ForEach(0..<4) { index in
                            let chosen = browsing ? index == (frame == 4 ? 2 : 1) && frame != 0
                                : index == 2 || (frame >= 1 && index == 0) || frame >= 2
                            photo(index, selected: chosen).frame(width: 58, height: 58)
                        }
                    }
                    .scaleEffect(preview ? 0.82 : 1).opacity(preview ? 0 : 1)
                    if preview {
                        HStack(spacing: 20) {
                            Image(systemName: "chevron.left")
                            photo(frame - 1).frame(width: 134, height: 86).id(frame)
                                .transition(.asymmetric(insertion: .offset(x: 46), removal: .offset(x: -46)).combined(with: .opacity))
                            Image(systemName: "chevron.right")
                        }.transition(.scale(scale: 0.55).combined(with: .opacity))
                    }
                    if browsing && frame == 1 { pointer.offset(x: -19, y: 20) }
                    if !browsing && frame <= 2 {
                        pointer.offset(x: [50, -86, 117][frame], y: 18)
                    }
                }.frame(width: 286, height: 88)
                HStack(spacing: 8) {
                    if browsing {
                        ForEach(0..<4) { index in
                            photo(index, selected: index == (frame >= 3 ? 2 : 1)).frame(width: 36, height: 30)
                        }
                    } else if frame < 3 {
                        if frame > 0 { chip(frame == 1 ? "⌘" : "⇧") }
                        let count = frame == 0 ? 1 : frame == 1 ? 2 : 4
                        Text(ui("已选 \(count) 项", "\(count) selected")).foregroundStyle(ink.muted)
                    } else {
                        Image(systemName: "arrow.down")
                        Label(ui("下载/ScreenMoor", "Downloads/ScreenMoor"), systemImage: "folder")
                        if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
                    }
                }.frame(height: 30).opacity(browsing && !(2...3).contains(frame) ? 0 : 1)
            }
        }
    }

    private var importScene: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Label("Finder", systemImage: "laptopcomputer").frame(width: 102)
                Image(systemName: "arrow.right")
                Label(ui("旅行", "Travel"), systemImage: "iphone").frame(width: 102)
            }
            ZStack {
                HStack(spacing: 8) {
                    photo(3, selected: frame == 2).opacity(frame >= 3 ? 0.25 : 1)
                    Spacer().frame(width: 48)
                    photo(0)
                    galleryMediaShape.strokeBorder(ink.muted, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .opacity(frame < 3 ? 1 : 0)
                }.frame(width: 252, height: 60)
                if frame >= 2 {
                    photo(3, selected: frame == 2).frame(width: 60, height: 60)
                        .offset(x: frame == 2 ? -96 : 96)
                        .overlay { if frame == 2 { pointer.offset(x: -80, y: 18) } }
                }
                if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green).offset(x: 122, y: 24) }
            }
            chip(ui("从 Finder 选取…", "Choose from Finder…"))
                .opacity(frame == 1 || frame == 2 ? 1 : 0)
        }.frame(height: 128)
    }

    private var transfer: some View {
        let upload = demo == .upload
        let direction: CGFloat = upload ? 1 : -1
        return VStack(spacing: 12) {
            HStack {
                if upload && frame == 0 { chip("⌘3") }
                action(upload ? ui("发到手机", "Send to phone") : ui("存到 Mac", "Save to Mac"),
                       icon: upload ? "square.and.arrow.up" : "square.and.arrow.down", primary: true, pointing: frame == 1)
            }.frame(height: 34)
            ZStack {
                HStack(spacing: 64) {
                    ForEach([true, false], id: \.self) { mac in
                        VStack(spacing: 10) {
                            Label(mac ? "Finder" : "Download", systemImage: mac ? "laptopcomputer" : "iphone")
                            Image(systemName: "folder").font(.system(size: 32, weight: .light))
                                .foregroundStyle(ink.muted).opacity(mac == upload || frame >= 3 ? 0 : 1)
                                .frame(height: 40)
                            Text("Trip.pdf").opacity(mac == upload || frame >= 3 ? 1 : 0)
                        }.frame(width: 116).padding(.vertical, 10)
                            .background(ink.paper, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                Image(systemName: upload ? "arrow.right" : "arrow.left").font(.title3).offset(y: -24)
                Image(systemName: "doc.text").font(.system(size: 31, weight: .light)).offset(x: -90 * direction)
                if frame >= 1 {
                    Image(systemName: "doc.text.fill").font(.system(size: 31))
                        .overlay(alignment: .bottomTrailing) {
                            if frame == 2 { pointer.offset(x: 7, y: 6) }
                            if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green).offset(x: 8, y: 4) }
                        }
                        .offset(x: direction * (frame == 1 ? -90 : frame == 2 ? 0 : 90), y: frame == 2 ? 12 : 0)
                }
            }
        }
    }

    private var document: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: frame == 4 ? "laptopcomputer" : "iphone")
                Text("Trip.txt")
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(0..<4) { line in
                    Capsule().fill(ink.muted).frame(width: line == 3 ? 24 : 48, height: 3)
                }
                Capsule().fill(ink.text).frame(width: frame == 4 ? 38 : 0, height: 3)
            }
            .padding(10).background(ink.paper, in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) {
                if frame == 2 { pointer.offset(x: -6, y: -6) }
                if frame == 4 { Image(systemName: "pencil").font(.title2).offset(x: -4, y: -9) }
            }
            .scaleEffect(frame == 1 ? 1.25 : 1).frame(height: 84)
            switch frame {
            case 0: chip(ui("空格", "Space"))
            case 1: Label(ui("快速查看", "Quick Look"), systemImage: "eye")
            case 2: Label(ui("右键", "Right-click"), systemImage: "computermouse")
            case 3: chip(ui("存到下载并打开", "Save to Downloads and Open"), pressed: true)
            default: Label(ui("下载/ScreenMoor", "Downloads/ScreenMoor"), systemImage: "folder.fill")
            }
        }
    }

    private var connection: some View {
        HStack(spacing: 20) {
            Image(systemName: demo == .status ? "laptopcomputer" : "iphone")
                .font(.system(size: 56, weight: .light))
                .overlay {
                    if demo == .usb {
                        Image(systemName: "arrow.down").offset(y: frame == 0 ? -16 : 8)
                    } else if demo == .authorise && frame >= 2 {
                        Image(systemName: frame == 2 ? "lock.open.fill" : frame == 3 ? "questionmark" : "checkmark")
                            .foregroundStyle(frame == 4 ? ink.green : ink.text)
                    }
                }
            VStack(alignment: .leading, spacing: 10) {
                switch demo {
                case .authorise:
                    if frame < 2 {
                        Text(ui("开发者选项", "Developer options"))
                        HStack {
                            Text(ui("USB 调试", "USB debugging"))
                            Capsule().fill(frame == 0 ? ink.line : ink.green).frame(width: 32, height: 18)
                                .overlay { Circle().fill(.white).padding(2).offset(x: frame == 0 ? -7 : 7) }
                        }
                    } else if frame == 2 {
                        HStack(spacing: 8) {
                            Image(systemName: "cable.connector.horizontal")
                            Image(systemName: "laptopcomputer")
                        }.font(.title)
                    } else {
                        Text(ui("允许 USB 调试？", "Allow USB debugging?"))
                        chip(ui("允许", "Allow"), pressed: frame == 3)
                        if frame == 4 { connected }
                    }
                case .usb:
                    chip(ui("USB 连接方式", "USB connection"), pressed: frame == 1)
                    if frame >= 2 {
                        ForEach([false, true], id: \.self) { transfer in
                            let checked = transfer == (frame >= 3)
                            HStack {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(checked ? ink.green : ink.muted)
                                Text(transfer ? ui("传输文件", "File transfer") : ui("仅充电", "Charge only"))
                            }
                            .overlay(alignment: .leading) {
                                if transfer && frame == 3 { pointer.offset(x: 7, y: 10) }
                            }
                        }
                    }
                default:
                    HStack { chip("⌘1"); Text(Page.overview.title) }
                    if frame >= 1 { connected }
                    if frame >= 2 { Label("82%", systemImage: "battery.75percent") }
                    if frame >= 3 { Label("128 GB / 512 GB", systemImage: "internaldrive") }
                    if frame == 4 { Text("HarmonyOS") }
                }
            }.frame(width: 184, alignment: .leading)
        }
    }

    private var connected: some View {
        Label(ui("USB 已连接", "USB connected"), systemImage: "checkmark.circle.fill").foregroundStyle(ink.green)
    }

    private var mirror: some View {
        let landscape = demo == .capture && frame == 4
        let home = demo != .control || frame == 4
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(ink.paper).strokeBorder(ink.text, lineWidth: 2)
                if demo == .start && frame == 0 {
                    Image(systemName: "lock.open").font(.title2)
                } else if home {
                    VStack(spacing: 6) {
                        ForEach(0..<2) { row in
                            HStack(spacing: 6) {
                                ForEach(0..<2) { col in
                                    Image(systemName: ["photo", "camera", "folder", "gearshape"][row * 2 + col])
                                        .frame(width: 20, height: 20)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Text(frame == 2 ? "Hello" : "│").frame(width: 56, height: 20)
                            .background(ink.side, in: RoundedRectangle(cornerRadius: 5))
                        ForEach(0..<6) { i in
                            Capsule().fill(ink.line).frame(width: i % 2 == 0 ? 54 : 34, height: 6)
                        }
                    }.offset(y: frame == 0 ? 20 : 0).frame(height: 102).clipped()
                }
            }
            .frame(width: landscape ? 128 : 74, height: landscape ? 74 : 128)
            .overlay(alignment: .top) {
                if demo == .capture && frame < 4 {
                    HStack(spacing: 8) {
                        Image(systemName: "ellipsis.circle")
                        Image(systemName: "camera")
                        Image(systemName: "rotate.right")
                    }.padding(6).background(ink.paper, in: Capsule())
                        .offset(y: -9)
                }
                if demo == .control && frame == 1 { pointer.offset(x: 10, y: 22) }
            }
            .overlay {
                if demo == .capture && frame == 2 {
                    Image(systemName: "viewfinder").resizable().frame(width: 60, height: 90)
                }
            }
            .frame(width: 130, height: 130)
            VStack(spacing: 10) {
                switch demo {
                case .start:
                    if frame == 0 { Image(systemName: "cable.connector").font(.title) }
                    else if frame == 1 { connected }
                    else if frame == 2 { chip("⌘P") }
                    else if frame == 3 { action(ui("开始投屏", "Start mirroring"), icon: "play", primary: true, pointing: true) }
                    else { Sketch(ink: ink, waiting: false) }
                case .control:
                    switch frame {
                    case 0: Image(systemName: "arrow.up.and.down").font(.title)
                    case 1: Image(systemName: "cursorarrow.click").font(.title)
                    case 2: Label("Hello", systemImage: "keyboard")
                    case 3: chip("⌘⌫"); Image(systemName: "arrow.backward")
                    default: chip("⇧⌘H"); Image(systemName: "house")
                    }
                default:
                    if frame < 2 { chip(ui("更多", "More"), pressed: frame == 1) }
                    else if frame == 2 { chip("⇧⌘S"); Label(ui("截图", "Screenshot"), systemImage: "camera") }
                    else { chip("⌘R"); Label(ui("旋转", "Rotate"), systemImage: "rotate.right") }
                }
            }.frame(width: 145)
        }
    }
}
