import SwiftUI

enum HelpDemo: CaseIterable {
    case authorise, usb, status, browse, save, add, upload, download, edit, start, control, capture
}

struct HelpPlayer: View {
    let article: HelpArticle
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.appearsActive) private var active
    @State private var visible = false
    @State private var selection = 0
    @State private var frame = 0
    @State private var paused = false
    @State private var details = false
    private struct Playback: Equatable {
        let demo: HelpDemo
        let frame: Int
    }
    private static let last = 4
    private var playing: Bool { !paused && frame < Self.last }
    private var step: HelpArticle.Step { article.steps[selection] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(article.title).font(.system(size: 18, weight: .semibold))
                        .accessibilityAddTraits(.isHeader).padding(.leading, 8).padding(.bottom, 8)
                    ForEach(article.steps.indices, id: \.self) { index in
                        let item = article.steps[index]
                        let selected = selection == index
                        Button {
                            selection = index
                            frame = 0
                            paused = reduced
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
                    HelpScene(demo: step.demo, frame: frame, ink: ink)
                        .id(step.demo)
                        .frame(maxWidth: .infinity, minHeight: 152)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    controls
                }.frame(minWidth: 304)
            }
            if details || reduced {
                Text(step.detail).foregroundStyle(ink.muted).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(16).background(ink.side, in: RoundedRectangle(cornerRadius: 16))
        .onScrollVisibilityChange(threshold: 0.6) { visible = $0 }
        .onChange(of: reduced, initial: true) { _, value in paused = value }
        .task(id: visible && active && playing ? Playback(demo: step.demo, frame: frame) : nil) {
            guard visible && active && playing else { return }
            do { try await Task.sleep(for: .milliseconds(1650)) } catch { return }
            guard !Task.isCancelled && playing else { return }
            withAnimation(reduced ? nil : .smooth(duration: 0.42)) { frame += 1 }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            let finished = frame == Self.last
            let playbackLabel = finished ? ui("重播", "Replay") : playing ? ui("暂停", "Pause") : ui("播放", "Play")
            Button {
                if finished { frame = 0; paused = false } else { paused.toggle() }
            } label: {
                Image(systemName: finished ? "arrow.counterclockwise" : playing ? "pause.fill" : "play.fill")
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .accessibilityLabel(playbackLabel).help(playbackLabel)
            ForEach(0...Self.last, id: \.self) { index in
                Button {
                    paused = true
                    frame = index
                } label: {
                    Circle().fill(index == frame ? ink.text : ink.text.opacity(0.2)).frame(width: 6, height: 6)
                        .frame(width: 18, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel(ui("第 \(index + 1) 步", "Step \(index + 1)"))
                .accessibilityAddTraits(frame == index ? .isSelected : [])
            }
            if !reduced {
                let detailLabel = details ? ui("收起步骤", "Hide instructions") : ui("查看步骤", "Show instructions")
                Button { details.toggle() } label: {
                    Image(systemName: "text.alignleft").frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .accessibilityLabel(detailLabel).help(detailLabel)
                .accessibilityAddTraits(details ? .isSelected : [])
            }
        }.buttonStyle(HoverRow()).font(.system(size: 12)).foregroundStyle(ink.muted)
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

    private func photo(_ index: Int, selected: Bool = false) -> some View {
        ZStack {
            ink.paper
            Image(systemName: ["mountain.2", "sun.max", "moon.stars", "camera.macro"][index])
                .resizable().scaledToFit().padding(14)
                .fontWeight(.light).foregroundStyle(ink.text)
        }
        .clipShape(galleryMediaShape)
        .overlay {
            if selected { GallerySelectionBorder(ink: ink) }
        }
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
        let preview = demo == .browse && (2...3).contains(frame)
        let adding = demo == .add && (2...3).contains(frame)
        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Text(frame == 0 && demo != .save ? ui("全部相册", "All albums") : ui("旅行", "Travel"))
                        .font(.system(size: 16, weight: .semibold))
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(ink.muted)
                }.overlay(alignment: .bottomTrailing) {
                    if demo != .save && frame == 0 { Image(systemName: "cursorarrow").offset(x: 4, y: 10) }
                }
                if demo == .save {
                    action(ui("保存原件", "Save originals"), icon: "square.and.arrow.down", primary: true, pointing: frame == 3)
                }
                if demo == .add {
                    action(ui("导入", "Import"), icon: "square.and.arrow.up", primary: false, pointing: frame == 1)
                }
            }
            ZStack {
                HStack(spacing: 10) {
                    ForEach(0..<(demo == .add && frame < 4 ? 3 : 4), id: \.self) { index in
                        let chosen = demo == .save ? index == 0 || (index == 2 && frame >= 1) || frame >= 2
                            : demo == .browse && index == 1 && frame == 1
                        photo(index, selected: chosen).frame(width: 54, height: 54)
                            .transition(.scale.combined(with: .opacity))
                    }
                }.opacity(preview || adding ? 0 : 1)
                if preview {
                    photo(frame - 1).frame(width: 116, height: 64).id(frame)
                        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
                }
                if adding {
                    HStack {
                        Label(ui("照片", "Photos"), systemImage: "photo.on.rectangle")
                        chip("Finder", pressed: frame == 2)
                        if frame == 3 { photo(3, selected: true).frame(width: 48, height: 48) }
                    }
                }
            }.frame(width: 276, height: 64).clipped()
            HStack {
                switch demo {
                case .browse:
                    if frame == 0 { chip("⌘2") }
                    else if frame == 1 { chip(ui("空格", "Space")) }
                    else if frame == 2 || frame == 3 { chip("←"); chip("→").fontWeight(frame == 3 ? .heavy : .regular) }
                    else if frame == 4 { chip("Esc") }
                case .save:
                    if frame == 4 { Label(ui("下载/ScreenMoor", "Downloads/ScreenMoor"), systemImage: "folder").foregroundStyle(ink.muted) }
                    else if frame < 3 { chip(frame == 2 ? "⇧" : "⌘"); Image(systemName: "cursorarrow.click") }
                default:
                    if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
                    else { Image(systemName: "laptopcomputer"); Image(systemName: "arrow.right"); Image(systemName: "iphone") }
                }
            }.frame(height: 24)
        }
    }

    private var transfer: some View {
        let upload = demo == .upload
        let direction: CGFloat = upload ? 1 : -1
        return VStack(spacing: 9) {
            HStack {
                if upload && frame == 0 { chip("⌘3") }
                action(upload ? ui("发到手机", "Send to phone") : ui("存到 Mac", "Save to Mac"),
                       icon: upload ? "square.and.arrow.up" : "square.and.arrow.down", primary: true, pointing: frame == 1)
            }
            ZStack {
                HStack(spacing: 24) {
                    ForEach(["laptopcomputer", "iphone"], id: \.self) { icon in
                        VStack {
                            Image(systemName: icon).font(.system(size: 23))
                            Image(systemName: "folder.fill").font(.system(size: 36)).foregroundStyle(ink.muted)
                        }.frame(width: 112)
                    }
                }
                Image(systemName: upload ? "arrow.right" : "arrow.left").foregroundStyle(ink.muted)
                Image(systemName: "doc.fill").font(.system(size: 26))
                    .foregroundStyle(ink.text).shadow(color: ink.paper, radius: 2)
                    .overlay(alignment: .bottomTrailing) {
                        if frame < 4 { Image(systemName: "cursorarrow").offset(x: 7, y: 6) }
                    }
                    .offset(x: direction * (frame < 2 ? -68 : frame == 2 ? -20 : 68), y: frame == 2 ? -16 : 15)
            }
            HStack(spacing: 24) {
                Text("Finder").frame(width: 112)
                Text("Download").frame(width: 112)
            }.overlay {
                if frame == 4 { Image(systemName: "checkmark.circle.fill").foregroundStyle(ink.green) }
            }
        }
    }

    private var document: some View {
        VStack(spacing: 10) {
            Image(systemName: frame == 4 ? "square.and.pencil" : "doc.text.fill")
                .font(.system(size: 40)).foregroundStyle(ink.muted)
                .scaleEffect(frame == 1 ? 1.45 : 1).frame(height: 64)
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
                        Image(systemName: frame == 2 ? "lock.open.fill" : "checkmark").foregroundStyle(ink.green)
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
                        Text(ui("仅充电", "Charge only")).foregroundStyle(ink.muted)
                        HStack {
                            chip(ui("传输文件", "File transfer"), pressed: frame == 3)
                            if frame == 4 { Image(systemName: "checkmark").foregroundStyle(ink.green) }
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
                if demo == .capture && frame > 0 && frame < 4 {
                    Image(systemName: "ellipsis.circle.fill").font(.title3).offset(y: -4)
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
                    else if frame == 2 { chip("⇧⌘S"); Image(systemName: "camera.fill") }
                    else { chip("⌘R"); Image(systemName: "rotate.right") }
                }
            }.frame(width: 145)
        }
    }
}
